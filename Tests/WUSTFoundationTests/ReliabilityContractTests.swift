import Foundation
import Testing
import Synchronization
@testable import WUSTFoundation

struct ReliabilityContractTests {
    @Test func P0ReliabilityContract() throws {
        let trace = ParsingDiagnostics.Trace(operation: .balance, id: UUID(), retry: 0, handler: nil)
        let cases: [(WUSTFailureReason, String, WUSTRecoveryAction)] = [
            (.campusCard(.accessExpired), "card.001", .refreshSession),
            (.campusCard(.noRefresh), "card.002", .authenticateService),
            (.campusCard(.refreshRejected), "card.003", .authenticateService),
            (.authentication(.wrongCode), "auth.004", .enterCode),
            (.authentication(.frozen), "auth.002", .none),
            (.http(401), "http.401", .none), (.http(403), "http.403", .none),
            (.http(429), "http.429", .retryLater), (.maintenance, "service.001", .retryLater),
            (.saveFailed, "storage.001", .retrySaving), (.redirect, "net.003", .none)
        ]
        for (reason, code, recovery) in cases {
            let failure = trace.map(reason)
            #expect(failure.code.rawValue == code)
            #expect(failure.recovery == recovery)
            #expect(failure.diagnosticID == trace.id)
        }
        for status in [500, 502, 503, 504] {
            #expect(trace.map(CampusCardError.httpStatus(status)).reason == .http(status))
        }
        #expect(trace.map(URLError(.httpTooManyRedirects)).code == .redirect)
        let pages: [(String, WUSTFailureReason)] = [
            ("<form id=\"pwdFromId\"></form>", .loginPage), ("<html>系统维护中</html>", .maintenance),
            ("<html>网关验证</html>", .gateway), ("<html>服务器异常</html>", .http(500)),
            ("<h1>Other</h1>", .unexpectedContent), (" \r\n", .empty)
        ]
        for (body, failure) in pages {
            #expect(throws: failure) { try ParsingDiagnostics.validate(Data(body.utf8), expecting: .json) }
        }
        #expect(throws: WUSTFailureReason.unexpectedContent) {
            try ParsingDiagnostics.validate(Data("{}".utf8), expecting: .html)
        }
    }

    @Test func P0ReliabilityRedaction() async throws {
        let events = Mutex<[WUSTDiagnosticEvent]>([])
        let trace = ParsingDiagnostics.Trace(operation: .balance, id: UUID(), retry: 0) { event in
            events.withLock { $0.append(event) }
        }
        let secret = "fixture-sensitive-value"
        let body = Data("{\"\(secret)\":false}".utf8)
        await #expect(throws: WUSTFailure.self) {
            try await trace.run { try JSONDecoder().decode([String: Int].self, from: body) }
        }
        let error = URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: secret])
        await #expect(throws: WUSTFailure.self) {
            try await trace.run { () -> Int in throw error }
        }
        let recorded = events.withLock { $0 }
        #expect(recorded.count == 2)
        #expect(recorded.first?.failure?.fieldPath == ["?"])
        #expect(recorded.last?.failure?.reason == .network(.timedOut))
        #expect(!String(reflecting: recorded).contains(secret))
        #expect(!recorded.contains { $0.failure?.localizedDescription.contains(secret) == true })
    }
}
