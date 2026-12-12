import Foundation
import Testing
@testable import WUSTFoundation

@MainActor
struct SchoolSiteSessionsTests {
    @Test func concurrentReadsShareRenewalWithoutSharingAccountsOrSites() async throws {
        let sessions = SchoolSiteSessions(username: "student")
        let first = try WUSTLoginClient(username: "student", allowsIPv6: true)
        let renewed = try WUSTLoginClient(username: "student", allowsIPv6: true)
        let other = try WUSTLoginClient(username: "other", allowsIPv6: true)
        var calls = 0
        @MainActor func read() async throws -> Bool {
            try await sessions.read(.chaoxing, using: first, authenticate: { site in
                #expect(site == .chaoxing)
                calls += 1
                await Task.yield()
                return renewed
            }) { client in
                if client === first { throw ChaoxingInboxError.loginForm }
                return client === renewed
            }
        }
        let left = Task { try await read() }
        let right = Task { try await read() }
        let values = try await [left.value, right.value]
        #expect(values == [true, true])
        #expect(calls == 1)
        #expect(sessions.client(for: .secondClass) == nil)
        #expect(throws: WUSTLoginClientError.studentIDMismatch) { try sessions.install(other, for: .library) }
        sessions.close()
        #expect(sessions.client(for: .chaoxing) == nil)
        await #expect(throws: CancellationError.self) { try await read() }
    }
}
