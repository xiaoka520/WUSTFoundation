import Foundation
public enum SmartLaundryBluetoothError: Error, LocalizedError {
    case unsupported, notReady, unavailable, notFound, ambiguous, connection, rejected, uncertain, busy
    public var errorDescription: String? {
        switch self {
        case .unsupported: "无法确认蓝牙模块或设备标识，请在自助洗衣官方应用中操作。"
        case .notReady: "订单与设备不符或当前不处于已付款待启动状态，请刷新订单。"
        case .unavailable: "请打开蓝牙并允许此应用使用蓝牙。"
        case .notFound: "未找到能核对完整地址的洗衣机，请靠近设备或使用自助洗衣官方应用。"
        case .ambiguous: "有多个设备匹配，已停止连接。"
        case .connection: "蓝牙连接中断或设备不支持所需服务。"
        case .rejected: "自助洗衣未返回有效启动指令，请核对订单。"
        case .uncertain: "已尝试发送启动指令，请查看机身和订单状态，勿重复启动。"
        case .busy: "此设备正在处理启动请求。"
        }
    }
}
extension Data {
    init?(washerHex: String) {
        guard !washerHex.isEmpty, washerHex.utf8.count <= 1024, washerHex.utf8.count.isMultiple(of: 2),
              washerHex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        self.init()
        var bytes = washerHex.utf8.makeIterator()
        while let a = bytes.next(), let b = bytes.next() {
            guard let n = UInt8(String(decoding: [a,b], as: UTF8.self), radix: 16) else { return nil }
            append(n)
        }
    }
    var washerHex: String { map { String(format: "%02X", $0) }.joined() }
}
struct WasherTarget: Sendable {
    enum Module: Int { case nordic = 1, cypress = 5 }
    let module: Module
    let address: Data
    static func mac(_ value: String) -> Data? {
        let hex = value.filter { $0 != ":" && $0 != "-" }
        guard let bytes = Data(washerHex: hex), bytes.count == 6, Set(bytes).count > 1 else { return nil }
        return bytes
    }
    init?(scan: [String: Any], program: [String: Any], api: SmartLaundryDiscovery) {
        let addresses = [scan, program].compactMap { $0["macAddress"] as? String }.filter { !$0.isEmpty }
        let types = [scan, program].compactMap { api.integer($0["moduleType"]) }
        guard let first = addresses.first, let address = Self.mac(first),
              addresses.allSatisfy({ Self.mac($0) == address }),
              let raw = types.first, types.allSatisfy({ $0 == raw }), let module = Module(rawValue: raw) else { return nil }
        self.address = address
        self.module = module
    }
    func matches(_ payload: Data) -> Bool {
        payload.range(of: address) != nil || payload.range(of: Data(address.reversed())) != nil
    }
}
enum WasherField: String, CaseIterable {
    case version = "4A320001", mode = "4A320003", random = "4A320006", status = "4A320009"
    case count = "4A32000A", order = "4A32000B"
    case incoming = "27BF7B55-19B2-44B3-414B-4E37809D959E"
    case outgoing = "195FB501-E2ED-14B0-984C-041AE69F1A39"
    case received = "239B91E2-66A0-18BF-8D44-05515BC685C4"
    case acknowledge = "6E2C0961-AB91-2481-BC4E-3D0DB126FDD7"
}
@MainActor protocol WasherLink: AnyObject {
    func connect(_ target: WasherTarget) async throws
    func supports(_ field: WasherField) -> Bool
    func read(_ field: WasherField) async throws -> Data
    func write(_ data: Data, to field: WasherField) async throws
    func subscribe(_ field: WasherField) async throws
    func receive() async throws -> Data
    func close()
}
struct WasherFrames {
    private var parts = [UInt8: Data]()
    private var header: Data?
    mutating func add(_ packet: Data) throws -> [Data]? {
        let bytes = [UInt8](packet)
        guard bytes.count >= 4, bytes[2] > 0, bytes[2] <= bytes[1], Int(bytes[3]) <= bytes.count - 4 else {
            throw SmartLaundryBluetoothError.connection
        }
        if header == nil && bytes[2] == 1 { header = packet.prefix(2) }
        guard header == packet.prefix(2) else { throw SmartLaundryBluetoothError.connection }
        parts[bytes[2]] = packet
        guard parts.count == Int(bytes[1]) else { return nil }
        return parts.keys.sorted().compactMap { parts[$0] }
    }
    static func ack(_ frames: [Data]) -> Data {
        var data = Data(frames[0].prefix(2))
        data.append(frames.reduce(UInt8(0)) { $0 ^ $1[$1.startIndex + 2] })
        data.append(frames.reduce(UInt8(0)) { $0 &+ $1[$1.startIndex + 3] })
        data.append(0)
        return data
    }
}
private struct WasherCommand: Sendable {
    let order: Data?
    let packets: [Data]
}
extension SmartLaundryDiscovery {
    @MainActor private static var starting = Set<Data>()
    /// 核对订单并启动设备。响应丢失时请先查询原订单状态。
    @MainActor public func startBluetoothWasher(_ washer: SmartLaundryWasher, orderID: String,
                                               credential: SmartLaundryCredential) async throws -> SmartLaundryOrder {
        do {
            return try await LaundryMutations.shared.perform(.order(orderID), for: credential) {
                try await startBluetoothWasherCore(washer, orderID: orderID, credential: credential)
            }
        }
        catch { throw WUSTOperation.laundryChange.outward(error) }
    }

    @MainActor func startBluetoothWasherCore(_ washer: SmartLaundryWasher, orderID: String,
                                               credential: SmartLaundryCredential) async throws -> SmartLaundryOrder {
        try await startBluetoothWasher(washer, orderID: orderID, credential: credential, link: WasherRadio())
    }
    @MainActor func startBluetoothWasher(_ washer: SmartLaundryWasher, orderID: String, credential: SmartLaundryCredential,
                                        link: WasherLink) async throws -> SmartLaundryOrder {
        guard let target = washer.bluetooth else { throw SmartLaundryBluetoothError.unsupported }
        guard Self.starting.insert(target.address).inserted else { throw SmartLaundryBluetoothError.busy }
        defer {
            link.close()
            Self.starting.remove(target.address)
        }
        try await checkStart(washer, orderID, target, credential)
        try Task.checkCancellation()
        try await link.connect(target)
        var snapshot = [String: String]()
        var frames = [Data]()
        switch target.module {
        case .nordic:
            for (field, key) in [(WasherField.status, "originStr"), (.count, "deviceInfoStr"),
                                 (.version, "bleVersionStr"), (.random, "random"), (.order, "orderNoStr")] {
                if field == .order && !link.supports(field) { snapshot[key] = ""; continue }
                let data = try await link.read(field)
                guard !data.isEmpty || field == .order else { throw SmartLaundryBluetoothError.connection }
                snapshot[key] = data.washerHex
            }
        case .cypress:
            try await link.subscribe(.incoming)
            try await link.subscribe(.received)
            try await link.write(Data([0,1,1,0,255,255,255,255]), to: .outgoing)
            var assembler = WasherFrames()
            for _ in 0..<256 {
                if let complete = try assembler.add(try await link.receive()) { frames = complete; break }
            }
            guard !frames.isEmpty else { throw SmartLaundryBluetoothError.connection }
            try await link.write(WasherFrames.ack(frames), to: .acknowledge)
        }
        try Task.checkCancellation()
        try await checkStart(washer, orderID, target, credential)
        let command = try await acquireStart(target, washer.deviceID, orderID, snapshot, frames, credential)
        try Task.checkCancellation()
        do {
            if let order = command.order { try await link.write(order, to: .order) }
            for (i, packet) in command.packets.enumerated() {
                if i > 0 { try await Task.sleep(nanoseconds: 1_000_000_000) }
                try Task.checkCancellation()
                try await link.write(packet, to: target.module == .nordic ? .mode : .outgoing)
            }
            try await Task.sleep(nanoseconds: 2_000_000_000)
            if target.module == .nordic {
                try await finishNordic(snapshot, washer.deviceID, credential)
            }
            let result = try await fetchOrderDetail(orderID: orderID, credential: credential)
            guard result.deviceID == washer.deviceID, [21,22,24,30,40].contains(result.status ?? -1) else {
                throw SmartLaundryBluetoothError.uncertain
            }
            return result
        } catch { throw SmartLaundryBluetoothError.uncertain }
    }
    private func checkStart(_ washer: SmartLaundryWasher, _ id: String, _ target: WasherTarget,
                            _ credential: SmartLaundryCredential) async throws {
        let detail = try await orderDetail(id: id, credential: credential, includePrice: true)
        guard orderField(detail["deviceId"]) == washer.deviceID, integer(detail["payFlag"]) == 1,
              integer(detail["status"]) == 20, washer.existingOrderID.map({ $0 == id }) ?? true else {
            throw SmartLaundryBluetoothError.notReady
        }
        if let mac = detail["macAddress"] as? String, WasherTarget.mac(mac) != target.address {
            throw SmartLaundryBluetoothError.notReady
        }
        if let type = integer(detail["moduleType"]), type != target.module.rawValue { throw SmartLaundryBluetoothError.notReady }
    }
    private func acquireStart(_ target: WasherTarget, _ deviceID: String, _ id: String,
                              _ snapshot: [String: String], _ frames: [Data], _ credential: SmartLaundryCredential) async throws -> WasherCommand {
        switch target.module {
        case .nordic:
            var body: Object = snapshot
            body["type"] = 2
            body["command"] = "startWash"
            body["commandType"] = "wash_mode"
            body["deviceId"] = deviceID
            body["orderId"] = id
            let response = try await request("ble/data/report/nordic", credential: credential, body: body)
            guard let data = response["data"] as? Object, orderField(data["orderId"]) == nil,
                  [0,200].contains(integer(data["errorCode"] ?? 0) ?? -1),
                  let value = data["command"] as? String, let bytes = Data(washerHex: value) else {
                throw SmartLaundryBluetoothError.rejected
            }
            var order: Data?
            if let number = orderField(data["orderNo"]) {
                guard let bytes = Data(washerHex: number) else { throw SmartLaundryBluetoothError.rejected }
                order = bytes
            }
            return WasherCommand(order: order, packets: [bytes])
        case .cypress:
            let mac = target.address.washerHex
            let report = try await request("ble/data/report", credential: credential,
                                           body: ["macAddress": mac, "reportData": frames.map(\.washerHex)])
            if let data = report["data"] as? Object, integer(data["errorCode"] ?? 0) != 0 {
                throw SmartLaundryBluetoothError.rejected
            }
            try Task.checkCancellation()
            let response = try await request("ble/command/acquire", credential: credential,
                                             body: ["macAddress": mac, "command": "startWash"])
            guard let groups = response["data"] as? [Object], !groups.isEmpty else { throw SmartLaundryBluetoothError.rejected }
            var packets = [Data]()
            for group in groups {
                guard let values = group["packages"] as? [String], !values.isEmpty else { throw SmartLaundryBluetoothError.rejected }
                for value in values {
                    guard let packet = Data(washerHex: value) else { throw SmartLaundryBluetoothError.rejected }
                    packets.append(packet)
                }
            }
            return WasherCommand(order: nil, packets: packets)
        }
    }
    private func finishNordic(_ snapshot: [String: String], _ id: String, _ credential: SmartLaundryCredential) async throws {
        var body: Object = snapshot
        body["type"] = 3
        body["command"] = ""
        body["commandType"] = ""
        body["deviceId"] = id
        _ = try await request("ble/data/report/nordic", credential: credential, body: body)
    }
}
