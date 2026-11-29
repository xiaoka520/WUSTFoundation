import Foundation

/// A continuous-time fine signal: skipped observations do not redraw its motion.
struct SliderFineJitter: Sendable {
    let knots: [Double]
    private let values: [Double]
    private let durationMilliseconds: Int

    init<R: RandomNumberGenerator>(durationMilliseconds: Int, using random: inout R) {
        self.durationMilliseconds = durationMilliseconds
        var times = [0.0]
        var values = [Double.random(in: 0.035...0.075, using: &random)]
        var sign = Bool.random(using: &random) ? 1.0 : -1.0
        values[0] *= sign
        while times[times.count - 1] < Double(durationMilliseconds) {
            // Fine direction changes every 2–6 virtual 120 Hz frames (17–50 ms).
            let next = min(Double(durationMilliseconds), times[times.count - 1]
                + Double(Int.random(in: 2...6, using: &random)) * 1_000 / 120)
            times.append(next)
            sign = -sign
            values.append(sign * Double.random(in: 0.035...0.075, using: &random))
        }
        self.knots = times
        self.values = values
    }

    func value(at millisecond: Int) -> Double {
        guard millisecond > 0, millisecond < durationMilliseconds else { return 0 }
        let time = Double(millisecond)
        let segment = (0..<knots.count - 1).first { time <= knots[$0 + 1] } ?? knots.count - 2
        let local = (time - knots[segment]) / (knots[segment + 1] - knots[segment])
        let signal = values[segment] + (values[segment + 1] - values[segment]) * SliderMotionTransition.value(local)
        let progress = time / Double(durationMilliseconds)
        let taper = SliderMotionTransition.value(min(1, min(progress, 1 - progress) / 0.08))
        return signal * sin(.pi * progress) * taper
    }
}

enum SliderMotionTransition {
    /// First through third derivatives vanish at each join.
    static func value(_ value: Double) -> Double {
        let u = max(0, min(1, value))
        return u * u * u * u * (35 + u * (-84 + u * (70 - 20 * u)))
    }
}
