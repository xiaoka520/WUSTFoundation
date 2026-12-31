import Foundation

enum JSONScalar {
    /// Do not let NSNumber bridge booleans, truncate fractions or round large identifiers.
    static func integer(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text) }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        if number is NSDecimalNumber { return Int(number.stringValue) }
        if ["d", "f"].contains(String(cString: number.objCType)) {
            guard abs(number.doubleValue) < 9_007_199_254_740_992 else { return nil }
            return Int(exactly: number.doubleValue)
        }
        return Int(number.stringValue)
    }

    /// Reject partial parses and inputs beyond Decimal precision.
    static func decimal(_ text: String) -> Decimal? {
        guard text.utf8.count <= 40, text.utf8.filter({ (48...57).contains($0) }).count <= 38,
              text.range(of: #"\A-?[0-9]+(?:\.[0-9]+)?\z"#, options: .regularExpression) != nil,
              let number = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
              number.isFinite else { return nil }
        return number
    }

    static func timestamp(_ text: String) -> Date? {
        if [10, 13].contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
           let epoch = Int64(text) {
            return Date(timeIntervalSince1970: Double(epoch) / (text.utf8.count == 13 ? 1000 : 1))
        }
        guard text.contains("T") else { return nil }
        return (try? Date(text, strategy: .iso8601))
            ?? (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true)))
    }
}

struct FlexibleInteger: Decodable {
    let value: Int
    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        if let text = try? field.decode(String.self) {
            guard let number = Int(text) else {
                throw DecodingError.dataCorruptedError(in: field, debugDescription: "Invalid integer")
            }
            value = number
        } else { value = try field.decode(Int.self) }
    }
}

extension KeyedDecodingContainer {
    func optionalInteger(forKey key: Key) throws -> Int? {
        try decodeIfPresent(FlexibleInteger.self, forKey: key)?.value
    }

    func optionalFlag(forKey key: Key) throws -> Bool? {
        try decodeIfPresent(FlexibleFlag.self, forKey: key)?.value
    }

    func flag(forKey key: Key) throws -> Bool {
        try decode(FlexibleFlag.self, forKey: key).value
    }
}

/// Accept exactly the same boolean wire forms in manually parsed objects and Codable fields.
struct FlexibleFlag: Decodable {
    let value: Bool

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        if let boolean = try? field.decode(Bool.self) {
            value = boolean
            return
        }
        let flag: Bool?
        if let text = try? field.decode(String.self) {
            flag = JSONScalar.flag(text)
        } else {
            flag = JSONScalar.flag(try field.decode(Int.self))
        }
        guard let flag else {
            throw DecodingError.dataCorruptedError(in: field, debugDescription: "Invalid boolean")
        }
        value = flag
    }
}

/// An integral wire value or string. Preserve text such as identifiers with leading zeros.
struct WireText: Decodable {
    let value: String
    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        if let string = try? field.decode(String.self) { value = string }
        else { value = try String(field.decode(UInt64.self)) }
    }
}

extension KeyedDecodingContainer {
    func optionalWireText(forKey key: Key) throws -> String? {
        try decodeIfPresent(WireText.self, forKey: key)?.value
    }
}

extension JSONScalar {
    static func flag(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
        if let text = value as? String {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        }
        switch integer(value) {
        case 1: return true
        case 0: return false
        default: return nil
        }
    }

    /// Local times have no zone in the response. Never use the caller's current calendar or time zone.
    static func campusDate(_ text: String) -> Date? {
        if let date = timestamp(text) { return date }
        guard text.utf8.count == 19 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.isLenient = false
        guard let date = formatter.date(from: text), formatter.string(from: date) == text else { return nil }
        return date
    }

    /// Older task lists can include historical Unix milliseconds with fewer than ten digits.
    static func taskDate(_ text: String) -> Date? {
        if let date = campusDate(text) { return date }
        guard text.utf8.count < 13, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let milliseconds = Int64(text), milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
}
