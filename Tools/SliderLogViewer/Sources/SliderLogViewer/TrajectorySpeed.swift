import Foundation

struct TrajectorySpeedSegment: Identifiable {
    let id: Int
    let start: Sample
    let end: Sample
    /// Component units per second; missing/zero time is unknown rather than infinite speed.
    var speed: Double? {
        let milliseconds = end.time - start.time
        guard milliseconds > 0 else { return nil }
        return hypot(end.x - start.x, end.y - start.y) * 1000 / Double(milliseconds)
    }
}

struct TrajectorySpeedProfile {
    let segments: [TrajectorySpeedSegment]
    let minimum: Double?
    let maximum: Double?

    init(samples: [Sample]) {
        segments = zip(samples, samples.dropFirst()).enumerated().map { index, pair in
            TrajectorySpeedSegment(id: index, start: pair.0, end: pair.1)
        }
        let speeds = segments.compactMap(\.speed)
        minimum = speeds.min()
        maximum = speeds.max()
    }

    /// Each trajectory has its own linear color scale: minimum=green, maximum=red.
    func fraction(for speed: Double?) -> Double? {
        guard let speed, speed.isFinite, let minimum, let maximum else { return nil }
        guard maximum > minimum else { return 0 }
        return min(1, max(0, (speed - minimum) / (maximum - minimum)))
    }
}
