import Foundation
import Testing
@testable import WUSTFoundation

@MainActor
struct SchoolSiteSessionsTests {
    @Test func resumeAfterLongSuspensionAndNetworkChange() async throws {
        let sessions = SchoolSiteSessions(username: "student")
        defer { sessions.close() }
        let client = try WUSTLoginClient(username: "student", allowsIPv6: true)
        func cookie(_ seconds: TimeInterval) throws -> HTTPCookie {
            try #require(HTTPCookie(properties: [.name: "fixture", .value: "fixture", .path: "/",
                .domain: "xg.wust.edu.cn", .secure: "TRUE", .expires: Date().addingTimeInterval(seconds)]))
        }
        #expect(try await !client.restoreServiceCookies([cookie(-86400)], for: .secondClass))
        #expect(try await client.restoreServiceCookies([cookie(3600)], for: .secondClass))
        try sessions.install(client, for: .secondClass)
        var exchanges = 0
        for code in [URLError.Code.networkConnectionLost, .notConnectedToInternet] {
            await #expect {
                try await sessions.read(.secondClass, using: client, authenticate: { _ in
                    exchanges += 1
                    return client
                }) { _ -> Bool in throw URLError(code) }
            } throws: { ($0 as? WUSTFailure)?.reason == .network(code) }
        }
        let restored = try await sessions.read(.secondClass, using: client, authenticate: { _ in
            exchanges += 1
            return client
        }) { owner in await owner.serviceCookies(for: .secondClass).count }
        #expect(restored == 1)
        #expect(exchanges == 0)
        for reason in [WUSTFailureReason.maintenance, .loginPage, .http(401), .http(403), .redirect, .format] {
            let failure = WUSTOperation.secondClassTranscript.failure(for: reason)
            #expect(!SchoolLoginDestination.secondClass.requiresRenewal(failure))
        }
    }

    @Test func inconclusiveExchangeCanRetryButClosedSessionCannotPublish() async throws {
        let sessions = SchoolSiteSessions(username: "student")
        let first = try WUSTLoginClient(username: "student", allowsIPv6: true)
        await #expect {
            try await sessions.renew(.library, replacing: first) { throw URLError(.timedOut) }
        } throws: { ($0 as? WUSTFailure)?.reason == .network(.timedOut) }
        var started = false
        await #expect(throws: CancellationError.self) {
            try await sessions.renew(.library, replacing: first) {
                started = true
                sessions.close()
                return first
            }
        }
        #expect(started)
        #expect(sessions.client(for: .library) == nil)
    }

    @Test func scopedRestoreCannotAdoptSchoolCookiesOrReplaceLiveService() async throws {
        let client = try WUSTLoginClient(username: "student", allowsIPv6: true)
        func cookie(_ host: String, value: String = "saved") throws -> HTTPCookie {
            try #require(HTTPCookie(properties: [
                .domain: host, .name: "fixture", .value: value, .path: "/", .secure: "TRUE"
            ]))
        }
        let saved = try [cookie("auth.wust.edu.cn"), cookie(".wust.edu.cn"), cookie("xg.wust.edu.cn"), cookie("libsys.wust.edu.cn")]
        #expect(try await client.restoreServiceCookies(saved, for: .library))
        #expect(try await client.restoreServiceCookies([cookie("libsys.wust.edu.cn", value: "older")], for: .library))
        #expect(await client.serviceCookies(for: .library).map(\.value) == ["saved"])
        #expect(await client.serviceCookies(for: .secondClass).isEmpty)
        await #expect {
            try await client.withSchoolSession { _ in true }
        } throws: { ($0 as? WUSTFailure)?.code == .expired }
        try await client.logout()
        #expect(await client.serviceCookies(for: .library).isEmpty)
    }

    @Test func lateRejectionReusesATicketAlreadyExchangedOnTheSameClient() async throws {
        let sessions = SchoolSiteSessions(username: "student")
        defer { sessions.close() }
        let client = try WUSTLoginClient(username: "student", allowsIPv6: true)
        try sessions.install(client, for: .campusNotices)
        let (started, didStart) = AsyncStream<Void>.makeStream()
        let (resume, release) = AsyncStream<Void>.makeStream()
        let late = Task {
            try await sessions.read(.campusNotices, using: client, authenticate: { _ in
                Issue.record("The earlier response must not spend a second ticket")
                return client
            }) { owner in
                if case .terminated = didStart.yield() { return owner === client }
                didStart.finish()
                for await _ in resume {}
                throw NoticeError.authenticationRequired
            }
        }
        for await _ in started { break }
        let renewed = try await sessions.renew(.campusNotices, replacing: client) { client }
        sessions.confirm(.campusNotices, using: renewed)
        release.finish()
        #expect(try await late.value)
    }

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
        sessions.confirm(.chaoxing, using: renewed)
        let next = try await sessions.renew(.chaoxing, replacing: renewed) { first }
        #expect(next === first)
        #expect { try sessions.install(other, for: .library) } throws: { ($0 as? WUSTFailure)?.code == .accountMismatch }
        sessions.close()
        #expect(sessions.client(for: .chaoxing) == nil)
        await #expect(throws: CancellationError.self) { try await read() }
    }
}
