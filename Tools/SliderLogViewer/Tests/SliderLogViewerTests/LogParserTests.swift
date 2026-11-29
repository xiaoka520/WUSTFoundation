import Testing
import Foundation
@testable import SliderLogViewer

struct LogParserTests {
    private let payload = #"{"canvasLength":280,"moveLength":99,"tracks":[{"a":0,"b":0,"c":0},{"a":101,"b":3,"c":31},{"a":99,"b":2,"c":47}]}"#

    @Test func preservesBacktrackingAndCumulativeTime() throws {
        let text = """
        WUSTDemo 滑块诊断
        ===== 第 1/3 次尝试 =====
        [滑块诊断 1/3 +0ms] trajectoryPayload=\(payload)
        [滑块诊断 1/3 +100ms] 服务器业务码=0
        ===== 第 2/3 次尝试 =====
        [滑块诊断 2/3 +0ms] 阶段=matching
        [滑块诊断 2/3 +10ms] 错误类型=noReliableMatch
        ===== 滑块三轮失败汇总 =====
        第1轮：阶段=verification，业务码=0
        """
        let document = try SliderLogParser.parse(text)
        #expect(document.attempts.count == 2)
        #expect(document.traceCount == 1)
        let first = try #require(document.attempts.first)
        #expect(first.trace?.samples.map(\.x) == [0, 101, 99])
        #expect(first.trace?.samples.map(\.y) == [0, 3, 2])
        #expect(first.trace?.samples.map(\.time) == [0, 31, 78])
        #expect(first.duration == 78)
        #expect(first.move == 99)
        #expect(first.pointCount == 3)
        #expect(first.code == 0)
        #expect(document.attempts[1].trace == nil)
        #expect(document.attempts[1].status == "定位不可靠")
    }

    @Test func legacySummariesNeverBecomeInventedPoints() throws {
        let text = """
        ===== 第 1/3 次尝试 =====
        [滑块诊断 1/3 +8ms] 定位x=334，提交位移=158.51，匹配分数=0.932
        [滑块诊断 1/3 +9ms] 轨迹点=53，运动时长=1351ms，纵向范围=-8.0...0.0
        [滑块诊断 1/3 +1500ms] 服务器业务码=0
        """
        let first = try #require(SliderLogParser.parse(text).attempts.first)
        #expect(first.trace == nil)
        #expect(first.pointCount == 53)
        #expect(first.duration == 1351)
        #expect(first.score == 0.932)
    }

    @Test func importsManualCollectionAndDiscardFlags() throws {
        let text = #"{"records":[{"payload":\#(payload),"errorCode":1,"condition":"单侧偏移","discarded":true}]}"#
        let first = try #require(SliderLogParser.parse(text).attempts.first)
        #expect(first.status == "已丢弃")
        #expect(first.code == 1)
        #expect(first.trace?.tracks.count == 3)
        #expect(first.title.contains("单侧偏移"))
    }

    @Test func importsAutomaticallySavedTrajectoriesWithoutCallingThemManual() throws {
        let text = #"{"source":"WUSTDemo","schemaVersion":1,"records":[{"payload":\#(payload),"attempt":2,"generatedAt":"2026-11-25T14:00:00Z","status":"generated"}]}"#
        let first = try #require(SliderLogParser.parse(text).attempts.first)
        #expect(first.title == "程序轨迹 #1 · 第2轮")
        #expect(first.status == "已生成 · 尚无校验结果")
        #expect(first.trace?.tracks.count == 3)
        let rejected = text.replacingOccurrences(of: #""status":"generated""#,
            with: #""status":"rejected","errorCode":0,"failure":"SliderCaptchaError.rejected(0)""#)
        #expect(try SliderLogParser.parse(rejected).attempts[0].status == "服务器拒绝 (0)")
    }

    @Test func rejectsNegativeIntervalsAndEmptyInput() {
        let broken = payload.replacingOccurrences(of: #""c":47"#, with: #""c":-1"#)
        #expect(throws: (any Error).self) {
            try SliderLogParser.parse("===== 第 1/3 次尝试 =====\n[滑块诊断 1/3 +0ms] trajectoryPayload=\(broken)")
        }
        #expect(throws: (any Error).self) { try SliderLogParser.parse("ordinary text") }
        #expect(throws: (any Error).self) { try SliderLogParser.parse(#"{"records":[]}"#) }
    }

    @Test func rejectsTruncatedPayloadInsteadOfDrawingPartialData() {
        #expect(throws: (any Error).self) {
            try SliderLogParser.parse("===== 第 1/3 次尝试 =====\n[滑块诊断 1/3 +0ms] trajectoryPayload={")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WUST_VIEWER_FIXTURES"] != nil))
    func suppliedFilesPreserveAllRecordedNumbers() throws {
        let paths = ProcessInfo.processInfo.environment["WUST_VIEWER_FIXTURES"]!.components(separatedBy: "\n")
        for path in paths {
            let url = URL(fileURLWithPath: path)
            let document = try SliderLogParser.read(url)
            if url.pathExtension == "json" {
                let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
                let records = try #require(root["records"] as? [[String: Any]])
                #expect(document.attempts.count == records.count)
                for (record, attempt) in zip(records, document.attempts) {
                    let payload = try #require(record["payload"] as? [String: Any])
                    let points = try #require(payload["tracks"] as? [[String: NSNumber]])
                    let samples = try #require(attempt.trace?.samples)
                    #expect(points.count == samples.count)
                    var time = 0
                    for (point, sample) in zip(points, samples) {
                        time += try #require(point["c"]).intValue
                        #expect(sample.x == point["a"]?.doubleValue)
                        #expect(sample.y == point["b"]?.doubleValue)
                        #expect(sample.time == time)
                    }
                }
            } else {
                #expect(document.attempts.count == 3)
                #expect(document.traceCount == 0)
            }
        }
    }
}
