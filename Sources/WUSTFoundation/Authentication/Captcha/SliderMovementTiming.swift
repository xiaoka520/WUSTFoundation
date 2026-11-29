import Foundation

/// Positive, locally variable speed with continuous jerk; integrates to exact endpoint progress.
struct SliderMovementTiming: Sendable {
    struct Slowdown: Sendable {
        let start: Double
        let end: Double
        let minimumMultiplier: Double

        func factor(at time: Double) -> Double {
            guard time > start, time < end else { return 1 }
            let phase = (time - start) / (end - start)
            let depth = SliderMotionTransition.value(min(1, min(phase, 1 - phase) / 0.4))
            return 1 - (1 - minimumMultiplier) * depth
        }
    }

    let knots: [Double]
    let slowdowns: [Slowdown]
    var continuityTimes: [Double] {
        knots + slowdowns.flatMap { window in
            [window.start, window.start + (window.end - window.start) * 0.4,
             window.start + (window.end - window.start) * 0.6, window.end]
        } + [0.08, 0.92]
    }
    private let multipliers: [Double]
    private let area: Double
    private let cumulative: [Double]

    init<R: RandomNumberGenerator>(durationMilliseconds: Int, using random: inout R) {
        let knots = [0.0] + (1..<8).map { Double($0) / 8 + Double.random(in: -0.025...0.025, using: &random) } + [1.0]
        let multipliers = (0...8).map { _ in Double.random(in: 0.72...1.28, using: &random) }
        // Local near-pauses are explicit motion phases, not skipped observations.
        let slowdownCount = Int.random(in: 1...2, using: &random)
        let slowdowns = [0.25, 0.5, 0.75].shuffled(using: &random).prefix(slowdownCount).map { center in
            let middle = center + Double.random(in: -0.035...0.035, using: &random)
            let width = Double.random(in: 0.08...0.14, using: &random)
            return Slowdown(start: middle - width / 2, end: middle + width / 2,
                            minimumMultiplier: Double.random(in: 0.06...0.18, using: &random))
        }
        self.knots = knots
        self.multipliers = multipliers
        self.slowdowns = slowdowns
        var cumulative = [0.0]
        var total = 0.0
        for millisecond in 1...durationMilliseconds {
            let start = Double(millisecond - 1) / Double(durationMilliseconds)
            let end = Double(millisecond) / Double(durationMilliseconds)
            let middle = (start + end) / 2
            // Simpson integration at millisecond resolution; no independent position jitter.
            total += (Self.weight(start, knots, multipliers, slowdowns)
                + 4 * Self.weight(middle, knots, multipliers, slowdowns)
                + Self.weight(end, knots, multipliers, slowdowns)) / (6 * Double(durationMilliseconds))
            cumulative.append(total)
        }
        self.area = total
        self.cumulative = cumulative.map { $0 / total }
    }

    func progress(at millisecond: Int) -> Double {
        if millisecond <= 0 { return 0 }
        if millisecond >= cumulative.count - 1 { return 1 }
        return cumulative[millisecond]
    }

    func normalizedSpeed(at time: Double) -> Double {
        Self.weight(time, knots, multipliers, slowdowns) / area
    }

    private static func weight(_ time: Double, _ knots: [Double], _ multipliers: [Double], _ slowdowns: [Slowdown]) -> Double {
        guard time > 0, time < 1 else { return 0 }
        let segment = (0..<knots.count - 1).first { time <= knots[$0 + 1] } ?? knots.count - 2
        let local = (time - knots[segment]) / (knots[segment + 1] - knots[segment])
        let multiplier = multipliers[segment]
            + (multipliers[segment + 1] - multipliers[segment]) * SliderMotionTransition.value(local)
        // A short endpoint taper also brings jerk to zero at rest.
        let taper = SliderMotionTransition.value(min(1, min(time, 1 - time) / 0.08))
        let localSlowdown = slowdowns.reduce(1.0) { $0 * $1.factor(at: time) }
        return time * time * (1 - time) * (1 - time) * multiplier * taper * localSlowdown
    }

}
