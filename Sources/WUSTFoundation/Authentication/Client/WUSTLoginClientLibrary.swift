import Foundation

extension WUSTLoginClient {
    /// Run a read-only library query. Only an explicit CAS sign-in form can request
    /// one host-authorized renewal. Errors from the second read propagate directly.
    public func withLibrarySession<Value: Sendable>(
        renewSession: @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient,
        perform query: @Sendable (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        do { return try await withLibrarySessionCore(renewSession: renewSession, perform: query) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func withLibrarySessionCore<Value: Sendable>(
        renewSession: @Sendable (SchoolLoginDestination) async throws -> WUSTLoginClient,
        perform query: @Sendable (WUSTLoginClient) async throws -> Value
    ) async throws -> Value {
        try await siteRead(.library, renew: renewSession, perform: query)
    }

    public func ensureLibrarySession() async throws -> LibraryStatistics {
        do { return try await ensureLibrarySessionCore() }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func ensureLibrarySessionCore() async throws -> LibraryStatistics {
        try await fetchLibraryStatistics()
    }

    public func fetchLibraryDashboard(pageSize: Int = 100) async throws -> LibraryDashboard {
        do { return try await fetchLibraryDashboardCore(pageSize: pageSize) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchLibraryDashboardCore(pageSize: Int = 100) async throws -> LibraryDashboard {
        try await withSiteSession { session in
            try await LibraryService(pageSize: pageSize).fetchDashboardCore(
                using: session
            )
        }
    }

    public func fetchLibraryStatistics() async throws -> LibraryStatistics {
        do { return try await fetchLibraryStatisticsCore() }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchLibraryStatisticsCore() async throws -> LibraryStatistics {
        try await withLibraryQuery { service, cookie, session in
            try await service.fetchStatisticsCore(cookie: cookie, using: session)
        }
    }

    public func fetchLibraryCurrentLoans(page: Int = 1, pageSize: Int = 10) async throws -> LibraryPage<LibraryLoan> {
        do { return try await fetchLibraryCurrentLoansCore(page: page, pageSize: pageSize) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchLibraryCurrentLoansCore(page: Int = 1, pageSize: Int = 10) async throws -> LibraryPage<LibraryLoan> {
        try await withLibraryQuery { service, cookie, session in
            try await service.fetchCurrentLoansCore(cookie: cookie, page: page, pageSize: pageSize, using: session)
        }
    }

    public func fetchLibraryOverdueSoon(page: Int = 1, pageSize: Int = 10) async throws -> LibraryPage<LibraryLoan> {
        do { return try await fetchLibraryOverdueSoonCore(page: page, pageSize: pageSize) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchLibraryOverdueSoonCore(page: Int = 1, pageSize: Int = 10) async throws -> LibraryPage<LibraryLoan> {
        try await withLibraryQuery { service, cookie, session in
            try await service.fetchOverdueSoonCore(cookie: cookie, page: page, pageSize: pageSize, using: session)
        }
    }

    public func fetchLibraryRequests(page: Int = 1, pageSize: Int = 5) async throws -> LibraryPage<LibraryRecord> {
        do { return try await fetchLibraryRequestsCore(page: page, pageSize: pageSize) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchLibraryRequestsCore(page: Int = 1, pageSize: Int = 5) async throws -> LibraryPage<LibraryRecord> {
        try await withLibraryQuery { service, cookie, session in
            try await service.fetchRequestsCore(cookie: cookie, page: page, pageSize: pageSize, using: session)
        }
    }

    public func fetchLibraryFines(page: Int = 1, pageSize: Int = 10) async throws -> LibraryPage<LibraryRecord> {
        do { return try await fetchLibraryFinesCore(page: page, pageSize: pageSize) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchLibraryFinesCore(page: Int = 1, pageSize: Int = 10) async throws -> LibraryPage<LibraryRecord> {
        try await withLibraryQuery { service, cookie, session in
            try await service.fetchFinesCore(cookie: cookie, page: page, pageSize: pageSize, using: session)
        }
    }

    public func fetchLibraryBooklists() async throws -> [LibraryBooklist] {
        do { return try await fetchLibraryBooklistsCore() }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchLibraryBooklistsCore() async throws -> [LibraryBooklist] {
        try await withLibraryQuery { service, cookie, session in
            try await service.fetchBooklistsCore(cookie: cookie, using: session)
        }
    }

    public func fetchLibraryBooklistInfo(id: String) async throws -> LibraryBooklist {
        do { return try await fetchLibraryBooklistInfoCore(id: id) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchLibraryBooklistInfoCore(id: String) async throws -> LibraryBooklist {
        try await withLibraryQuery { service, cookie, session in
            try await service.fetchBooklistInfoCore(id: id, cookie: cookie, using: session)
        }
    }

    public func fetchLibraryBooklistBooks(
        id: String, page: Int = 1, pageSize: Int = 10
    ) async throws -> LibraryPage<LibraryRecord> {
        do { return try await fetchLibraryBooklistBooksCore(id: id, page: page, pageSize: pageSize) }
        catch { throw WUSTOperation.libraryPage.outward(error) }
    }

    func fetchLibraryBooklistBooksCore(
        id: String, page: Int = 1, pageSize: Int = 10
    ) async throws -> LibraryPage<LibraryRecord> {
        try await withLibraryQuery { service, cookie, session in
            try await service.fetchBooklistBooksCore(id: id, cookie: cookie, page: page, pageSize: pageSize, using: session)
        }
    }

    private func withLibraryQuery<Value: Sendable>(
        _ query: @Sendable (LibraryService, String, URLSession) async throws -> Value
    ) async throws -> Value {
        try await withSiteSession { session in
            let service = LibraryService()
            return try await service.withLibraryCookie(using: session) { cookie in
                try await query(service, cookie, session)
            }
        }
    }
}
