import Foundation
import Network

/// IPv4 通道或代理配置导致的网络初始化失败。
public enum WUSTNetworkError: Error, Equatable, Sendable, LocalizedError {
    /// 无法启动包内 IPv4 连接，请检查网络权限。
    case ipv4TransportUnavailable
    /// IPv4 模式不能同时使用自定义代理，请移除代理配置或允许 IPv6。
    case conflictingProxyConfiguration

    /// 供调用方展示的本地化错误说明。
    public var errorDescription: String? {
        switch self {
        case .ipv4TransportUnavailable: "无法启动包内 IPv4 连接，请检查网络权限。"
        case .conflictingProxyConfiguration: "IPv4 模式不能同时使用自定义代理，请移除代理配置或允许 IPv6。"
        }
    }
}

struct IPv4NetworkPolicy: Sendable {
    let allowsCellular: Bool
    let allowsExpensive: Bool
    let allowsConstrained: Bool

    init(_ configuration: URLSessionConfiguration) {
        allowsCellular = configuration.allowsCellularAccess
        allowsExpensive = configuration.allowsExpensiveNetworkAccess
        allowsConstrained = configuration.allowsConstrainedNetworkAccess
    }

    func parameters() -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = allowsCellular ? [] : [.cellular]
        parameters.prohibitExpensivePaths = !allowsExpensive
        parameters.prohibitConstrainedPaths = !allowsConstrained
        return parameters
    }
}

struct IPv4Route: Equatable {
    let usable: Bool
    let gateways: Set<NWEndpoint>
    let interfaces: Set<Int>

    init(usable: Bool, gateways: Set<NWEndpoint>, interfaces: Set<Int>) {
        self.usable = usable
        self.gateways = gateways
        self.interfaces = interfaces
    }

    init(_ path: NWPath) {
        self.init(usable: path.status == .satisfied && path.supportsIPv4,
                  gateways: Set(path.gateways),
                  interfaces: Set(path.availableInterfaces.filter { path.usesInterfaceType($0.type) }.map(\.index)))
    }

    func invalidated(by next: Self) -> Bool {
        guard usable else { return false }
        if !next.usable || interfaces.isDisjoint(with: next.interfaces) && !interfaces.isEmpty { return true }
        return !gateways.isEmpty && !next.gateways.isEmpty && gateways.isDisjoint(with: next.gateways)
    }
}

// CONNECT only carries encrypted bytes. URLSession owns TLS, HTTP, redirects and cookies.
final class IPv4Tunnel: @unchecked Sendable {
    private let listener: NWListener
    private let monitor = NWPathMonitor()
    // Loopback stays reachable when Wi-Fi changes. Only established outbound
    // sockets belong to the old route. Keep the listener and cookie jar alive.
    private var route: IPv4Route?
    private let policy: IPv4NetworkPolicy
    private let queue = DispatchQueue(label: "WUSTFoundation.IPv4")
    private var connections: [UUID: IPv4TunnelConnection] = [:]
    private var acceptedConnections = 0
    var connectionCount: Int { queue.sync { acceptedConnections } }
    private(set) var port: UInt16 = 0

    init(configuration: URLSessionConfiguration = .ephemeral) throws {
        policy = IPv4NetworkPolicy(configuration)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        do { listener = try NWListener(using: parameters) }
        catch { throw WUSTNetworkError.ipv4TransportUnavailable }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .cancelled: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            guard self.connections.count < 32 else { connection.cancel(); return }
            self.acceptedConnections += 1
            let id = UUID()
            let tunnel = IPv4TunnelConnection(incoming: connection, queue: self.queue, policy: self.policy) { [weak self] in
                self?.connections.removeValue(forKey: id)
            }
            self.connections[id] = tunnel
            tunnel.start()
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 2) == .success, case .ready = listener.state, let port = listener.port else {
            listener.cancel()
            throw WUSTNetworkError.ipv4TransportUnavailable
        }
        self.port = port.rawValue
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let next = IPv4Route(path)
            defer { self.route = next }
            guard let old = self.route, old.invalidated(by: next) else { return }
            for tunnel in Array(self.connections.values) { tunnel.retireEstablishedConnection() }
        }
        monitor.start(queue: queue)
    }

    func apply(to configuration: URLSessionConfiguration) throws {
        guard configuration.connectionProxyDictionary?.isEmpty != false else {
            throw WUSTNetworkError.conflictingProxyConfiguration
        }
        if #available(iOS 17, macOS 14, visionOS 1, *) {
            guard configuration.proxyConfigurations.isEmpty else { throw WUSTNetworkError.conflictingProxyConfiguration }
            var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
            proxy.allowFailover = false
            configuration.proxyConfigurations = [proxy]
            return
        }
        configuration.connectionProxyDictionary = [
            "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": Int(port),
            "ExceptionsList": [], "ExcludeSimpleHostnames": 0, "FallBackAllowed": 0
        ]
    }

    func stop() {
        monitor.cancel()
        listener.cancel()
        queue.async { [self] in
            let active = Array(connections.values)
            connections.removeAll()
            for connection in active { connection.close() }
        }
    }

    deinit {
        monitor.cancel()
        listener.cancel()
    }
}

// All mutable state and callbacks are confined to the listener queue.
final class IPv4TunnelConnection: @unchecked Sendable {
    private let incoming: NWConnection
    private let policy: IPv4NetworkPolicy
    private let queue: DispatchQueue
    private let finished: () -> Void
    private var outgoing: NWConnection?
    private var header = Data()
    private var timeout: DispatchSourceTimer?
    private var closed = false
    private var completedDirections = 0
    private var connected = false

    init(incoming: NWConnection, queue: DispatchQueue, policy: IPv4NetworkPolicy, finished: @escaping () -> Void) {
        self.incoming = incoming
        self.policy = policy
        self.queue = queue
        self.finished = finished
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 15)
        timer.setEventHandler { [weak self] in self?.close() }
        timeout = timer
        timer.resume()
        incoming.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close() }
        }
        incoming.start(queue: queue)
        readHeader()
    }

    private func readHeader() {
        incoming.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            if let data { self.header.append(data) }
            guard self.header.count <= 8_192, error == nil else { self.close(); return }
            if let end = self.header.range(of: Data("\r\n\r\n".utf8)) {
                let bytes = self.header[..<end.lowerBound]
                let remaining = Data(self.header[end.upperBound...])
                self.header.removeAll(keepingCapacity: false)
                guard let text = String(data: bytes, encoding: .utf8),
                      let target = Self.target(text) else { self.close(); return }
                self.connect(host: target, remaining: remaining)
            } else if complete { self.close() }
            else { self.readHeader() }
        }
    }

    static func target(_ header: String) -> String? {
        guard let line = header.components(separatedBy: "\r\n").first else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "CONNECT", parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0",
              let url = URL(string: "https://" + parts[1]), url.port == 443,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/", let host = url.host?.lowercased(),
              host == "wust.edu.cn" || host.hasSuffix(".wust.edu.cn") || ChaoxingInbox.hosts.contains(host) || ChaoxingCourses.hosts.contains(host),
              parts[1].lowercased() == host + ":443",
              host.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }) else { return nil }
        return host
    }

    private func connect(host: String, remaining: Data) {
        let parameters = policy.parameters()
        guard let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options else {
            close()
            return
        }
        ip.version = .v4
        let remote = NWConnection(host: NWEndpoint.Host(host), port: 443, using: parameters)
        outgoing = remote
        // URLSession can still see a healthy loopback socket after the remote
        // route has disappeared. Retire that socket, never replay its bytes.
        remote.viabilityUpdateHandler = { [weak self] viable in
            guard let self, self.connected, !viable else { return }
            self.close()
        }
        remote.stateUpdateHandler = { [weak self, weak remote] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                guard !self.connected, let remote else { return }
                self.connected = true
                self.timeout?.schedule(deadline: .now() + 120)
                self.incoming.send(content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8), completion: .contentProcessed { [weak self] error in
                    guard let self, !self.closed else { return }
                    guard error == nil else { self.close(); return }
                    if !remaining.isEmpty {
                        remote.send(content: remaining, completion: .contentProcessed { [weak self] error in
                            guard let self else { return }
                            if error != nil { self.close() }
                            else { self.pump(from: self.incoming, to: remote) }
                        })
                    } else { self.pump(from: self.incoming, to: remote) }
                    self.pump(from: remote, to: self.incoming)
                })
            case .failed, .cancelled: self.close()
            case .waiting where self.connected: self.close()
            default: break
            }
        }
        remote.start(queue: queue)
    }

    private func pump(from source: NWConnection, to destination: NWConnection) {
        guard !closed else { return }
        source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self, !self.closed else { return }
            guard error == nil else { self.close(); return }
            self.timeout?.schedule(deadline: .now() + 120)
            destination.send(content: data, isComplete: complete, completion: .contentProcessed { [weak self] error in
                guard let self, !self.closed else { return }
                guard error == nil else { self.close(); return }
                if complete {
                    self.completedDirections += 1
                    if self.completedDirections == 2 { self.close() }
                } else { self.pump(from: source, to: destination) }
            })
        }
    }

    func retireEstablishedConnection() {
        if connected { close() }
    }

    func close() {
        guard !closed else { return }
        closed = true
        timeout?.cancel()
        timeout = nil
        incoming.cancel()
        outgoing?.cancel()
        finished()
    }
}
