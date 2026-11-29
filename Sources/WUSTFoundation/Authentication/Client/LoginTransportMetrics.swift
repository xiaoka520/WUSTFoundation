import Foundation
import Darwin

public struct LoginTransportMetrics: Sendable {
    public enum RequestKind: String, Sendable {
        case authentication
        case sessionValidation
        case studentInfo
    }

    public enum AddressFamily: String, Sendable {
        case ipv4
        case ipv6
        case unknown
    }

    public let requestID: String
    public let requestKind: RequestKind
    public let transactionIndex: Int
    public let addressFamily: AddressFamily
    public let isProxyConnection: Bool
    public let isReusedConnection: Bool
    public let networkProtocol: String?
    public let dnsMilliseconds: Double?
    public let connectMilliseconds: Double?
    public let tlsMilliseconds: Double?
    public let requestMilliseconds: Double?
    public let responseMilliseconds: Double?
    public let totalMilliseconds: Double?

    init(_ transaction: URLSessionTaskTransactionMetrics, requestID: String,
         requestKind: RequestKind, transactionIndex: Int) {
        self.requestID = requestID
        self.requestKind = requestKind
        self.transactionIndex = transactionIndex
        addressFamily = Self.addressFamily(transaction.remoteAddress)
        isProxyConnection = transaction.isProxyConnection
        isReusedConnection = transaction.isReusedConnection
        networkProtocol = Self.protocolName(transaction.networkProtocolName)
        dnsMilliseconds = Self.duration(transaction.domainLookupStartDate, transaction.domainLookupEndDate)
        connectMilliseconds = Self.duration(transaction.connectStartDate, transaction.connectEndDate)
        tlsMilliseconds = Self.duration(transaction.secureConnectionStartDate, transaction.secureConnectionEndDate)
        requestMilliseconds = Self.duration(transaction.requestStartDate, transaction.requestEndDate)
        responseMilliseconds = Self.duration(transaction.responseStartDate, transaction.responseEndDate)
        totalMilliseconds = Self.duration(transaction.fetchStartDate, transaction.responseEndDate)
    }

    static func addressFamily(_ address: String?) -> AddressFamily {
        guard let address else { return .unknown }
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        if address.withCString({ inet_pton(AF_INET, $0, &ipv4) }) == 1 { return .ipv4 }
        if address.withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 { return .ipv6 }
        return .unknown
    }

    static func protocolName(_ name: String?) -> String? {
        guard let name else { return nil }
        return ["http/1.0", "http/1.1", "h2", "h3"].contains(name) ? name : "unknown"
    }

    static func duration(_ start: Date?, _ end: Date?) -> Double? {
        guard let start, let end else { return nil }
        let milliseconds = end.timeIntervalSince(start) * 1_000
        return milliseconds.isFinite && milliseconds >= 0 ? milliseconds : nil
    }
}

final class LoginTransportMetricsDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let requestID = UUID().uuidString
    private let kind: LoginTransportMetrics.RequestKind
    private let diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?

    init(kind: LoginTransportMetrics.RequestKind, diagnostics: (@Sendable (LoginSessionDiagnostic) -> Void)?) {
        self.kind = kind
        self.diagnostics = diagnostics
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        LoginSessionDiagnostic.record(metrics, requestID: requestID, kind: kind, using: session, diagnostics: diagnostics)
    }
}
