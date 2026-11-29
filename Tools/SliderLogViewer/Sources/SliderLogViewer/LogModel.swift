import Foundation

struct TracePoint: Codable, Sendable {
    let a: Double
    let b: Double
    let c: Int
}
struct TracePayload: Codable, Sendable {
    let canvasLength: Int
    let moveLength: Double
    let tracks: [TracePoint]
    var samples: [Sample] {
        var time = 0
        return tracks.enumerated().map { index, point in
            time += point.c
            return Sample(id: index, x: point.a, y: point.b, delta: point.c, time: time)
        }
    }
    func validate() throws {
        guard canvasLength > 0, canvasLength <= 100_000, moveLength.isFinite,
              !tracks.isEmpty, tracks.count <= 100_000,
              tracks.allSatisfy({ $0.a.isFinite && $0.b.isFinite && abs($0.a) <= 1_000_000
                  && abs($0.b) <= 1_000_000 && (0...3_600_000).contains($0.c) }),
              tracks.reduce(Int64(0), { $0 + Int64($1.c) }) <= 86_400_000 else {
            throw LogParseError.invalidTrajectory
        }
    }
}
struct Sample: Identifiable, Sendable {
    let id: Int
    let x: Double
    let y: Double
    let delta: Int
    let time: Int
}
struct LogAttempt: Identifiable, Sendable {
    let id: Int
    var title: String
    var trace: TracePayload?
    var code: Int?
    var phase = "未知"
    var score: Double?
    var move: Double?
    var duration: Int?
    var pointCount: Int?
    var failure: String?
    var discarded = false
    var generated = false
    var raw = ""
    var status: String {
        if discarded { return "已丢弃" }
        if code == 1 { return "通过" }
        if let code { return "服务器拒绝 (\(code))" }
        if let failure { return failure.contains("noReliableMatch") ? "定位不可靠" : "流程未完成" }
        if generated { return "已生成 · 尚无校验结果" }
        return "未记录结果"
    }
}
struct LogDocument: Sendable {
    var attempts: [LogAttempt]
    let raw: String
    var traceCount: Int { attempts.filter { $0.trace != nil }.count }
}
enum LogParseError: LocalizedError {
    case empty, invalidTrajectory, tooLarge
    var errorDescription: String? {
        switch self {
        case .empty: "没有识别到滑块诊断记录或手拖轨迹。"
        case .invalidTrajectory: "轨迹包含非法数值、负时间或超过支持范围的数据。"
        case .tooLarge: "文件超过 32 MB，暂不支持打开。"
        }
    }
}

enum SliderLogParser {
    static func read(_ url: URL) throws -> LogDocument {
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 32 * 1024 * 1024 else {
            throw LogParseError.tooLarge
        }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else { throw LogParseError.empty }
        return try parse(text)
    }

    static func parse(_ text: String) throws -> LogDocument {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
            struct Record: Decodable {
                let payload: TracePayload
                let errorCode: Int?
                let discarded: Bool?
                let condition: String?
                let attempt: Int?
                let failure: String?
            }
            struct Collection: Decodable { let source: String?; let records: [Record] }
            let collection = try JSONDecoder().decode(Collection.self, from: Data(text.utf8))
            let attempts = try collection.records.enumerated().map { index, record in
                try record.payload.validate()
                let generated = collection.source == "WUSTDemo"
                let title = generated ? "程序轨迹 #\(index + 1) · 第\(record.attempt ?? 1)轮" : "手拖 #\(index + 1)"
                var attempt = LogAttempt(id: index, title: title + (record.condition.map { " · \($0)" } ?? ""))
                attempt.generated = generated
                attempt.failure = record.failure
                attempt.trace = record.payload
                attempt.code = record.errorCode
                attempt.discarded = record.discarded ?? false
                attempt.move = record.payload.moveLength
                attempt.pointCount = record.payload.tracks.count
                attempt.duration = record.payload.samples.last?.time
                return attempt
            }
            guard !attempts.isEmpty else { throw LogParseError.empty }
            return LogDocument(attempts: attempts, raw: text)
        }
        var attempts: [LogAttempt] = []
        var current: LogAttempt?
        for line in text.components(separatedBy: .newlines) {
            if let number = capture("^===== 第 ([0-9]+)/[0-9]+ 次尝试 =====", line).flatMap(Int.init) {
                if let current { attempts.append(current) }
                current = LogAttempt(id: attempts.count, title: "第 \(number) 次校验")
            }
            guard current != nil else { continue }
            current!.raw += line + "\n"
            // Ignore repeated summary rows: only diagnostics contain canonical fields.
            guard line.contains("[滑块诊断 ") else { continue }
            if let range = line.range(of: "trajectoryPayload=") {
                let payload = try JSONDecoder().decode(TracePayload.self, from: Data(line[range.upperBound...].utf8))
                try payload.validate()
                current!.trace = payload
                current!.move = payload.moveLength
                current!.pointCount = payload.tracks.count
                current!.duration = payload.samples.last?.time
            }
            if let code = capture("服务器业务码=(-?[0-9]+)", line).flatMap(Int.init) { current!.code = code }
            if let phase = capture("阶段=([a-z]+)", line) { current!.phase = phase }
            if let score = capture("匹配分数=([-0-9.]+)", line).flatMap(Double.init) { current!.score = score }
            if let move = capture("提交位移=([-0-9.]+)", line).flatMap(Double.init) { current!.move = move }
            if let duration = capture("运动时长=([0-9]+)ms", line).flatMap(Int.init) { current!.duration = duration }
            if let count = capture("轨迹点=([0-9]+)", line).flatMap(Int.init) { current!.pointCount = count }
            if let failure = capture("错误类型=(.+)$", line) { current!.failure = failure }
            if line.contains("定位停止原因=") { current!.failure = String(line.components(separatedBy: "定位停止原因=").last ?? "") }
        }
        if let current { attempts.append(current) }
        guard !attempts.isEmpty else { throw LogParseError.empty }
        return LogDocument(attempts: attempts, raw: text)
    }
    private static func capture(_ pattern: String, _ line: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line) else { return nil }
        return String(line[range])
    }
}
