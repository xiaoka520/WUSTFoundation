import Foundation
import WUSTFoundation

enum SecondClassDemo {
    static func run(using client: WUSTLoginClient) async throws {
        log("正在读取第二课堂成绩单……")
        let transcript = try await client.fetchSecondClassTranscript()
        log("素质发展总学分 \(text(transcript.earnedCredits))，评价 \(transcript.evaluation)")
        if transcript.categories.isEmpty { log("当前没有要求学分大于 0 的项目。") }
        for category in transcript.categories {
            log("\n\(category.name)（要求 \(text(category.requiredCredits)) 学分）")
            for item in category.requirements {
                let kind = item.kind == .required ? "必修" : "选修"
                log("  \(kind)  \(text(item.earnedCredits))/\(text(item.requiredCredits)) 分，\(item.isCompleted ? "已达成" : "未完成")")
            }
        }
    }

    static func errorMessage(for error: SecondClassError) -> String {
        return error.localizedDescription
    }

    private static func text(_ value: Decimal) -> String { NSDecimalNumber(decimal: value).stringValue }
    private static func log(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }
}
