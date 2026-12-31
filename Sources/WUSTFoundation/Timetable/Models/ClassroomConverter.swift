import Foundation

/// 对课表中教室名称进行转换的工具。
public enum ClassroomConverter {
    /// 将支持的教室代码转换为名称。无法识别时返回 nil，展示时可保留原代码。
    public static func name(fromCode code: String) -> String? {
        guard let parts = captures(#"([1-9][0-9]?)([1-9A-Za-z])([0-9]{3})(\([^()\r\n]+\)|（[^（）\r\n]+）)?"#, in: code),
              let building = Int(parts[0]) else { return nil }
        let zone = Int(parts[1]).map(chineseNumber) ?? parts[1].uppercased()
        return "教\(chineseNumber(building))楼\(zone)区\(parts[2])\(parts[3])"
    }

    /// 从已知格式的教室名称取得代码。无法确认格式时返回 nil。
    public static func code(fromName name: String) -> String? {
        guard let parts = captures(#"教([0-9一二三四五六七八九十]+)楼([1-9一二三四五六七八九A-Za-z])区([0-9]{3})(\([^()\r\n]+\)|（[^（）\r\n]+）)?"#, in: name),
              let building = number(parts[0]), (1...99).contains(building) else { return nil }
        let zone: String
        if let value = number(parts[1]), (1...9).contains(value) { zone = String(value) }
        else if parts[1].range(of: #"\A[A-Za-z]\z"#, options: .regularExpression) != nil { zone = parts[1].uppercased() }
        else { return nil }
        return "\(building)\(zone)\(parts[2])\(parts[3])"
    }

    private static let digits = ["", "一", "二", "三", "四", "五", "六", "七", "八", "九"]

    private static func chineseNumber(_ number: Int) -> String {
        if number < 10 { return digits[number] }
        let tens = number / 10
        return (tens == 1 ? "" : digits[tens]) + "十" + digits[number % 10]
    }

    private static func number(_ text: String) -> Int? {
        if let value = Int(text) { return value }
        return (1...99).first { chineseNumber($0) == text }
    }

    private static func captures(_ pattern: String, in input: String) -> [String]? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: "\\A(?:" + pattern + ")\\z"),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
}
