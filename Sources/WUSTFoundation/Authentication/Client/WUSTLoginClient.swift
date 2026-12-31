import Foundation

/// 按账号管理学校登录、子系统会话和教务查询。同一账号的调用方应复用一个实例。
public actor WUSTLoginClient {
    let sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?
    /// Save per account/device and pass back on the next client to reuse its school fingerprint.
    public nonisolated let deviceIdentifier: String
    let username: String
    let requireMatchingStudentID: Bool
    /// Confirm ownership before attaching a client to an account or exporting its cookies.
    public nonisolated func belongs(to account: String) -> Bool { username == account }
    let otp: OTPManager
    let automaticOTPSleep: @Sendable (TimeInterval) async throws -> Void
    /// 动态口令绑定的服务主机。
    public static let otpHost = "auth.wust.edu.cn"
    private(set) var ipv4Tunnel: IPv4Tunnel?
    private let directConfiguration: URLSessionConfiguration
    private(set) var configuration: URLSessionConfiguration
    let verifySiteLoginWithProfile: Bool
    let reuseTeachingReads: Bool
    var sessions: SessionManager
    var authentication = AuthenticationCoordinator()
    var profileRead: ProfileRead?
    var version = 0 { didSet { profileRead = nil } }
    var loggingOut = false
    private var operation: (id: UUID, kind: OperationKind, task: Task<WUSTLoginResult, Error>)?

    // A fresh CAS credential request can be shared. Cookie adoption, OTP submission
    // and other one-shot operations must never consume another operation's result.
    enum OperationKind { case check, credential, login }

    /// - Parameter requireMatchingStudentID: Set when username is a known student ID. Leave
    ///   disabled when discovering the account for a phone-number login.
    /// - Parameter otpSecretStore: where a *confirmed* OTP secret is kept. Default is the
    ///   Keychain, isolated by school host and this account. Inject `InMemoryOTPSecretStore`
    ///   for previews/tests. Nothing is written until the school accepted the OTP.
    /// - Parameter automaticOTPSleep: the one-second pause between automatic OTP attempts.
    ///   Default sleeps for real; tests inject an instant sleeper.
    public init(username: String, sessionConfiguration: URLSessionConfiguration = .ephemeral,
                allowsIPv6: Bool = false,
                deviceIdentifier: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
                reuseTeachingReads: Bool = false,
                requireMatchingStudentID: Bool = false,
                verifySiteLoginWithProfile: Bool = false,
                otpSecretStore: OTPSecretStore = KeychainOTPSecretStore(),
                sessionDiagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)? = nil,
                automaticOTPSleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }) throws {
        do {
            guard !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw WUSTLoginClientError.invalidConfiguration
            }
            guard deviceIdentifier.utf8.count == 32, deviceIdentifier.utf8.allSatisfy({
                (48...57).contains($0) || (97...102).contains($0)
            }) else { throw WUSTLoginClientError.invalidConfiguration }
            self.deviceIdentifier = deviceIdentifier
            self.sessionDiagnostics = sessionDiagnostics
            self.verifySiteLoginWithProfile = verifySiteLoginWithProfile
            self.reuseTeachingReads = reuseTeachingReads
            self.requireMatchingStudentID = requireMatchingStudentID
            self.username = username
            self.otp = OTPManager(store: otpSecretStore, account: username)
            self.automaticOTPSleep = automaticOTPSleep
            let configuration = (sessionConfiguration.copy() as? URLSessionConfiguration) ?? .ephemeral
            guard let base = configuration.copy() as? URLSessionConfiguration else {
                throw WUSTLoginClientError.invalidConfiguration
            }
            // Injected configurations may otherwise share the system credential store across accounts.
            configuration.urlCredentialStorage = nil
            base.urlCredentialStorage = nil
            self.directConfiguration = base
            let tunnel = allowsIPv6 ? nil : try IPv4Tunnel(configuration: configuration)
            do { try tunnel?.apply(to: configuration) }
            catch { tunnel?.stop(); throw error }
            self.ipv4Tunnel = tunnel
            self.configuration = configuration
            self.sessions = SessionManager(session: Self.makeSession(configuration: configuration, deviceIdentifier: deviceIdentifier))
        } catch { throw WUSTOperation.login.outward(error) }
    }

    deinit {
        ipv4Tunnel?.stop()
        sessions.session.invalidateAndCancel()
        authentication.cancelAll()
    }

    // After suspension the local CONNECT endpoint may refuse connections even
    // though school cookies are still valid. Rotate only the failed transport.
    func repairTransport(after error: Error, using failed: URLSession) throws -> Bool {
        guard (error as? URLError)?.code == .cannotConnectToHost, let old = ipv4Tunnel else { return false }
        guard sessions.session === failed else { return true }
        guard let config = directConfiguration.copy() as? URLSessionConfiguration else {
            throw WUSTLoginClientError.invalidConfiguration
        }
        let tunnel = try IPv4Tunnel(configuration: config)
        try tunnel.apply(to: config)
        guard let active = config.copy() as? URLSessionConfiguration else {
            throw WUSTLoginClientError.invalidConfiguration
        }
        active.httpCookieStorage = failed.configuration.httpCookieStorage
        active.urlCache = nil
        sessions.replaceTransport(with: URLSession(configuration: active))
        configuration = config
        ipv4Tunnel = tunnel
        old.stop()
        return true
    }

    /// 退出当前账号并使进行中的旧会话操作失效。切换账号前应等待退出完成。
    public func logout() async throws {
        do { return try await logoutCore() }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func logoutCore() async throws {
        guard !loggingOut else { throw WUSTLoginClientError.operationInProgress }
        loggingOut = true
        defer { loggingOut = false }
        let task = cancelOperation()
        discardAuthenticatedSession()
        if let task { _ = await task.result }
    }

    func discardAuthenticatedSession() {
        version += 1
        authentication.cancelAll()
        sessions.replace(with: Self.makeSession(configuration: configuration, deviceIdentifier: deviceIdentifier), state: .signedOut)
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
        try Task.checkCancellation()
        guard !loggingOut else { throw WUSTLoginClientError.operationInProgress }
        if kind == .credential, operation?.kind != .credential, sessions.signInState != .signedOut {
            // An existing account must first be checked using its original cookie jar.
            // Even a failed business check may not silently replace it with another login.
            return try await ensureSession()
        }
        if let active = operation {
            guard kind != .login && active.kind == kind else { throw WUSTLoginClientError.operationInProgress }
            let result = try await active.task.value
            try Task.checkCancellation()
            return result
        }
        if kind == .credential, let pending = authentication.pendingReAuth {
            throw AuthServerLoginError.reAuthRequired(pending.challenge)
        }
        let id = UUID()
        let task = Task {
            do {
                let result = try await body()
                try Task.checkCancellation()
                return result
            } catch {
                // URLSession may surface a cancelled task as URLError.cancelled.
                try Task.checkCancellation()
                throw error
            }
        }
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

    nonisolated static func makeSession(configuration: URLSessionConfiguration, deviceIdentifier: String? = nil) -> URLSession {
        let copy = (configuration.copy() as? URLSessionConfiguration) ?? .ephemeral
        copy.httpCookieStorage = URLSessionConfiguration.ephemeral.httpCookieStorage
        copy.urlCache = nil
        if let deviceIdentifier {
            AuthServerReAuthService.installDeviceFingerprint(deviceIdentifier, using: copy.httpCookieStorage)
        }
        return URLSession(configuration: copy)
    }
}
