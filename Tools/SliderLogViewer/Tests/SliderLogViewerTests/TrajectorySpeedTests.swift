import Testing
@testable import SliderLogViewer

struct TrajectorySpeedTests {
    @Test func usesTwoDimensionalDistanceAndMilliseconds() throws {
        let trace = TracePayload(canvasLength: 280, moveLength: 3, tracks: [
            .init(a: 0, b: 0, c: 0), .init(a: 3, b: 4, c: 100),
            .init(a: 3, b: 4, c: 50), .init(a: 0, b: 0, c: 200)
        ])
        let profile = TrajectorySpeedProfile(samples: trace.samples)
        #expect(profile.segments.compactMap(\.speed) == [50, 0, 25])
        #expect(profile.minimum == 0)
        #expect(profile.maximum == 50)
        #expect(profile.fraction(for: 0) == 0)
        #expect(profile.fraction(for: 25) == 0.5)
        #expect(profile.fraction(for: 50) == 1)
        #expect(profile.segments[2].start.x == 3)
        #expect(profile.segments[2].end.x == 0)
    }

    @Test func zeroTimeIsUnknownAndDoesNotSkewTheColorScale() {
        let trace = TracePayload(canvasLength: 280, moveLength: 5, tracks: [
            .init(a: 0, b: 0, c: 0), .init(a: 1, b: 0, c: 0), .init(a: 5, b: 0, c: 100)
        ])
        let profile = TrajectorySpeedProfile(samples: trace.samples)
        #expect(profile.segments[0].speed == nil)
        #expect(profile.minimum == 40)
        #expect(profile.maximum == 40)
        #expect(profile.fraction(for: nil) == nil)
        #expect(profile.fraction(for: 40) == 0)
    }

    @Test func emptySinglePointAndStationaryTracesAreHandled() {
        let point = Sample(id: 0, x: 0, y: 0, delta: 0, time: 0)
        #expect(TrajectorySpeedProfile(samples: []).segments.isEmpty)
        #expect(TrajectorySpeedProfile(samples: [point]).maximum == nil)
        let stationary = TrajectorySpeedProfile(samples: [point, .init(id: 1, x: 0, y: 0, delta: 20, time: 20)])
        #expect(stationary.maximum == 0)
        #expect(stationary.fraction(for: 0) == 0)
    }
}
