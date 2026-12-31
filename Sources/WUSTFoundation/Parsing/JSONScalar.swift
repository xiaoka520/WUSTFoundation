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
