import Foundation

/// Business semantics, independent of the HTTP verb. Mutation is the safe default.
enum RequestReplayPolicy: Sendable {
    case never
    case readOnly
}

extension RequestReplayPolicy {
    /// A long server cooldown must never be shortened to fit an interactive request.
    func retryDelay(for response: HTTPURLResponse, now: Date = Date()) -> TimeInterval? {
        guard self == .readOnly, [429, 503].contains(response.statusCode),
              let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
              !value.isEmpty, value.utf8.count <= 64 else { return nil }
        let delay: TimeInterval
        if value.utf8.allSatisfy({ (48...57).contains($0) }), let seconds = UInt(value) {
            delay = TimeInterval(seconds)
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            guard let date = formatter.date(from: value), formatter.string(from: date) == value else { return nil }
            delay = date.timeIntervalSince(now)
        }
        guard delay <= 5 else { return nil }
        return max(0.15, delay)
    }
}
