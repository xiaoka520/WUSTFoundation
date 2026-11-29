import Foundation
import Testing
@testable import WUSTFoundation

struct SliderMotionClockTests {
    @Test func samplingUsesFrameBoundariesAndDropsWithoutTimingDrift() {
        var rates = Set<Int>()
        var counts = Set<Int>()
        for seed in 1...64 {
            var random = MotionRandom(state: UInt64(seed))
            let clock = SliderSamplingClock(durationMilliseconds: 1_400, using: &random)
            rates.insert(clock.refreshRate)
            counts.insert(clock.timestamps.count)
            #expect(clock.timestamps.first == 0 && clock.timestamps.last == 1_400)
            #expect((67...152).contains(clock.timestamps.count))
            #expect(clock.frameCounts.contains(1) && clock.frameCounts.contains { $0 > 1 })
            #expect(clock.frameCounts.allSatisfy { (1...clock.refreshRate / 20).contains($0) })
            let totalFrames = clock.frameCounts.reduce(0, +)
            #expect(totalFrames * 1_000 == clock.refreshRate * 1_400)
            let dropped = totalFrames - clock.frameCounts.count
            #expect(Double(dropped) / Double(totalFrames) >= 0.10)
            #expect(Double(dropped) / Double(totalFrames) <= 0.22)
            var frames = 0
            for (index, gap) in clock.frameCounts.enumerated() {
                frames += gap
                let ideal = Double(frames) * 1_000 / Double(clock.refreshRate)
                #expect(abs(Double(clock.timestamps[index + 1]) - ideal) <= 0.5 + 1e-10)
                #expect(clock.timestamps[index + 1] > clock.timestamps[index])
            }
        }
        #expect(rates == [60, 120])
        #expect(counts.count > 10)
    }

    @Test func speedTimingVariesBySeedAndIntegratesToTheEndpoint() {
        var midpoints = Set<Int>()
        for seed in 1...64 {
            var random = MotionRandom(state: UInt64(seed))
            let timing = SliderMovementTiming(durationMilliseconds: 1_400, using: &random)
            #expect(timing.progress(at: 0) == 0 && timing.progress(at: 1_400) == 1)
            #expect(timing.normalizedSpeed(at: 0) == 0 && timing.normalizedSpeed(at: 1) == 0)
            #expect((1...1_400).allSatisfy { timing.progress(at: $0) > timing.progress(at: $0 - 1) })
            midpoints.insert(Int(timing.progress(at: 700) * 1_000_000))
        }
        #expect(midpoints.count > 60)
    }

    @Test func timingJerkEstimatesRemainContinuousAcrossControlJoins() {
        for seed in 1...16 {
            var random = MotionRandom(state: UInt64(seed))
            let timing = SliderMovementTiming(durationMilliseconds: 1_400, using: &random)
            for time in timing.continuityTimes {
                func jerk(_ h: Double) -> Double {
                    (timing.normalizedSpeed(at: time + h) - 2 * timing.normalizedSpeed(at: time)
                     + timing.normalizedSpeed(at: time - h)) / (h * h)
                }
                // A corner in speed would make this estimate diverge as the window shrinks.
                let coarse = jerk(0.00001)
                let fine = jerk(0.000005)
                #expect(abs(coarse - fine) <= 0.02 * max(1, abs(coarse)))
            }
        }
    }

    @Test func localSlowdownsAreVisibleAndDoNotBecomePositionJumps() {
        for seed in 1...64 {
            var random = MotionRandom(state: UInt64(seed))
            let timing = SliderMovementTiming(durationMilliseconds: 1_400, using: &random)
            #expect((1...2).contains(timing.slowdowns.count))
            for window in timing.slowdowns {
                let center = (window.start + window.end) / 2
                let edgeSpeed = min(timing.normalizedSpeed(at: window.start), timing.normalizedSpeed(at: window.end))
                #expect(timing.normalizedSpeed(at: center) < edgeSpeed * 0.4)
                #expect(timing.normalizedSpeed(at: center) > 0)
                #expect((0.08...0.14).contains(window.end - window.start))
            }
        }
    }

    @Test func fineSignalExistsBeforeSamplingAndIsNotRedrawnForSkippedFrames() {
        var random = MotionRandom(state: 42)
        let signal = SliderFineJitter(durationMilliseconds: 1_400, using: &random)
        let before = signal.value(at: 700)
        #expect(signal.value(at: 0) == 0 && signal.value(at: 1_400) == 0)
        for time in 1..<1_400 {
            #expect(abs(signal.value(at: time)) <= 0.075 + 1e-10)
            #expect(abs(signal.value(at: time + 1) - signal.value(at: time)) <= 0.025)
        }
        #expect(signal.value(at: 700) == before)
        #expect((29...85).contains(signal.knots.count))
    }
}

private struct MotionRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
