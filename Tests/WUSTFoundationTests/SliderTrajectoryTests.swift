import Foundation
import Testing
@testable import WUSTFoundation

struct SliderTrajectoryTests {
    @Test(arguments: [0.5, 46.0, 56.0, 94.0, 98.0])
    func shortMovementsTakeOnePointFourSeconds(distance: Double) throws {
        let solution = SliderCaptchaSolution(pixelOffset: 90, confidence: 0.9,
                                             canvasLength: 280, moveLength: distance)
        let payload = SliderVerificationPayload(solution: solution)
        #expect((67...152).contains(payload.tracks.count))
        #expect(payload.durationMilliseconds == 1_400)
        let first = try #require(payload.tracks.first)
        let last = try #require(payload.tracks.last)
        #expect(first.a == 0 && first.b == 0 && first.c == 0)
        #expect(last.a == distance)
        #expect(payload.tracks.dropFirst().allSatisfy { $0.c > 0 })
        #expect(zip(payload.tracks, payload.tracks.dropFirst()).allSatisfy { $0.a <= $1.a })
        #expect(payload.tracks.allSatisfy { (0...distance).contains($0.a) && abs($0.b) <= 41.155 })
    }

    @Test func longMovementAlsoTakesOnePointFourSecondsWithDenserPoints() {
        let solution = SliderCaptchaSolution(pixelOffset: 380, confidence: 0.9,
                                             canvasLength: 280, moveLength: 183)
        let payload = SliderVerificationPayload(solution: solution)
        #expect((67...152).contains(payload.tracks.count))
        #expect(payload.durationMilliseconds == 1_400)
        #expect(payload.tracks.dropFirst().allSatisfy { $0.c > 0 })
        #expect(payload.tracks.last?.a == 183)
    }

    @Test func localFluctuationsRemainBoundedWithoutCollapsingToAStraightLine() throws {
        for seed in 1...64 {
            for distance in [12.0, 167.0, 239.0] {
                var random = SeededRandom(state: UInt64(seed))
                let solution = SliderCaptchaSolution(pixelOffset: 380, confidence: 0.9,
                                                     canvasLength: 280, moveLength: distance)
                let payload = SliderVerificationPayload(solution: solution, using: &random)
                #expect((67...152).contains(payload.tracks.count))
                let end = try #require(payload.tracks.last)
                let direction = end.b > 0 ? 1.0 : -1.0
                let pairs = zip(payload.tracks, payload.tracks.dropFirst())
                #expect(pairs.allSatisfy { abs($1.b - $0.b) * 1_000 / Double($1.c) <= 80 + abs(end.b) * 5 })
                #expect(payload.tracks.allSatisfy { $0.b * direction >= -1.155 && abs($0.b) <= 41.155 })
                let scale = min(1, distance / 160)
                #expect((20 * scale...40 * scale).contains(abs(end.b)))
                let deviations = payload.tracks.map { point in
                    let p = point.a / distance
                    return point.b - end.b * p
                }
                let maximumDeviation = try #require(deviations.map(abs).max())
                // A near-straight global Bezier curve would fail this spatial regression.
                #expect(maximumDeviation > 0.1 * min(1, distance / 40))
                #expect(maximumDeviation <= 1.155)
                #expect(end.a == distance)
                #expect(payload.durationMilliseconds == 1_400)
            }
        }
    }

    @Test func verticalOffsetsStaySmallAndEndpointAndTimingRemainExact() throws {
        for distance in [0.5, 47.933, 167.0, 239.0] {
            var random = SeededRandom(state: 42)
            let solution = SliderCaptchaSolution(pixelOffset: 0, confidence: 0.9,
                                                 canvasLength: 280, moveLength: distance)
            let payload = SliderVerificationPayload(solution: solution, using: &random)
            #expect((67...152).contains(payload.tracks.count))
            #expect(payload.tracks.first?.a == 0)
            #expect(payload.tracks.last?.a == distance)
            #expect(payload.tracks.first?.b == 0)
            let end = try #require(payload.tracks.last)
            let offsets = payload.tracks.map { point in
                let p = point.a / distance
                return point.b - end.b * p
            }
            #expect(offsets.allSatisfy { abs($0) <= 1.155 + 1e-10 })
            #expect(offsets.dropFirst().dropLast().contains { abs($0) > 1e-6 })
            #expect(abs(end.b - end.b.rounded()) > 1e-6)
            #expect(zip(payload.tracks, payload.tracks.dropFirst()).allSatisfy { $0.a < $1.a })
            #expect(payload.tracks.allSatisfy { (0...distance).contains($0.a) })
            #expect(payload.durationMilliseconds == 1_400)
        }
    }

    @Test func linearVerticalDriftKeepsTensOfComponentPixelsOfOffset() throws {
        for seed in 1...32 {
            var random = SeededRandom(state: UInt64(seed))
            let solution = SliderCaptchaSolution(pixelOffset: 0, confidence: 0.9,
                                                 canvasLength: 280, moveLength: 174.644)
            let payload = SliderVerificationPayload(solution: solution, using: &random)
            let end = try #require(payload.tracks.last)
            let direction = end.b > 0 ? 1.0 : -1.0
            #expect((20...40).contains(abs(end.b)))
            func y(at fraction: Double) throws -> Double {
                let target = solution.moveLength * fraction
                let pair = try #require(zip(payload.tracks, payload.tracks.dropFirst()).first { $0.a <= target && target <= $1.a })
                let progress = (target - pair.0.a) / (pair.1.a - pair.0.a)
                return (pair.0.b + (pair.1.b - pair.0.b) * progress) * direction
            }
            let early = try y(at: 0.25)
            let middle = try y(at: 0.5)
            let late = try y(at: 0.75)
            #expect(abs(early - abs(end.b) * 0.25) <= 1.155)
            #expect(abs(middle - abs(end.b) * 0.5) <= 1.155)
            #expect(abs(late - abs(end.b) * 0.75) <= 1.155)
        }
    }

    @Test func actualSpeedsKeepABroadCentralPeakWithIrregularSampling() throws {
        for seed in 1...64 {
            for distance in [0.5, 47.933, 167.0, 239.0] {
                var random = SeededRandom(state: UInt64(seed))
                let solution = SliderCaptchaSolution(pixelOffset: 0, confidence: 0.9,
                                                     canvasLength: 280, moveLength: distance)
                let payload = SliderVerificationPayload(solution: solution, using: &random)
                let pairs = zip(payload.tracks, payload.tracks.dropFirst())
                let speeds = pairs.map { hypot($1.a - $0.a, $1.b - $0.b) * 1_000 / Double($1.c) }
                let maximum = try #require(speeds.max())
                let peak = try #require(speeds.firstIndex(of: maximum))
                let peakTime = (Double(payload.tracks.prefix(peak + 1).reduce(0) { $0 + $1.c })
                    + Double(payload.tracks[peak + 1].c) / 2) / 1_400
                #expect((0.25...0.75).contains(peakTime))
                #expect(speeds[0] < maximum * 0.01 && speeds[speeds.count - 1] < maximum * 0.01)
                var elapsed = 0
                var earlyDistance = 0.0
                var lateDistance = 0.0
                for (first, point) in pairs {
                    let time = (Double(elapsed) + Double(point.c) / 2) / 1_400
                    if time < 0.2 { earlyDistance += point.a - first.a }
                    if time > 0.8 { lateDistance += point.a - first.a }
                    elapsed += point.c
                }
                #expect(earlyDistance < distance * 0.15 && lateDistance < distance * 0.15)
                #expect(Set(payload.tracks.dropFirst().map(\.c)).count > 1)
            }
        }
    }

    @Test func fineVerticalJitterIncludesSmallReversalsInSubmittedPoints() throws {
        var trajectoriesWithReversals = 0
        var total = 0
        for seed in 1...64 {
            for distance in [47.933, 167.0, 239.0] {
                var random = SeededRandom(state: UInt64(seed))
                let solution = SliderCaptchaSolution(pixelOffset: 0, confidence: 0.9,
                                                     canvasLength: 280, moveLength: distance)
                let payload = SliderVerificationPayload(solution: solution, using: &random)
                let end = try #require(payload.tracks.last)
                let direction = end.b > 0 ? 1.0 : -1.0
                let deltas = zip(payload.tracks, payload.tracks.dropFirst()).map { ($1.b - $0.b) * direction }
                total += 1
                if deltas.contains(where: { $0 < -0.001 }) { trajectoriesWithReversals += 1 }
                #expect(deltas.filter { $0 < 0 }.allSatisfy { $0 >= -0.25 })
                let changes = zip(deltas, deltas.dropFirst()).map { $1 - $0 }
                let turns = zip(changes, changes.dropFirst()).filter { $0 * $1 < 0 }.count
                #expect(turns >= 15)
            }
        }
        // The larger linear drift can outweigh fine oscillations; retain frequent
        // actual reversals without silently increasing the unchanged jitter amplitude.
        #expect(trajectoriesWithReversals > total / 2)
    }
}

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
