import Foundation

extension SchoolLoginDestination {
    /// Only these service cookies may be restored independently of CAS. In particular
    /// a school parent-domain cookie is never treated as proof of a site session.
    public static func service(forCookieDomain domain: String) -> SchoolLoginDestination? {
        let host = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
        switch host.lowercased() {
        case "libsys.wust.edu.cn": return .library
        case "xg.wust.edu.cn": return .secondClass
        case "portal.wust.edu.cn", "portaltest.wust.edu.cn": return .campusShuttle
        default: return nil
        }
    }

    /// Only these failures may request site recovery. A site rejection alone
    /// does not authorize submitting credentials to CAS.
    func requiresRenewal(_ error: Error) -> Bool {
        if let failure = error as? WUSTFailure {
            // Never infer CAS expiry from a status, a generic login page or another service.
            switch (self, failure.service, failure.code) {
            case (.library, .library, .siteLogin), (.chaoxing, .chaoxing, .siteLogin),
                 (.campusNotices, .notices, .expired), (.campusShuttle, .campusShuttle, .expired),
                 (.secondClass, .secondClass, .siteLogin), (.personalCenter, .personalCenter, .expired): return true
            default: return false
            }
        }
        switch self {
        case .teaching: return false
        case .library:
            if case LibraryError.ssoFailed(.loginForm) = error { return true }
        case .secondClass:
            if case SecondClassError.loginForm = error { return true }
        case .chaoxing:
            if case ChaoxingInboxError.loginForm = error { return true }
        case .campusNotices:
            if case NoticeError.authenticationRequired = error { return true }
        case .campusShuttle:
            if case CampusShuttleError.authenticationRequired = error { return true }
        case .personalCenter:
            if case PersonalCenterError.authenticationRequired = error { return true }
            if case StudentAvatarError.authenticationRequired = error { return true }
        }
        return false
    }

    /// 是否需要用户完成登录。
    public var signInRequired: any Error {
        switch self {
        case .teaching: WUSTLoginClientError.notAuthenticated
        case .library: LibraryError.ssoFailed(.loginForm)
        case .secondClass: SecondClassError.loginForm
        case .chaoxing: ChaoxingInboxError.loginForm
        case .campusNotices: NoticeError.authenticationRequired
        case .campusShuttle: CampusShuttleError.authenticationRequired
        case .personalCenter: PersonalCenterError.authenticationRequired
        }
    }
}

extension WUSTLoginClient {
    /// The business endpoint must still validate these cookies. Importing them cannot
    /// sign the client in to school, grant access to teaching or replace a live jar.
    public func restoreServiceCookies(_ cookies: [HTTPCookie], for site: SchoolLoginDestination) throws -> Bool {
        do { return try restoreServiceCookiesCore(cookies, for: site) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func restoreServiceCookiesCore(_ cookies: [HTTPCookie], for site: SchoolLoginDestination) throws -> Bool {
        try checkActive(version)
        guard let jar = sessions.session.configuration.httpCookieStorage else {
            throw UndergraduateAuthServiceError.cookieStorageUnavailable
        }
        if !serviceCookies(for: site).isEmpty { return true }
        for cookie in cookies where SchoolLoginDestination.service(forCookieDomain: cookie.domain) == site &&
            cookie.isSecure && (cookie.expiresDate.map { $0 > Date() } ?? true) {
            jar.setCookie(cookie)
        }
        return !serviceCookies(for: site).isEmpty
    }

    /// 只导出目标站点对应的会话 Cookie。保存时按账号和站点隔离。
    public func serviceCookies(for site: SchoolLoginDestination) -> [HTTPCookie] {
        guard !loggingOut else { return [] }
        return (sessions.session.configuration.httpCookieStorage?.cookies ?? []).filter {
            SchoolLoginDestination.service(forCookieDomain: $0.domain) == site && !$0.value.isEmpty &&
                ($0.expiresDate.map { $0 > Date() } ?? true)
        }
    }

    /// 为目标站点恢复已有账号会话时使用的回调。
    public typealias SiteRenewal = @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient

    /// The caller supplies only an idempotent read, never the final action of a write.
    func siteRead<Value: Sendable>(
        _ site: SchoolLoginDestination, renew: SiteRenewal,
        perform read: @Sendable (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        let generation = version
        try checkActive(generation)
        let result: Value
        do {
            result = try await read(self)
        } catch where site.requiresRenewal(error) {
            try checkActive(generation)
            let renewed = try await renew(site)
            try checkActive(generation)
            guard renewed.belongs(to: username) else { throw WUSTLoginClientError.studentIDMismatch }
            result = try await read(renewed)
        }
        try checkActive(generation)
        return result
    }
}

/// One instance per signed-in account. Same-site callers share a task. Different
/// sites serialize credential entry without consuming one another's result.
@MainActor
public final class SchoolSiteSessions {
    private let username: String
    // A ticket can update the same client's cookie jar in place. Object identity
    // alone cannot tell a late rejection from a new expiration.
    private var clients: [SchoolLoginDestination: (client: WUSTLoginClient, revision: UUID)] = [:]
    private var attempted: Set<SchoolLoginDestination> = []
    private var pending: (site: SchoolLoginDestination, task: Task<WUSTLoginClient, Error>)?
    private var closed = false

    /// 为指定用户名建立独立的站点会话管理实例。
    public init(username: String) { self.username = username }

    /// Hosts can defer background school sign-in while a site owns the credential prompt.
    public var isRenewing: Bool { pending != nil }

    /// 取得已安装的站点客户端。返回 nil 时尚无可复用的客户端。
    public func client(for site: SchoolLoginDestination) -> WUSTLoginClient? { clients[site]?.client }

    /// 为当前账号登记指定子系统客户端。不会在此步骤提交登录凭证。
    public func install(_ client: WUSTLoginClient, for site: SchoolLoginDestination) throws {
        do { return try installCore(client, for: site) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func installCore(_ client: WUSTLoginClient, for site: SchoolLoginDestination) throws {
        guard !closed, site != .teaching else { throw CancellationError() }
        guard client.belongs(to: username) else { throw WUSTLoginClientError.studentIDMismatch }
        clients[site] = (client, UUID())
    }

    /// A verified business read ends the previous rejection. Allow a later, independent
    /// expiration to obtain another ticket without opening a retry loop on failure.
    public func confirm(_ site: SchoolLoginDestination, using client: WUSTLoginClient) {
        guard !closed, clients[site]?.client === client else { return }
        attempted.remove(site)
    }

    /// 移除指定站点的客户端，其他站点可继续使用各自的会话。
    public func invalidate(_ site: SchoolLoginDestination) { clients[site] = nil }

    /// 结束当前账号的站点会话管理。切换账号时应创建新的管理实例。
    public func close() {
        closed = true
        pending?.task.cancel()
        clients.removeAll()
    }

    /// The normal entry point for site reads. The host provides credentials once
    /// here, rather than wiring a renewal callback into every service method.
    public func read<Value: Sendable>(
        _ site: SchoolLoginDestination, using fallback: WUSTLoginClient,
        authenticate: @escaping @MainActor @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient,
        perform query: @Sendable (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        do { return try await readCore(site, using: fallback, authenticate: authenticate, perform: query) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func readCore<Value: Sendable>(
        _ site: SchoolLoginDestination, using fallback: WUSTLoginClient,
        authenticate: @escaping @MainActor @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient,
        perform query: @Sendable (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        guard !closed, site != .teaching else { throw CancellationError() }
        guard fallback.belongs(to: username) else { throw WUSTLoginClientError.studentIDMismatch }
        let installed = clients[site]
        let current = installed?.client ?? fallback
        let result = try await current.siteRead(site, renew: { destination in
            try await self.renew(destination, replacing: current, revision: installed?.revision) {
                try await authenticate(destination)
            }
        }, perform: query)
        guard !closed else { throw CancellationError() }
        return result
    }

    /// 为指定站点续期。同账号并发请求共享正在进行的认证流程。
    public func renew(
        _ site: SchoolLoginDestination, replacing rejected: WUSTLoginClient,
        authenticate: @escaping @MainActor @Sendable () async throws -> WUSTLoginClient
    ) async throws -> WUSTLoginClient {
        do { return try await renewCore(site, replacing: rejected, authenticate: authenticate) }
        catch { throw WUSTOperation.login.outward(error) }
    }

    func renewCore(
        _ site: SchoolLoginDestination, replacing rejected: WUSTLoginClient,
        authenticate: @escaping @MainActor @Sendable () async throws -> WUSTLoginClient
    ) async throws -> WUSTLoginClient {
        try await renew(site, replacing: rejected, revision: clients[site]?.revision, authenticate: authenticate)
    }

    private func renew(
        _ site: SchoolLoginDestination, replacing rejected: WUSTLoginClient, revision: UUID?,
        authenticate: @escaping @MainActor @Sendable () async throws -> WUSTLoginClient
    ) async throws -> WUSTLoginClient {
        guard rejected.belongs(to: username) else { throw WUSTLoginClientError.studentIDMismatch }
        guard site != .teaching else { throw site.signInRequired }
        while true {
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            if let current = clients[site], current.client !== rejected || current.revision != revision {
                return current.client
            }
            guard let pending else { break }
            if pending.site == site {
                return try await value(of: pending.task)
            }
            _ = await pending.task.result
        }
        guard attempted.insert(site).inserted else { throw site.signInRequired }
        clients[site] = nil
        let task = Task {
            defer { pending = nil }
            try Task.checkCancellation()
            let candidate: WUSTLoginClient
            do {
                candidate = try await authenticate()
            } catch {
                // A cancelled or inconclusive ticket exchange must not disable this
                // site until the account is closed. Keep explicit rejections latched.
                if !site.requiresRenewal(error) { attempted.remove(site) }
                throw error
            }
            try Task.checkCancellation()
            // An interactive login completed while credentials were being refreshed.
            if let current = clients[site] { return current.client }
            try install(candidate, for: site)
            return candidate
        }
        pending = (site, task)
        return try await value(of: task)
    }

    private func value(of task: Task<WUSTLoginClient, Error>) async throws -> WUSTLoginClient {
        let result = try await task.value
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        return result
    }
}
