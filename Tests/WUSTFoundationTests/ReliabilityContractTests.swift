import Foundation
import Testing
@testable import WUSTFoundation

struct ReliabilityContractTests {
    @Test func redirectLoopAndPublicEntryContract() async throws {
        let gate = HTTPRedirectGate(policy: .sameOrigin)
        for _ in 0..<12 { #expect(gate.acceptHop()) }
        #expect(!gate.acceptHop())
        #expect { try gate.checkRefused() } throws: {
            WUSTOperation.transport.failure(for: $0).code == .redirect
        }
        #expect { try WUSTLoginClient(username: "") } throws: { ($0 as? WUSTFailure)?.code == .input }
        #expect { try WeLearnClient(account: "") } throws: { ($0 as? WUSTFailure)?.service == .weLearn }
        let client = try WUSTLoginClient(username: "fixture", allowsIPv6: true)
        await #expect { try await client.fetchStudentNickname() } throws: {
            guard let e = $0 as? WUSTFailure else { return false }
            return e.operation == .personalProfile && e.code == .expired
        }
        #expect(Set(WUSTErrorCode.allCases.map(\.rawValue)).count == WUSTErrorCode.allCases.count)
        #expect(WUSTErrorCode.allCases.allSatisfy { !$0.message.isEmpty })
    }

    @Test func nestedSiteRecoveryAndResendDelay() throws {
        let expired = try #require(WUSTOperation.login.outward(NoticeError.authenticationRequired) as? WUSTFailure)
        #expect(expired.operation == .notice)
        #expect(SchoolLoginDestination.campusNotices.requiresRenewal(expired))
        #expect(!SchoolLoginDestination.personalCenter.requiresRenewal(expired))
        let blocked = WUSTOperation.login.outward(NoticeError.unexpectedStatusCode(403))
        #expect(!SchoolLoginDestination.campusNotices.requiresRenewal(blocked))
        let rejection = AuthServerPasswordRecoveryError.rejected(code: "sensitive", message: "sensitive", retryAfterSeconds: 45)
        let failure = WUSTOperation.recoverPassword.failure(for: rejection)
        #expect(failure.retryAfterSeconds == 45)
        #expect(failure.diagnosticCopy.retryAfterSeconds == nil)
        #expect(!String(reflecting: failure).contains("sensitive"))
    }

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
        for (body, failure) in CompatibilitySamples.unexpectedPages {
            #expect(throws: failure) { try ParsingDiagnostics.validate(Data(body.utf8), expecting: .json) }
        }
        #expect(throws: WUSTFailureReason.unexpectedContent) {
            try ParsingDiagnostics.validate(Data("{}".utf8), expecting: .html)
        }
    }

    @Test func P0ReliabilityRedaction() async throws {
        let events = TestLocked<[WUSTDiagnosticEvent]>([])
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

extension ReliabilityContractTests {
    @Test func serviceFailuresKeepTheirRecoveryBoundary() async throws {
        let cases: [(WUSTOperation, any Error, WUSTErrorCode, WUSTRecoveryAction)] = [
            (.educgLogin, EducgLoginError.expired, .challengeExpired, .authenticateService),
            (.educgTasks, EducgError.loginRequired, .expired, .authenticateService),
            (.registerPasskey, LocalPasskeyAuthenticator.Failure.keyUnavailable, .localKeyUnavailable, .none),
            (.login, AuthServerPasskeyError.unavailable, .passkeyUnavailable, .none),
            (.login, AuthServerPasskeyError.invalidAssertion, .format, .none),
            (.utilityChange, UtilityClient.Failure.rejected(-87), .agreementRequired, .none),
            (.registerPasskey, PasskeyRegistrationError.completionUncertain, .unconfirmed, .checkResult),
            (.registerPasskey, PasskeyRegistrationError.unexpectedStatusCode(403), .forbidden, .none),
            (.recoverPassword, AuthServerPasswordRecoveryError.additionalIdentityVerificationRequired, .gateway, .verifyInBrowser),
            (.weLearnTasks, WeLearnTaskError.incompleteList, .partial, .none),
            (.personalProfile, PersonalCenterError.authenticationRequired, .expired, .authenticateService),
            (.secondClassTranscript, SecondClassError.unexpectedRedirect, .redirect, .none),
            (.zhihuishuLogin, ZhihuishuLoginError.unexpectedStatusCode(503), .server, .retryLater),
            (.yuketangProfile, YuketangError.accountMismatch, .accountMismatch, .none),
            (.laundryChange, SmartLaundryCheckoutError.uncertain, .unconfirmed, .checkResult)
        ]
        for (operation, source, code, recovery) in cases {
            let id = UUID()
            do {
                try await operation.perform(diagnosticID: id) { throw source }
                Issue.record("Expected rejection")
            } catch let failure as WUSTFailure {
                #expect(failure.diagnosticID == id)
                #expect(failure.operation == operation && failure.code == code)
                #expect(failure.recovery == recovery)
            }
        }
        let sensitive = "sensitive-value-123456"
        let rejection = PasskeyRegistrationError.requestRejected(endpoint: sensitive, code: sensitive, reason: sensitive)
        #expect(!rejection.localizedDescription.contains(sensitive))
        #expect(!String(reflecting: WUSTOperation.registerPasskey.failure(for: rejection)).contains(sensitive))
        await #expect(throws: CancellationError.self) {
            try await WUSTOperation.laundryDiscovery.perform { throw URLError(.cancelled) }
        }
    }

    @Test func scopedProfileRejectsMaintenanceAndWrongAccount() async throws {
        for (body, code) in [
            ("<html>系统维护中</html>", WUSTErrorCode.maintenance),
            (#"{"success":true,"login_status":true,"data":{}}"#, .missing),
            (#"{"success":true,"login_status":true,"data":{"user_number":false}}"#, .type),
            (#"{"success":true,"login_status":true,"data":{"user_number":"other"}}"#, .accountMismatch)
        ] {
            do {
                _ = try await WUSTOperation.yuketangProfile.perform {
                    try YuketangSession.verify(Data(body.utf8), studentID: "fixture")
                }
                Issue.record("Invalid profile was accepted")
            } catch let failure as WUSTFailure {
                #expect(failure.code == code)
                #expect(!failure.requiresReauthentication)
            }
        }
    }
}

extension ReliabilityContractTests {
    @Test func directResponsesExposeSafeCausesWithoutTrace() throws {
        let fields: [([String: Any], WUSTErrorCode, [String])] = [
            ([:], .missing, ["data"]),
            (["data": NSNull()], .null, ["data"]),
            (["data": false], .type, ["data"]),
            (["data": ["devices": "sensitive-value"]], .type, ["data", "devices"])
        ]
        for (object, code, path) in fields {
            do {
                _ = try WUSTOperation.laundryDiscovery.required(object, "data.devices", as: [[String: Any]].self)
                Issue.record("Invalid input was accepted")
            } catch let failure as WUSTFailure {
                #expect(failure.code == code && failure.fieldPath == path)
                #expect(failure.operation == .laundryDiscovery)
                #expect(!String(reflecting: failure).contains("sensitive-value"))
            }
        }
        let data = Data(#"{"code":false}"#.utf8)
        #expect { try AuthServerReAuthService.submitAnswerCode(data) } throws: {
            guard let failure = $0 as? WUSTFailure else { return false }
            return failure.code == .type && failure.operation == .submitCode && failure.fieldPath == ["code"]
        }
    }
}

@Test func schemaDiagnosticsDistinguishBooleanNullAndMissing() {
    let events = TestLocked<[WUSTDiagnosticEvent]>([])
    let trace = ParsingDiagnostics.Trace(operation: .balance, id: UUID(), retry: 0) { event in
        events.withLock { $0.append(event) }
    }
    ParsingDiagnostics.$trace.withValue(trace) {
        for object: [String: Any] in [[:], ["data": NSNull()], ["data": true], ["data": ["amount": true]]] {
            #expect(throws: WUSTFailure.self) {
                try WUSTOperation.balance.required(object, "data.amount", as: Int.self)
            }
        }
        _ = WUSTOperation.balance.badField("private-test-value", "data.amount", expected: Int.self)
    }
    let results = events.withLock { $0 }
    #expect(results.map(\.actualField) == [.missing, .null, .boolean, .boolean, .string])
    #expect(results.map(\.expectedField) == [.object, .object, .object, .number, .number])
    #expect(results.first?.failure?.fieldPath == ["data"])
    #expect(!String(reflecting: results).contains("private-test-value"))
}
