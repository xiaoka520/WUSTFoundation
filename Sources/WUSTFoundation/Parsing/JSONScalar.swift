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
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let value = try? decode(Bool.self, forKey: key) { return value }
        if let text = try? decode(String.self, forKey: key) {
            switch text.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: break
            }
        } else {
            switch try decode(Int.self, forKey: key) {
            case 0: return false
            case 1: return true
            default: break
            }
        }
        throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Invalid boolean")
    }
}
