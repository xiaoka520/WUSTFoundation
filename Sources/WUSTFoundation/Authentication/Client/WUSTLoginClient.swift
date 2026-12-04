import Foundation

public actor WUSTLoginClient {
    let sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?
    let username: String
    let otp: OTPManager
    let automaticOTPSleep: @Sendable (TimeInterval) async throws -> Void
    public static let otpHost = "auth.wust.edu.cn"
    private let ipv4Tunnel: IPv4Tunnel?
    let configuration: URLSessionConfiguration
    var sessions: SessionManager
    var authentication = AuthenticationCoordinator()
    var version = 0
    var loggingOut = false
    private var operation: (id: UUID, kind: OperationKind, task: Task<WUSTLoginResult, Error>)?

    enum OperationKind { case check, login }

    /// - Parameter otpSecretStore: where a *confirmed* OTP secret is kept. Default is the
    ///   Keychain, isolated by school host and this account. Inject `InMemoryOTPSecretStore`
    ///   for previews/tests. Nothing is written until the school accepted the OTP.
    /// - Parameter automaticOTPSleep: the one-second pause between automatic OTP attempts.
    ///   Default sleeps for real; tests inject an instant sleeper.
    public init(username: String, sessionConfiguration: URLSessionConfiguration = .ephemeral,
                allowsIPv6: Bool = false,
                otpSecretStore: OTPSecretStore = KeychainOTPSecretStore(),
                sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil,
                automaticOTPSleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }) throws {
        guard !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WUSTLoginClientError.invalidConfiguration
        }
        self.sessionDiagnostics = sessionDiagnostics
        self.username = username
        self.otp = OTPManager(store: otpSecretStore, account: username)
        self.automaticOTPSleep = automaticOTPSleep
        let configuration = (sessionConfiguration.copy() as? URLSessionConfiguration) ?? .ephemeral
        let tunnel = allowsIPv6 ? nil : try IPv4Tunnel(configuration: configuration)
        do { try tunnel?.apply(to: configuration) }
        catch { tunnel?.stop(); throw error }
        self.ipv4Tunnel = tunnel
        self.configuration = configuration
        self.sessions = SessionManager(session: Self.makeSession(configuration: configuration))
    }

    deinit {
        ipv4Tunnel?.stop()
        sessions.session.invalidateAndCancel()
        authentication.cancelAll()
    }

    public func logout() async throws {
        guard !loggingOut else { throw WUSTLoginClientError.operationInProgress }
        loggingOut = true
        defer { loggingOut = false }
        version += 1
        authentication.cancelAll()
        let task = cancelOperation()
        sessions.replace(with: Self.makeSession(configuration: configuration), state: .signedOut)
        if let task { _ = await task.result }
    }

    func requireIdleOperation() throws {
        guard !loggingOut, operation == nil else { throw WUSTLoginClientError.operationInProgress }
    }

    func cancelOperation() -> Task<WUSTLoginResult, Error>? {
        let task = operation?.task
        operation = nil
        task?.cancel()
        return task
    }

    func run(
        kind: OperationKind,
        cancelOnCallerCancellation: Bool = false,
        body: @escaping @Sendable () async throws -> WUSTLoginResult
    ) async throws -> WUSTLoginResult {
        guard !loggingOut else { throw WUSTLoginClientError.operationInProgress }
        if let active = operation {
            guard kind == .check && active.kind == .check else {
                throw WUSTLoginClientError.operationInProgress
            }
            return try await active.task.value
        }
        let id = UUID()
        let task = Task { try await body() }
        operation = (id, kind, task)
        defer { if operation?.id == id { operation = nil } }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            if cancelOnCallerCancellation { task.cancel() }
        }
    }

    func checkActive(_ expectedVersion: Int) throws {
        try Task.checkCancellation()
        guard version == expectedVersion, !loggingOut else { throw CancellationError() }
    }

    nonisolated static func makeSession(configuration: URLSessionConfiguration) -> URLSession {
        let copy = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        copy.httpCookieStorage = URLSessionConfiguration.ephemeral.httpCookieStorage
        copy.urlCache = nil
        return URLSession(configuration: copy)
    }
}
