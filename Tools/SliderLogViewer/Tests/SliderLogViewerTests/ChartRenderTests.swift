import AppKit
import Foundation
import SwiftUI
import Testing
@testable import SliderLogViewer

struct ChartRenderTests {
    @Test @MainActor func rendersSpeedColorsAndLegend() throws {
        let trace = TracePayload(canvasLength: 280, moveLength: 220, tracks: [
            .init(a: 0, b: 0, c: 0), .init(a: 30, b: 4, c: 300),
            .init(a: 90, b: 6, c: 100), .init(a: 70, b: 8, c: 200),
            .init(a: 150, b: 10, c: 100), .init(a: 220, b: 0, c: 100)
        ])
        let view = TracePlot(samples: trace.samples, trace: trace, kind: .space, selected: trace.samples[2])
            .frame(width: 900, height: 380).padding(30).background(.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        let image = try #require(renderer.cgImage)
        #expect(image.width == 960)
        #expect(image.height == 440)
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("wust-speed-preview.png"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WUST_VIEWER_FIXTURES"] != nil))
    @MainActor func rendersAllChartsFromRecordedPoints() throws {
        let path = try #require(ProcessInfo.processInfo.environment["WUST_VIEWER_FIXTURES"]?.components(separatedBy: "\n").first)
        let document = try SliderLogParser.read(URL(fileURLWithPath: path))
        let attempt = try #require(document.attempts.first { !$0.discarded && $0.trace != nil })
        let trace = try #require(attempt.trace)
        let view = VStack(alignment: .leading, spacing: 25) {
            Text("实录图表 · \(attempt.title) · \(attempt.status)").font(.title2.bold())
            Text("\(trace.tracks.count) 点 · \(trace.samples.last?.time ?? 0) ms · 原始 JSON 逐点绘制")
            ForEach(PlotKind.allCases) { kind in
                Text(kind.rawValue).font(.headline)
                TracePlot(samples: trace.samples, trace: trace, kind: kind, selected: trace.samples.first)
                    .frame(height: 230)
            }
        }.padding(32).frame(width: 1000).background(.white).foregroundStyle(.black).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(image.width == 1000)
        #expect(image.height > 1000)
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("wust-viewer-preview.png"))
    }
}
