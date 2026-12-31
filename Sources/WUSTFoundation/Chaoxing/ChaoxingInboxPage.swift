import Foundation
import CoreFoundation
/// 发生响应异常的消息页及失败原因。
public struct ChaoxingInboxResponseIssue: Equatable, Sendable {
    /// 消息页无法继续解析或翻页的原因。
    public enum Reason: String, Sendable {
        /// 以标签开头的页面内容。
        case html
        /// 响应无法解析为约定的 JSON。
        case invalidJSON
        /// 根节点结构无效。
        case invalidRoot
        /// 响应缺少状态字段。
        case missingStatus
        /// 服务状态字段无效。
        case invalidStatus
        /// 通知列表格式不符合预期。
        case invalidNotices
        /// 列表缺失或结构不符合预期。
        case invalidList
        /// 记录行不符合表头结构。
        case invalidRow
        /// 仍有后续数据但缺少翻页游标。
        case missingCursor
        /// 服务返回的分页游标无效。
        case invalidCursor
        /// 翻页时重复收到同一游标。
        case repeatedCursor
    }
    /// 当前查询的页码，首页为 1。
    public let page: Int
    /// 响应的 HTTP 状态码。
    public let httpStatus: Int
    /// 导致当前结果的具体原因。
    public let reason: Reason
    /// 源数据中的值类型。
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
        switch JSONScalar.flag(status) {
        case true: break
        case false: throw ChaoxingInboxError.rejected
        case nil: throw failure(.invalidStatus, status)
        }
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
        if rows.isEmpty || JSONScalar.flag(notices["lastPage"]) == true {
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
}
