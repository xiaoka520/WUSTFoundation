import OSLog
import Foundation
import SwiftSoup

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

/// 单次请求或解析产生的诊断信息，使用关联标识串联同一次调用。
public struct WUSTDiagnosticEvent: Sendable {
    /// 预期或实际响应的内容类型。
    public enum Shape: Sendable {
        /// 以对象或数组开头的 JSON 内容。
        case json
        /// 以标签开头的页面内容。
        case html
        /// 正文为空或仅含空白字符。
        case blank
        /// 其他未归入已知类别的内容。
        case other
    }
    /// 只描述 JSON 字段的结构，不记录任何值或运行时类名。
    public enum FieldKind: Sendable, Equatable {
        /// 字段未返回。
        case missing
        /// 显式空值。
        case null
        /// 文本，包括空字符串。
        case string
        /// 整数或小数。
        case number
        /// 布尔标记。
        case boolean
        /// 键值对象。
        case object
        /// 有序列表。
        case array
        /// 未识别的结构。
        case other
    }
    /// 解析器要求的字段类型。未指定类型时为空。
    public let expectedField: FieldKind?
    /// 服务实际返回的字段类型。无法安全确定时为空。
    public let actualField: FieldKind?
    /// 同一操作的诊断关联标识。
    public let id: UUID
    /// 触发本条记录的业务操作。
    public let operation: WUSTOperation
    /// 本次操作耗时，单位为毫秒。
    public let elapsedMilliseconds: Int
    /// 本次收到的真实 HTTP 状态码，没有响应时为空。
    public let status: Int?
    /// 接口约定的响应结构。
    public let expected: Shape?
    /// 实际识别的响应正文类型。
    public let actual: Shape?
    /// Whitelisted MIME family. Never retain raw headers or parameters.
    public let declared: Shape?
    /// 本次操作已执行的重试次数，不含首次请求。
    public let retryCount: Int
    /// 本次操作的失败原因，成功时为空。
    public let failure: WUSTFailure?
    /// Compile-time source location only. Never populated from response values.
    public let source: String?
}

/// 接收脱敏诊断事件的回调，可能由并发请求触发。
public typealias WUSTDiagnosticHandler = @Sendable (WUSTDiagnosticEvent) -> Void

extension WUSTFailureReason: LocalizedError {
    /// 供调用方展示的本地化错误说明。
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
                    failure: WUSTFailure? = nil, retries: Int = 0, source: String? = nil,
                    expectedField: WUSTDiagnosticEvent.FieldKind? = nil,
                    actualField: WUSTDiagnosticEvent.FieldKind? = nil) {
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
                handler(.init(expectedField: expectedField ?? failure?.expectedField,
                           actualField: actualField ?? failure?.actualField, id: id, operation: operation,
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

        private static func networkReason(_ code: URLError.Code) -> WUSTFailureReason {
            switch code {
            case .httpTooManyRedirects, .redirectToNonExistentLocation: .redirect
            case .dataLengthExceedsMaximum: .tooLarge
            default: .network(code)
            }
        }

        func map(_ error: Error, json: Data? = nil) -> WUSTFailure {
            if let failure = error as? WUSTFailure { return failure }
            if let detail = operation.responseDetail(error, id: id) { return detail }
            var keys: [any CodingKey] = []
            var expected: WUSTDiagnosticEvent.FieldKind?
            var actual: WUSTDiagnosticEvent.FieldKind?
            let reason: WUSTFailureReason
            switch error {
            case let value as WUSTFailureReason: reason = value
            case let value as WUSTNetworkError: reason = .configuration(value)
            case let value as URLError:
                reason = Self.networkReason(value.code)
            case let value as NSError where value.domain == NSURLErrorDomain:
                reason = Self.networkReason(URLError.Code(rawValue: value.code))
            case DecodingError.keyNotFound(let key, let context):
                keys = context.codingPath + [key]; reason = .missing; actual = .missing
            case DecodingError.valueNotFound(let type, let context):
                keys = context.codingPath; reason = .null; expected = .schema(type); actual = .null
            case DecodingError.typeMismatch(let type, let context):
                keys = context.codingPath; reason = .type; expected = .schema(type)
                actual = .observed(in: json, path: keys)
            case DecodingError.dataCorrupted(let context):
                keys = context.codingPath; reason = .format
                actual = .observed(in: json, path: keys)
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
                                        "login_status", "user_number", "clist", "count", "rt", "datas", "ret", "validTime", "idSerial", "ownerID", "intervalTime", "error", "totalCount", "amount", "amt", "date", "merchantName", "res",
                                        "items", "id", "orderId", "orderStatus", "orderType", "payPrice", "createTime",
                                        "price", "discountPrice", "vipDiscountPrice", "stockState", "payTypes", "total", "workStatus", "deviceWorkStatus", "goodsId", "goodsPage", "accessToken", "refreshToken",
                                        "problemSets", "startAt", "endAt", "submitDeadline", "reviewDeadline",
                                        "homeworkByProblemSetId", "examIdByProblemSetId", "userGroupsByProblemSetId",
                                        "peerReviewConfig", "status", "endTime", "taskStatus", "stuStatus",
                                        "aiEvaluateAnswerStatus", "evaluation", "fineSum", "gene", "device", "ep", "paymentCodes"]
            let dynamicParents: Set<String> = ["homeworkByProblemSetId", "examIdByProblemSetId", "userGroupsByProblemSetId"]
            let path = keys.prefix(12).enumerated().map { index, key in
                if index > 0 && dynamicParents.contains(keys[index - 1].stringValue) { return "?" }
                return allowed.contains(key.stringValue) ? key.stringValue : "?"
            }
            if case AuthServerPasswordRecoveryError.rejected(_, _, let wait) = error {
                return WUSTFailure(operation: operation, reason: reason, diagnosticID: id, fieldPath: path,
                                   retryAfterSeconds: wait)
            }
            // These checks precede transmission of the start command. A failed
            // acknowledgement after that point is reported separately as uncertain.
            if operation == .laundryChange, let bluetooth = error as? SmartLaundryBluetoothError,
               bluetooth == .notReady || bluetooth == .ambiguous {
                return WUSTFailure(operation: operation, reason: reason, diagnosticID: id, fieldPath: path,
                                   submissionEvidence: .notSubmitted)
            }
            return WUSTFailure(operation: operation, reason: reason, diagnosticID: id, fieldPath: path,
                               expectedField: expected, actualField: actual)
        }
    }

    // The CAS login document can start with two consecutive UTF-8 byte order marks.
    // Strip only the observed leading sequence, never arbitrary text or interior bytes.
    static func withoutByteOrderMarks(_ data: Data) -> Data.SubSequence {
        var payload = data[...]
        for _ in 0..<2 {
            guard payload.starts(with: [0xef, 0xbb, 0xbf]) else { break }
            payload = payload.dropFirst(3)
        }
        return payload
    }

    static func shape(_ data: Data) -> WUSTDiagnosticEvent.Shape {
        let payload = withoutByteOrderMarks(data)
        guard let first = payload.first(where: { ![9, 10, 13, 32].contains($0) }) else { return .blank }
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
            // Only classify the error document here. This fallback must not make an
            // incorrectly encoded success payload acceptable to the business decoder.
            let payload = withoutByteOrderMarks(data)
            if let html = String(data: payload, encoding: .utf8) ?? String(data: payload, encoding: HTTPResponse.legacyChinese) {
                try checkPage(html, rejectLogin: expected == .json)
            }
        }
        if actual == .other, expected == .json { throw WUSTFailureReason.format }
        if actual != expected { throw WUSTFailureReason.unexpectedContent }
    }
}

extension ParsingDiagnostics {
    /// Authentication endpoints can legitimately serve a sign-in form. Data reads cannot.
    static func checkPage(_ html: String, rejectLogin: Bool) throws {
        // Responses are size-limited by the transport. Scan past inline styles and scripts,
        // but avoid constructing a second DOM for ordinary business pages.
        let lower = html.lowercased()
        let markers = ["维护", "升级", "maintenance", "unavailable", "网关验证", "atrust", "服务器异常", "server error"]
        let checkStatus = markers.contains(where: lower.contains)
        let checkLogin = rejectLogin && lower.contains("<form")
        guard checkStatus || checkLogin else { return }
        let page = try SwiftSoup.parse(html)
        if checkStatus {
            // A notice, a JS literal or a table cell mentioning maintenance is not an outage.
            // Prefer a status heading. Fall back to short stand-alone messages.
            var messages = [try page.title()]
            if let heading = try page.select("h1, h2, [role=alert]").first() {
                messages.append(try heading.text())
            }
            if try page.select("article, table, nav").isEmpty(), let body = page.body() {
                messages.append(try body.text())
            }
            for message in messages where message.utf8.count <= 512 {
                let text = message.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                func startsWithStatus(_ pattern: String) -> Bool {
                    text.range(of: "^(?:" + pattern + #")(?:$|[\s，,。.!！：:…-])"#, options: .regularExpression) != nil
                }
                if startsWithStatus(#"(?:目前|当前)?(?:系统|服务|网站|平台)?(?:正在)?维护中?|系统正在升级"#) ||
                   startsWithStatus(#"(?:system (?:is )?)?(?:currently )?under maintenance|(?:(?:http )?503\s*[-:]?\s*)?service unavailable"#) {
                    throw WUSTFailureReason.maintenance
                }
                if startsWithStatus("网关验证|atrust verification") { throw WUSTFailureReason.gateway }
                if startsWithStatus(#"服务器异常|(?:(?:http )?500\s*[-:]?\s*)?internal server error"#) {
                    throw WUSTFailureReason.http(500)
                }
            }
        }
        if checkLogin {
            for form in try page.select("form") {
                let id = form.id().lowercased()
                if ["loginform", "pwdfromid", "phonefromid", "loginfromid", "qrloginform"].contains(id) {
                    throw WUSTFailureReason.loginPage
                }
                let action = try form.attr("action").lowercased()
                if URLComponents(string: action)?.path.hasSuffix("/login") == true,
                   try !form.select("input[type=password]").isEmpty() {
                    throw WUSTFailureReason.loginPage
                }
            }
        }
    }

    static func inspectPage(_ data: Data) throws {
        if shape(data) == .html { try validate(data, expecting: .html) }
    }
}
