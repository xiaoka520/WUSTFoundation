import Foundation

/// Samples display-frame boundaries with missing frames; milliseconds are rounded cumulatively.
struct SliderSamplingClock: Sendable {
    let refreshRate: Int
    let frameCounts: [Int]
    let timestamps: [Int]

    init<R: RandomNumberGenerator>(durationMilliseconds: Int, using random: inout R) {
        let rate = Bool.random(using: &random) ? 60 : 120
        let totalFrames = durationMilliseconds * rate / 1_000
        let maximumFrames = rate / 20 // At most roughly 50 ms between observations.
        let dropCount = Int.random(in: Int(ceil(Double(totalFrames) * 0.10))...Int(Double(totalFrames) * 0.22), using: &random)
        var dropped = Set<Int>()
        for frame in Array(1..<totalFrames).shuffled(using: &random) {
            if dropped.count == dropCount { break }
            var consecutive = 1
            var previous = frame - 1
            while dropped.contains(previous) { consecutive += 1; previous -= 1 }
            var next = frame + 1
            while dropped.contains(next) { consecutive += 1; next += 1 }
            if consecutive < maximumFrames { dropped.insert(frame) }
        }
        var counts: [Int] = []
        var times = [0]
        var lastFrame = 0
        for frame in 1...totalFrames where !dropped.contains(frame) {
            counts.append(frame - lastFrame)
            times.append(Int((Double(frame) * 1_000 / Double(rate)).rounded()))
            lastFrame = frame
        }
        refreshRate = rate
        frameCounts = counts
        timestamps = times
    }
}
