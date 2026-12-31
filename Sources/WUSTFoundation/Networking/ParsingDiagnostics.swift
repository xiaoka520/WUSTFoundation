import OSLog
import Foundation

/// Only pass schema constants and structural counts. Never log response text or request values.
enum ParsingDiagnostics {
    private static let logger = Logger(subsystem: "WUSTFoundation", category: "Parsing")

    static func failure<E: Error>(_ error: E, _ reason: String, file: String = #fileID, line: Int = #line) -> E {
        if let trace {
            trace.report(start: DispatchTime.now().uptimeNanoseconds, failure: trace.map(error), source: "\(file):\(line)")
        }
        logger.error("\(file, privacy: .public):\(line) \(String(describing: E.self), privacy: .public) \(reason, privacy: .private)")
        return error
    }
}

public struct WUSTDiagnosticEvent: Sendable {
    public enum Shape: Sendable { case json, html, blank, other }
    public let id: UUID
    public let operation: WUSTOperation
    public let elapsedMilliseconds: Int
    public let status: Int?
    public let expected: Shape?
    public let actual: Shape?
    /// Whitelisted MIME family. Never retain raw headers or parameters.
    public let declared: Shape?
    public let retryCount: Int
    public let failure: WUSTFailure?
    /// Compile-time source location only. Never populated from response values.
    public let source: String?
}

public typealias WUSTDiagnosticHandler = @Sendable (WUSTDiagnosticEvent) -> Void

extension WUSTFailureReason: LocalizedError {
    public var errorDescription: String? { code.message }
}

extension ParsingDiagnostics {
    @TaskLocal static var trace: Trace?

    static func recordFallback(_ error: Error) {
        guard let trace else { return }
        trace.report(start: DispatchTime.now().uptimeNanoseconds, failure: trace.map(error))
    }

    struct Trace: Sendable {
        let operation: WUSTOperation
        let id: UUID
        let retry: Int
        let handler: WUSTDiagnosticHandler?

        func report(start: UInt64, status: Int? = nil, expected: WUSTDiagnosticEvent.Shape? = nil,
                    actual: WUSTDiagnosticEvent.Shape? = nil, mime: String? = nil,
                    failure: WUSTFailure? = nil, retries: Int = 0, source: String? = nil) {
            guard let handler else { return }
            let declared: WUSTDiagnosticEvent.Shape?
            switch mime?.lowercased() {
            case "application/json", "text/json": declared = .json
            case "text/html", "application/xhtml+xml": declared = .html
            case nil: declared = nil
            default: declared = .other
            }
            // Tasks started by the host callback must not inherit the current request policy.
            ParsingDiagnostics.$trace.withValue(nil) {
                handler(.init(id: id, operation: operation,
                           elapsedMilliseconds: Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000),
                           status: status, expected: expected, actual: actual, declared: declared,
                           retryCount: retry + retries, failure: failure?.diagnosticCopy, source: source))
            }
        }

        func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
            let start = DispatchTime.now().uptimeNanoseconds
            do {
                try Task.checkCancellation()
                return try await ParsingDiagnostics.$trace.withValue(self, operation: work)
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                let failure = map(error)
                report(start: start, failure: failure)
                throw failure
            }
        }

        func map(_ error: Error) -> WUSTFailure {
            if let failure = error as? WUSTFailure { return failure }
            var keys: [any CodingKey] = []
            let reason: WUSTFailureReason
            switch error {
            case let value as WUSTFailureReason: reason = value
            case let value as WUSTNetworkError: reason = .configuration(value)
            case let value as URLError:
                reason = value.code == .httpTooManyRedirects ? .redirect : .network(value.code)
            case DecodingError.keyNotFound(let key, let context): keys = context.codingPath + [key]; reason = .missing
            case DecodingError.valueNotFound(_, let context): keys = context.codingPath; reason = .null
            case DecodingError.typeMismatch(_, let context): keys = context.codingPath; reason = .type
            case DecodingError.dataCorrupted(let context): keys = context.codingPath; reason = .format
            case HTTPError.unexpectedRedirect, AuthServerLoginError.responseFailure(.unexpectedHost): reason = .redirect
            case HTTPError.responseTooLarge, AuthServerLoginError.responseFailure(.responseTooLarge): reason = .tooLarge
            case AuthServerLoginError.unexpectedStatusCode(let status), CampusCardError.httpStatus(let status):
                reason = (300..<400).contains(status) ? .redirect : .http(status)
            case SliderCaptchaError.invalidImage, SliderCaptchaError.invalidGeometry, SliderCaptchaError.rejected:
                reason = .authentication(.sliderRejected)
            case is OTPSecretStoreError: reason = .business(.storageUnavailable)
            case AuthServerCredentialError.invalidCredentials: reason = .authentication(.credentials)
            case AuthServerCredentialError.accountFrozen: reason = .authentication(.frozen)
            case AuthServerLoginError.gatewayVerificationRequired: reason = .gateway
            case UndergraduateAuthServiceError.teachingCookieNotReceived, UndergraduateAuthServiceError.cookieMissing,
                 AuthServerLoginError.loginNotCompleted, AuthServerLoginError.teachingSessionNotEstablished:
                reason = .authentication(.incomplete)
            case AuthServerReAuthError.rejected(.invalidCode), AuthServerLoginError.smsCodeRejected:
                reason = .authentication(.wrongCode)
            case AuthServerReAuthError.challengeExpired, AuthServerReAuthError.rejected(.unauthorized),
                 WUSTLoginClientError.staleVerification, WUSTLoginClientError.verificationNotPending:
                reason = .authentication(.challengeExpired)
            case AuthServerReAuthError.rejected: reason = .authentication(.incomplete)
            case AuthServerReAuthError.smsNotSent: reason = .authentication(.sendFailed)
            case AuthServerReAuthError.methodUnavailable, AuthServerReAuthError.methodNotSupported,
                 AuthServerReAuthError.unexpectedMethod: reason = .authentication(.unavailableMethod)
            case CampusCardError.loginRequired:
                reason = .campusCard(operation == .refresh ? .refreshRejected : .accessExpired)
            case CampusCardError.rejected: reason = .campusCard(.rejected)
            case CampusCardError.missingBalance: reason = .campusCard(.missingBalance)
            case CampusCardError.invalidTransactionPage: reason = .business(.input)
            case AuthServerLoginError.invalidInput where operation == .submitCode: reason = .authentication(.wrongCode)
            case AuthServerLoginError.invalidInput: reason = .business(.input)
            case AuthServerLoginError.invalidForm:
                reason = .format
            default: reason = operation.serviceReason(error)
            }
            let allowed: Set<String> = ["user", "resultData", "balance", "code", "success", "data", "list",
                                        "login_status", "user_number", "clist", "count", "rt", "datas", "ret", "validTime", "idSerial", "ownerID", "totalCount", "amount", "amt", "date", "merchantName", "res",
                                        "items", "id", "orderId", "orderStatus", "orderType", "payPrice", "createTime",
                                        "price", "discountPrice", "vipDiscountPrice", "stockState", "payTypes", "total", "workStatus", "deviceWorkStatus", "goodsId", "goodsPage", "accessToken", "refreshToken"]
            let path = keys.prefix(12).map { allowed.contains($0.stringValue) ? $0.stringValue : "?" }
            if case AuthServerPasswordRecoveryError.rejected(_, _, let wait) = error {
                return WUSTFailure(operation: operation, reason: reason, diagnosticID: id, fieldPath: path,
                                   retryAfterSeconds: wait)
            }
            return WUSTFailure(operation: operation, reason: reason, diagnosticID: id, fieldPath: path)
        }
    }

    static func shape(_ data: Data) -> WUSTDiagnosticEvent.Shape {
        guard let first = data.first(where: { ![9, 10, 13, 32].contains($0) }) else { return .blank }
        switch first {
        case 60: return .html
        case 91, 123: return .json
        default: return .other
        }
    }

    /// Classify only endpoints with a known body contract. Never infer CAS expiry here.
    static func validate(_ data: Data, expecting expected: WUSTDiagnosticEvent.Shape) throws {
        let actual = shape(data)
        if actual == .blank { throw WUSTFailureReason.empty }
        if actual == .html {
            let page = String(decoding: data.prefix(8192), as: UTF8.self).lowercased()
            if page.contains("系统维护") || page.contains("维护中") || page.contains("under maintenance") ||
                page.contains("service unavailable") || page.contains("系统正在升级") {
                throw WUSTFailureReason.maintenance
            }
            if page.contains("网关验证") || page.contains("atrust verification") { throw WUSTFailureReason.gateway }
            if page.contains("internal server error") || page.contains("服务器异常") { throw WUSTFailureReason.http(500) }
            if expected == .json && (page.contains("id=\"loginform\"") || page.contains("pwdfromid") ||
                page.contains("phonefromid") || page.contains("qrloginform") ||
                page.contains("type=\"password\"") || page.contains("type='password'")) {
                throw WUSTFailureReason.loginPage
            }
        }
        if actual == .other, expected == .json { throw WUSTFailureReason.format }
        if actual != expected { throw WUSTFailureReason.unexpectedContent }
    }
}

extension ParsingDiagnostics {
    static func inspectPage(_ data: Data) throws {
        if shape(data) == .html { try validate(data, expecting: .html) }
    }
}
