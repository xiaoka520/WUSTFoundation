import Foundation
import CoreFoundation

/// Safe to display in diagnostics. Never retains response text, keys, IDs or cursor values.
public struct ChaoxingInboxResponseIssue: Equatable, Sendable {
    public enum Reason: String, Sendable {
        case html, invalidJSON, invalidRoot, missingStatus, invalidStatus
        case invalidNotices, invalidList, invalidRow
        case missingCursor, invalidCursor, repeatedCursor
    }

    public let page: Int
    public let httpStatus: Int
    public let reason: Reason
    public let valueType: String
}

struct ChaoxingInboxPage {
    let rows: [[String: Any]]
    let next: String?
    let incompleteReason: ChaoxingInboxResponseIssue?

    private static func typeLabel(_ value: Any?) -> String {
        switch value {
        case nil: "missing"
        case is NSNull: "null"
        case is String: "string"
        case let number as NSNumber: CFGetTypeID(number) == CFBooleanGetTypeID() ? "boolean" : "number"
        case is [Any]: "array"
        case is [String: Any]: "object"
        default: "unknown"
        }
    }

    // Some serializers quote an entire JSON container. Only unwrap the expected
    // envelope fields, never inspect arbitrary nested objects or notice content.
    private static func container(_ value: Any?) -> Any? {
        guard let text = value as? String else { return value }
        return try? JSONSerialization.jsonObject(with: Data(text.utf8))
    }

    init(data: Data, httpStatus: Int, page: Int, seen: inout Set<String>) throws {
        func failure(_ reason: ChaoxingInboxResponseIssue.Reason, _ value: Any?) -> ChaoxingInboxError {
            .response(.init(page: page, httpStatus: httpStatus, reason: reason, valueType: Self.typeLabel(value)))
        }
        guard let raw = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else {
            let prefix = String(decoding: data.prefix(512), as: UTF8.self)
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
            throw failure(prefix.hasPrefix("<") ? .html : .invalidJSON, prefix)
        }
        guard let root = Self.container(raw) as? [String: Any] else { throw failure(.invalidRoot, raw) }
        guard let status = root["status"] else { throw failure(.missingStatus, nil) }
        switch Self.flag(status) {
        case true: break
        case false: throw ChaoxingInboxError.rejected
        case nil: throw failure(.invalidStatus, status)
        }
        // The last populated page can still advertise lastPage=0. Only after a
        // validated cursor does a bare success envelope terminate pagination.
        if page > 1, !seen.isEmpty, httpStatus == 200, root["notices"] == nil {
            rows = []
            next = nil
            incompleteReason = root.count == 1 ? nil :
                .init(page: page, httpStatus: httpStatus, reason: .invalidNotices, valueType: "missing")
            return
        }
        incompleteReason = nil
        guard let notices = Self.container(root["notices"]) as? [String: Any] else {
            throw failure(.invalidNotices, root["notices"])
        }
        guard let list = Self.container(notices["list"]) as? [Any] else {
            throw failure(.invalidList, notices["list"])
        }
        rows = try list.map { item in
            guard let row = item as? [String: Any] else { throw failure(.invalidRow, item) }
            return row
        }
        if rows.isEmpty || Self.flag(notices["lastPage"]) == true {
            next = nil
            return
        }
        let cursor = notices["lastGetId"]
        guard let cursor, !(cursor is NSNull) else { throw failure(.missingCursor, cursor) }
        guard Self.typeLabel(cursor) != "boolean", let value = ChaoxingInbox.string(cursor),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw failure(.invalidCursor, cursor)
        }
        guard seen.insert(value).inserted else { throw failure(.repeatedCursor, cursor) }
        next = value
    }

    private static func flag(_ value: Any?) -> Bool? {
        switch ChaoxingInbox.string(value)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true": true
        case "0", "false": false
        default: nil
        }
    }
}
