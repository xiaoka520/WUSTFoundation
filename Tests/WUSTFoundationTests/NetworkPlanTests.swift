import Foundation
import Testing
@testable import WUSTFoundation

struct NetworkPlanTests {
    @Test func networkPlanTimeoutAndErrorMapping() throws {
        let url = try #require(URL(string: "https://example.invalid/read"))
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = Data("sample".utf8)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        let timed = HTTPTransport.timedRequest(request, configuration: config)
        #expect(timed.timeoutInterval == 5)
        #expect(timed.httpBody == request.httpBody && timed.httpMethod == "POST")
        config.timeoutIntervalForRequest = 30
        #expect(HTTPTransport.timedRequest(request, configuration: config).timeoutInterval == 15)
        config.timeoutIntervalForResource = 3
        #expect(HTTPTransport.timedRequest(request, configuration: config).timeoutInterval == 3)
        let redirected = NSError(domain: NSURLErrorDomain, code: URLError.redirectToNonExistentLocation.rawValue)
        #expect(WUSTOperation.notice.failure(for: redirected).reason == .redirect)
        #expect(WUSTOperation.deviceRead.failure(for: URLError(.dataLengthExceedsMaximum)).reason == .tooLarge)
    }

    @Test func networkPlanWriteOutcomes() {
        let writes: [WUSTOperation] = [.deviceChange, .utilityChange, .showerPayment, .laundryChange, .cardChange, .evaluationChange]
        for operation in writes {
            let input = operation.failure(for: WUSTFailureReason.business(.input))
            #expect(input.submissionOutcome == .notSubmitted)
            let denied = operation.failure(for: WUSTFailureReason.business(.denied))
            #expect(denied.submissionOutcome == .rejected)
            let lost: [WUSTFailureReason] = [.network(.timedOut), .tooLarge, .redirect, .maintenance,
                                             .http(503), .format, .empty, .business(.unconfirmed)]
            for cause in lost {
                let failure = operation.failure(for: cause)
                #expect(failure.submissionOutcome == .unknown)
                #expect(failure.recovery == .checkResult && !failure.isRetryable)
            }
            let limited = operation.failure(for: WUSTFailureReason.http(429))
            #expect(limited.submissionOutcome == .rejected && !limited.isRetryable)
        }
        let lost = WUSTOperation.showerPayment.failure(for: ShowerPaymentError.invalidCashierParameters)
        #expect(lost.submissionOutcome == .unknown)
        let read = WUSTOperation.deviceRead.failure(for: URLError(.timedOut))
        #expect(read.submissionOutcome == nil && read.isRetryable)
    }

    @Test func networkPlanAvailability() throws {
        let rows: [(String, WUSTDeviceAvailability)] = [
            ("设备离线", .offline), ("设备故障", .faulty), ("使用中", .occupied),
            ("已排除故障", .unknown), ("不可识别", .unknown)
        ]
        for (reason, expected) in rows {
            #expect(WUSTDeviceAvailability.washer(reason: reason, hasOrder: false, enabled: false) == expected)
        }
        #expect(WUSTDeviceAvailability.washer(reason: "设备离线", hasOrder: false, enabled: true) == .offline)
        #expect(WUSTDeviceAvailability.washer(reason: nil, hasOrder: true, enabled: true) == .occupied)
        let device = try JSONDecoder().decode(UtilityClient.Device.self, from: Data(#"{"gene":{"status":"77"}}"#.utf8))
        #expect(device.availability == .unknown && device.statusCode == 77)
        let washer = try JSONDecoder().decode(LaundryWasher.self, from: Data(#"{"id":"1","name":"fixture","workStatus":40}"#.utf8))
        #expect(washer.availability == .stopped)
    }

    @Test func networkPlanDiagnosticKeysMaskDynamicIdentifiers() throws {
        struct Content: Decodable { let submitDeadline: Int }
        struct Root: Decodable { let homeworkByProblemSetId: [String: Content] }
        let data = Data(#"{"homeworkByProblemSetId":{"status":{"submitDeadline":"bad"}}}"#.utf8)
        do {
            _ = try JSONDecoder().decode(Root.self, from: data)
            Issue.record("Invalid deadline accepted")
        } catch {
            let failure = WUSTOperation.ptaTasks.failure(for: error)
            #expect(failure.fieldPath == ["homeworkByProblemSetId", "?", "submitDeadline"])
        }
    }
}

extension NetworkPlanTests {
    @Test func devicePreflightNeverMasksUnconfirmedWrite() {
        let operation = WUSTOperation.laundryChange
        for error in [SmartLaundryBluetoothError.notReady, .ambiguous] {
            let failed = operation.failure(for: error)
            #expect(failed.submissionOutcome == .notSubmitted)
            #expect(failed.reason == .inconsistent)
        }
        let uncertain = operation.failure(for: SmartLaundryBluetoothError.uncertain)
        #expect(uncertain.submissionOutcome == .unknown && uncertain.recovery == .checkResult)
        #expect(WUSTDeviceAvailability.washer(reason: "状态待确认", hasOrder: false, enabled: true) == .unknown)
        #expect(WUSTDeviceAvailability.washer(reason: "　", hasOrder: false, enabled: true) == .idle)
    }
}
