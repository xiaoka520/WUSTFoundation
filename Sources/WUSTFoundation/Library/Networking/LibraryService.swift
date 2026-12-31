import Foundation

/// 通过图书馆会话查询借阅、预约、费用和书单。
public struct LibraryService: Sendable {
    private let pageSize: Int

    /// 设置借阅查询的默认每页条数，取值限制在 1 到 100。
    public init(pageSize: Int = 100) {
        self.pageSize = min(max(pageSize, 1), 100)
    }

    /// 在同一图书馆会话中读取统计、当前借阅和即将到期的首屏数据。
    public func fetchDashboard(
        using session: URLSession
    ) async throws -> LibraryDashboard {
        do { return try await fetchDashboardCore(using: session) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchDashboardCore(
        using session: URLSession
    ) async throws -> LibraryDashboard {
        try await withLibraryCookie(using: session) { cookie in
            let statistics = try await fetchStatisticsCore(cookie: cookie, using: session)
            let currentLoans = try await fetchCurrentLoansCore(cookie: cookie, using: session)
            let overdueSoon = try await fetchOverdueSoonCore(cookie: cookie, using: session)
            return LibraryDashboard(
                statistics: statistics,
                currentLoans: currentLoans,
                overdueSoon: overdueSoon
            )
        }
    }

    /// 读取借阅统计。缺少有效借阅数量或欠费金额格式错误时抛出错误。
    public func fetchStatistics(cookie: String, using session: URLSession) async throws -> LibraryStatistics {
        do { return try await fetchStatisticsCore(cookie: cookie, using: session) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchStatisticsCore(cookie: String, using session: URLSession) async throws -> LibraryStatistics {
        let request = try LibraryRequestFactory().makeStatisticsRequest(cookie: cookie)
        let payload = try await fetchPayload(request, using: session)
        let fields = try record(from: payload)
        return try Self.statistics(fields)
    }

    static func statistics(_ fields: LibraryRecord) throws -> LibraryStatistics {
        guard let loans = fields["loanCount"]?.integerValue, loans >= 0 else { throw LibraryError.payloadFailure(.invalidStatistics) }
        let result = LibraryStatistics(fields: fields)
        if let amount = fields["fineSum"], amount != .null, result.fineSum == nil {
            if case .string = amount { throw WUSTOperation.libraryPage.issue(.format, "fineSum") }
            throw WUSTOperation.libraryPage.issue(.type, "fineSum")
        }
        return result
    }

    /// 按页读取当前借阅。页码从 1 开始，省略每页条数时使用初始化配置。
    public func fetchCurrentLoans(
        cookie: String,
        page: Int = 1,
        pageSize: Int? = nil,
        using session: URLSession
    ) async throws -> LibraryPage<LibraryLoan> {
        do { return try await fetchCurrentLoansCore(cookie: cookie, page: page, pageSize: pageSize, using: session) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchCurrentLoansCore(
        cookie: String,
        page: Int = 1,
        pageSize: Int? = nil,
        using session: URLSession
    ) async throws -> LibraryPage<LibraryLoan> {
        let size = pageSize ?? self.pageSize
        let request = try LibraryRequestFactory().makeCurrentLoansRequest(cookie: cookie, page: page, pageSize: size)
        return try await fetchPage(
            request, requestedPage: page, requestedSize: size, using: session
        )
    }

    /// 按页读取即将到期的借阅记录。使用当前账号的图书馆 Cookie。
    public func fetchOverdueSoon(
        cookie: String,
        page: Int = 1,
        pageSize: Int? = nil,
        using session: URLSession
    ) async throws -> LibraryPage<LibraryLoan> {
        do { return try await fetchOverdueSoonCore(cookie: cookie, page: page, pageSize: pageSize, using: session) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchOverdueSoonCore(
        cookie: String,
        page: Int = 1,
        pageSize: Int? = nil,
        using session: URLSession
    ) async throws -> LibraryPage<LibraryLoan> {
        let size = pageSize ?? self.pageSize
        let request = try LibraryRequestFactory().makeOverdueSoonRequest(cookie: cookie, page: page, pageSize: size)
        return try await fetchPage(
            request, requestedPage: page, requestedSize: size, using: session
        )
    }

    /// 按页查询预约记录，默认每页 5 条。
    public func fetchRequests(
        cookie: String, page: Int = 1, pageSize: Int = 5, using session: URLSession
    ) async throws -> LibraryPage<LibraryRecord> {
        do { return try await fetchRequestsCore(cookie: cookie, page: page, pageSize: pageSize, using: session) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchRequestsCore(
        cookie: String, page: Int = 1, pageSize: Int = 5, using session: URLSession
    ) async throws -> LibraryPage<LibraryRecord> {
        let request = try LibraryRequestFactory().makeRequestsRequest(cookie: cookie, page: page, pageSize: pageSize)
        return try await fetchRecords(request, requestedPage: page, requestedSize: pageSize, using: session)
    }

    /// 按页查询费用明细，默认每页 10 条。
    public func fetchFines(
        cookie: String, page: Int = 1, pageSize: Int = 10, using session: URLSession
    ) async throws -> LibraryPage<LibraryRecord> {
        do { return try await fetchFinesCore(cookie: cookie, page: page, pageSize: pageSize, using: session) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchFinesCore(
        cookie: String, page: Int = 1, pageSize: Int = 10, using session: URLSession
    ) async throws -> LibraryPage<LibraryRecord> {
        let request = try LibraryRequestFactory().makeFinesRequest(cookie: cookie, page: page, pageSize: pageSize)
        return try await fetchRecords(request, requestedPage: page, requestedSize: pageSize, using: session)
    }

    /// 列出当前账号的书单，保留服务返回的书单字段。
    public func fetchBooklists(cookie: String, using session: URLSession) async throws -> [LibraryBooklist] {
        do { return try await fetchBooklistsCore(cookie: cookie, using: session) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchBooklistsCore(cookie: String, using session: URLSession) async throws -> [LibraryBooklist] {
        let request = try LibraryRequestFactory().makeBooklistsRequest(cookie: cookie)
        let payload = try await fetchPayload(request, using: session)
        guard case .array(let items) = payload else { throw LibraryError.payloadFailure(.invalidBooklists) }
        return try items.map { try LibraryBooklist(fields: record(from: $0)) }
    }

    /// 用书单列表返回的标识符读取书单详情。
    public func fetchBooklistInfo(
        id: String, cookie: String, using session: URLSession
    ) async throws -> LibraryBooklist {
        do { return try await fetchBooklistInfoCore(id: id, cookie: cookie, using: session) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchBooklistInfoCore(
        id: String, cookie: String, using session: URLSession
    ) async throws -> LibraryBooklist {
        let request = try LibraryRequestFactory().makeBooklistInfoRequest(id: id, cookie: cookie)
        let payload = try await fetchPayload(request, using: session)
        return try LibraryBooklist(fields: record(from: payload))
    }

    /// 用书单标识符按页读取书目，默认每页 10 条。
    public func fetchBooklistBooks(
        id: String, cookie: String, page: Int = 1, pageSize: Int = 10, using session: URLSession
    ) async throws -> LibraryPage<LibraryRecord> {
        do { return try await fetchBooklistBooksCore(id: id, cookie: cookie, page: page, pageSize: pageSize, using: session) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchBooklistBooksCore(
        id: String, cookie: String, page: Int = 1, pageSize: Int = 10, using session: URLSession
    ) async throws -> LibraryPage<LibraryRecord> {
        let request = try LibraryRequestFactory().makeBooklistBooksRequest(
            id: id, cookie: cookie, page: page, pageSize: pageSize
        )
        return try await fetchRecords(request, requestedPage: page, requestedSize: pageSize, using: session)
    }

    func withLibraryCookie<Value: Sendable>(
        using session: URLSession,
        perform query: @Sendable (String) async throws -> Value
    ) async throws -> Value {
        let factory = LibraryRequestFactory()
        let url = try factory.statisticsURL()
        do {
            guard let cookie = readCookie(for: url, using: session) else { throw LibraryError.authenticationRequired }
            return try await query(cookie)
        } catch LibraryError.authenticationRequired {
            try Task.checkCancellation()
            try await LibraryAuthentication.establish(using: session)
            guard let cookie = readCookie(for: url, using: session) else {
                throw LibraryError.ssoFailed(.missingLibrarySession)
            }
            do { _ = try await fetchStatisticsCore(cookie: cookie, using: session) }
            catch LibraryError.authenticationRequired { throw LibraryError.ssoFailed(.statisticsRejected) }
            do { return try await query(cookie) }
            catch LibraryError.authenticationRequired { throw LibraryError.ssoFailed(.queryRejected) }
        }
    }

    private func fetchRecords(
        _ request: URLRequest, requestedPage: Int, requestedSize: Int, using session: URLSession
    ) async throws -> LibraryPage<LibraryRecord> {
        let payload = try await fetchPayload(request, using: session)
        // A record list without paging fields is a confirmed complete array.
        let page = try LibraryPageParser().parse(payload, requestedPage: requestedPage, requestedSize: requestedSize)
        return try page.map { try record(from: $0) }
    }

    private func fetchPage(
        _ request: URLRequest,
        requestedPage: Int,
        requestedSize: Int,
        using session: URLSession
    ) async throws -> LibraryPage<LibraryLoan> {
        let payload = try await fetchPayload(request, using: session)
        let page = try LibraryPageParser().parse(payload, requestedPage: requestedPage, requestedSize: requestedSize)
        return try page.map { try decodeLoan(record(from: $0)) }
    }

    private func fetchPayload(_ request: URLRequest, using session: URLSession) async throws -> LibraryJSONValue {
        let data = try await LibraryPageLoader().fetch(request, using: session)
        let json = try WUSTOperation.libraryPage.decode(LibraryJSONValue.self, from: data)
        guard case .object(let root) = json else { return json }
        if let value = root["code"] {
            guard let code = value.integerValue else { throw LibraryError.payloadFailure(.invalidCode) }
            if code == 401 || code == 302 { throw LibraryError.authenticationRequired }
            guard code == 0 || code == 200 else { throw LibraryError.serviceRejected(code) }
            guard let payload = root["data"] else { throw LibraryError.payloadFailure(.missingData) }
            return payload
        }
        return root["data"] ?? json
    }

    private func record(from value: LibraryJSONValue) throws -> LibraryRecord {
        guard case .object(let fields) = value else { throw LibraryError.payloadFailure(.invalidRecord) }
        return fields
    }

    private func decodeLoan(_ fields: LibraryRecord) throws -> LibraryLoan {
        do {
            return try JSONDecoder().decode(LibraryLoan.self, from: JSONEncoder().encode(fields))
        } catch {
            throw LibraryError.payloadFailure(.invalidLoan)
        }
    }

    private func readCookie(for url: URL, using session: URLSession) -> String? {
        let cookies = session.configuration.httpCookieStorage?.cookies(for: url) ?? []
        guard let cookie = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"], !cookie.isEmpty else {
            return nil
        }
        return cookie
    }
}
