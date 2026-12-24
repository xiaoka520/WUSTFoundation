import OSLog

/// Only pass schema constants and structural counts. Never log response text or request values.
enum ParsingDiagnostics {
    private static let logger = Logger(subsystem: "WUSTFoundation", category: "Parsing")

    static func failure<E: Error>(_ error: E, _ reason: String, file: String = #fileID, line: Int = #line) -> E {
        logger.error("\(file, privacy: .public):\(line) \(String(describing: E.self), privacy: .public) \(reason, privacy: .public)")
        return error
    }
}
