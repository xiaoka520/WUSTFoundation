import Foundation
import SwiftSoup

enum AuthServerReAuthPageParser {
    struct Page {
        var service: String?
        var isMultifactor: Bool?
        var isSleepAccount: Bool?
        var ipAnomaly: Int?
        var reAuthType: String?
        var userID: String?
        var types: [String] = []
        var accountHint: String?
    }

    static func parse(html: String) throws -> Page {
        let document = try SwiftSoup.parse(html)
        var page = Page()
        for script in try document.select("script") {
            let source = script.data()
            guard source.contains("reAuthParams") else { continue }
            page.service = javaScriptString(in: source, key: "service")
            page.isMultifactor = javaScriptString(in: source, key: "isMultifactor").map { $0 == "true" }
            page.isSleepAccount = javaScriptString(in: source, key: "isSleepAccount").map { $0 == "1" }
            page.ipAnomaly = javaScriptString(in: source, key: "ipAnomaly").flatMap { Int($0) }
                ?? javaScriptLiteral(in: source, key: "ipAnomaly").flatMap { Int($0) }
            page.reAuthType = javaScriptString(in: source, key: "reAuthType")
                ?? javaScriptLiteral(in: source, key: "reAuthType").flatMap { Int($0).map(\.description) }
            page.userID = javaScriptString(in: source, key: "reAuthUserId")
                ?? javaScriptLiteral(in: source, key: "reAuthUserId").flatMap { Int($0).map(\.description) }
            break
        }
        // Method tabs: `<div class="reauth-tab-item" data-type="3" data-name="短信验证码">`
        // and "more" items `<a class="reauth-tab-more-item" id="3" data-name="短信验证码">`.
        var types: [String] = []
        for element in try document.select("[data-type], .reauth-tab-more-item[id]") {
            let raw = element.hasAttr("data-type") ? try element.attr("data-type") : element.id()
            guard (1...3).contains(raw.count), raw.allSatisfy(\.isNumber), !types.contains(raw) else { continue }
            types.append(raw)
        }
        page.types = types
        // Read-only account display next to the username input, e.g. "张三 138****0000".
        if let input = try document.getElementById("username"), try input.hasAttr("disabled") {
            let value = try input.attr("value").trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { page.accountHint = String(value.prefix(64)) }
        }
        return page
    }

    /// `"key":"value"` for string-valued keys inside the reAuthParams object.
    private static func javaScriptString(in source: String, key: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #""\#(key)"\s*:\s*"((?:\\.|[^"\\])*)""#) else { return nil }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        guard let match = regex.firstMatch(in: source, range: range), match.numberOfRanges > 1,
              let raw = Range(match.range(at: 1), in: source) else { return nil }
        return javaScriptUnescape(String(source[raw]))
    }

    /// Unquoted literal such as `"ipAnomaly":0` or `"reAuthType":4`.
    private static func javaScriptLiteral(in source: String, key: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #""\#(key)"\s*:\s*([^,}\r\n]+)"#) else { return nil }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        guard let match = regex.firstMatch(in: source, range: range), match.numberOfRanges > 1,
              let raw = Range(match.range(at: 1), in: source) else { return nil }
        return String(source[raw]).trimmingCharacters(in: .whitespaces)
    }

    private static func javaScriptUnescape(_ value: String) -> String {
        guard value.contains("\\") else { return value }
        var result: [UInt16] = []
        var iterator = value.utf16.makeIterator()
        while let unit = iterator.next() {
            guard unit == 0x5C else {
                result.append(unit)
                continue
            }
            switch iterator.next() {
            case 0x6E: result.append(0x0A) // n
            case 0x72: result.append(0x0D) // r
            case 0x74: result.append(0x09) // t
            case 0x75: // u
                var hex: [UInt16] = []
                for _ in 0..<4 {
                    if let digit = iterator.next() { hex.append(digit) }
                }
                if let codeUnit = UInt16(String(decoding: hex, as: UTF16.self), radix: 16) {
                    result.append(codeUnit)
                }
            case .some(let literal): result.append(literal)
            case nil: break
            }
        }
        // JavaScript Unicode escapes encode UTF-16 code units, including surrogate pairs.
        return String(decoding: result, as: UTF16.self)
    }
}
