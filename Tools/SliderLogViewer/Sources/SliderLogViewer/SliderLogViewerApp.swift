import SwiftUI
import AppKit
import Charts
import UniformTypeIdentifiers
import Combine

@MainActor final class ViewerModel: ObservableObject {
    @Published var document: LogDocument?
    @Published var file: URL?
    @Published var selection: Int?
    @Published var error: String?
    @Published var autoFollow = true
    @Published private(set) var followMessage: String?
    @Published private(set) var folder: URL
    @Published private(set) var entries: [LogFolderEntry] = []
    private var initialized = false
    private var monitoredFolders: [URL]
    private var snapshot: [URL: LogFileStamp] = [:]
    private var pendingFile: URL?
    init(monitoredFolders: [URL]? = nil) {
        let remembered = UserDefaults.standard.string(forKey: "WUSTLogViewer.lastFolder")
        let root = monitoredFolders?.first ?? remembered.map { URL(fileURLWithPath: $0) } ?? Self.logFolder
        let canonical = root.resolvingSymlinksInPath()
        folder = canonical
        self.monitoredFolders = monitoredFolders ?? [canonical, canonical.appendingPathComponent("Trajectories", isDirectory: true)]
    }
    static var logFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WUSTDemo/Diagnostics", isDirectory: true)
    }
    static var trajectoryFolder: URL { logFolder.appendingPathComponent("Trajectories", isDirectory: true) }
    var selected: LogAttempt? { document?.attempts.first { $0.id == selection } }
    @discardableResult func open(_ url: URL, automatic: Bool = false) -> Bool {
        if !automatic { pendingFile = nil }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let url = url.resolvingSymlinksInPath()
        do {
            let parsed = try SliderLogParser.read(url)
            let previousSelection = file == url ? selection : nil
            document = parsed
            file = url
            selection = parsed.attempts.first { $0.id == previousSelection }?.id ?? parsed.attempts.first?.id
            error = nil
            followMessage = nil
            return true
        } catch {
            if automatic { followMessage = "新文件暂时无法读取，等待写入完成后重试" }
            else { self.error = error.localizedDescription }
            return false
        }
    }
    func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText, .json, .data]
        panel.directoryURL = folder
        if panel.runModal() == .OK, let url = panel.url { browse(url) }
    }
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = "查看此文件夹"
        if panel.runModal() == .OK, let url = panel.url { useFolder(url) }
    }
    func useFolder(_ url: URL, remember: Bool = true) {
        folder = url.resolvingSymlinksInPath()
        monitoredFolders = [folder, folder.appendingPathComponent("Trajectories", isDirectory: true)]
        if remember { UserDefaults.standard.set(folder.path, forKey: "WUSTLogViewer.lastFolder") }
        document = nil
        file = nil
        selection = nil
        pendingFile = nil
        followMessage = nil
        error = nil
        autoFollow = true
        latest()
    }
    func browse(_ url: URL) {
        let resolved = url.resolvingSymlinksInPath()
        var directory: ObjCBool = false
        if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &directory), directory.boolValue {
            useFolder(resolved)
        } else {
            if !monitoredFolders.contains(where: { $0.resolvingSymlinksInPath() == resolved.deletingLastPathComponent() }) {
                useFolder(resolved.deletingLastPathComponent())
            }
            open(resolved)
        }
    }
    private func updateEntries(_ files: [URL: LogFileStamp]) {
        let updated = LogFolderSnapshot.ordered(in: files)
        if entries != updated { entries = updated }
    }
    func latest() {
        snapshot = LogFolderSnapshot.read(monitoredFolders)
        updateEntries(snapshot)
        if let url = LogFolderSnapshot.newest(in: snapshot) { open(url) }
    }
    /// Poll directories, rather than file handles, so atomic replacement and late-created folders work.
    func refreshWatchedFiles() {
        let files = LogFolderSnapshot.read(monitoredFolders)
        updateEntries(files)
        guard autoFollow else { return }
        let added = files.filter { snapshot[$0.key] == nil }
        let newest = LogFolderSnapshot.newest(in: added)
        let changedCurrent = file.flatMap { url in
            files[url] != nil && files[url] != snapshot[url] ? url : nil
        }
        snapshot = files
        let candidate = newest ?? pendingFile.flatMap { files[$0] != nil ? $0 : nil }
            ?? changedCurrent ?? (file == nil ? LogFolderSnapshot.newest(in: files) : nil)
        guard let candidate else { return }
        pendingFile = open(candidate, automatic: true) ? nil : candidate
    }
    func watchFiles() async {
        while !Task.isCancelled {
            refreshWatchedFiles()
            do { try await Task.sleep(for: .milliseconds(500)) }
            catch { return }
        }
    }
    func initial() {
        guard !initialized else { return }
        initialized = true
        snapshot = LogFolderSnapshot.read(monitoredFolders)
        updateEntries(snapshot)
        guard file == nil else { return }
        if let argument = CommandLine.arguments.dropFirst().first, !argument.hasPrefix("-") {
            browse(URL(fileURLWithPath: argument))
        } else { latest() }
    }
}

@main struct SliderLogViewerApp: App {
    @StateObject private var model = ViewerModel()
    var body: some Scene {
        WindowGroup("WUST 轨迹日志查看器") {
            ViewerWindow(model: model)
                .frame(minWidth: 900, minHeight: 650)
                .onOpenURL { model.browse($0) }
                .task {
                    model.initial()
                    NSApplication.shared.activate(ignoringOtherApps: true)
                    await model.watchFiles()
                }
        }
        .defaultSize(width: 1180, height: 880)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("选择日志文件夹…") { model.chooseFolder() }.keyboardShortcut("o")
                Button("打开单个日志…") { model.chooseFile() }.keyboardShortcut("o", modifiers: [.command, .shift])
                Button("打开最新日志") { model.latest() }.keyboardShortcut("r")
                Toggle("自动跟随新文件", isOn: $model.autoFollow)
            }
        }
    }
}

private struct ViewerWindow: View {
    @ObservedObject var model: ViewerModel
    @State private var dropping = false
    var body: some View {
        NavigationSplitView {
            List(selection: Binding<URL?>(get: { model.file }, set: { if let url = $0 { model.open(url) } })) {
                ForEach(model.entries) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.url.lastPathComponent).font(.headline).lineLimit(2).truncationMode(.middle)
                        Text(entry.stamp.created, format: .dateTime.month().day().hour().minute().second())
                            .font(.caption).foregroundStyle(.secondary)
                        Label(entry.url.pathExtension.lowercased() == "log" ? "诊断日志" : "轨迹 JSON", systemImage: "doc.text")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 5).tag(entry.url)
                }
            }
            .overlay { if model.entries.isEmpty { ContentUnavailableView("文件夹内暂无日志", systemImage: "folder", description: Text("新日志出现后会自动载入")) } }
            .navigationTitle("日志文件（\(model.entries.count)）")
            .navigationSplitViewColumnWidth(min: 240, ideal: 310)
        } detail: {
            if let attempt = model.selected {
                VStack(spacing: 0) {
                    if let document = model.document, document.attempts.count > 1 {
                        Picker("本文件内的校验记录", selection: Binding<Int>(get: { model.selection ?? 0 }, set: { model.selection = $0 })) {
                            ForEach(document.attempts) { Text("\($0.title) · \($0.status)").tag($0.id) }
                        }.padding(12)
                        Divider()
                    }
                    AttemptDetail(attempt: attempt).id("\(model.file?.path ?? "")-\(attempt.id)")
                }
            } else {
                ContentUnavailableView("选择有日志的文件夹", systemImage: "folder",
                    description: Text("左侧列出全部日志，点击查看；新文件出现时自动切换。也可把文件夹拖入窗口。"))
            }
        }
        .navigationSubtitle(model.folder.path)
        .toolbar {
            ToolbarItemGroup {
                Button { model.chooseFolder() } label: { Label("选择文件夹", systemImage: "folder") }.labelStyle(.titleAndIcon)
                Button { model.latest() } label: { Label("最新日志", systemImage: "arrow.clockwise") }
                Button { NSWorkspace.shared.open(model.folder) } label: { Label("在访达中显示文件夹", systemImage: "folder.badge.gearshape") }
                Toggle(isOn: $model.autoFollow) { Label("自动跟随", systemImage: "arrow.triangle.2.circlepath") }
                    .help("自动打开新轨迹，并刷新当前文件的校验结果；关闭后可停留在历史记录")
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text(model.file?.path ?? model.folder.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                Text(model.followMessage ?? (model.autoFollow ? "自动跟随新文件" : "已暂停跟随"))
                if let doc = model.document { Text("\(doc.attempts.count) 次记录 · \(doc.traceCount) 段逐点数据") }
            }.font(.caption).foregroundStyle(.secondary).padding(10).background(.bar)
        }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 10).stroke(.tint, lineWidth: 3).padding(5).allowsHitTesting(false) } }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropping) { providers in
            guard let provider = providers.first else { return false }
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                guard let data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in model.browse(url) }
            }
            return true
        }
        .alert("打开失败", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("好") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }
}

enum PlotKind: String, CaseIterable, Identifiable {
    case space = "空间轨迹", horizontal = "水平 / 时间", vertical = "纵向 / 时间", interval = "采样间隔"
    var id: String { rawValue }
    var isSpatial: Bool { self == .space }
}
private struct AttemptDetail: View {
    let attempt: LogAttempt
    @State private var kind: PlotKind = .space
    @State private var time = 0.0
    @State private var playing = false
    @State private var speed = 1.0
    @State private var previousTick = Date()
    private let timer = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()
    private var samples: [Sample] { attempt.trace?.samples ?? [] }
    private var duration: Double { Double(samples.last?.time ?? 0) }
    private var current: Sample? { samples.last { Double($0.time) <= time } ?? samples.first }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text(attempt.title).font(.title2.bold())
                    Spacer()
                    Text(attempt.status).font(.headline).foregroundStyle(attempt.code == 1 ? Color.green : Color.secondary)
                }
                HStack(spacing: 24) {
                    metric("提交位移", attempt.move.map { String(format: "%.3f", $0) } ?? "未记录")
                    metric("匹配分数", attempt.score.map { String(format: "%.3f", $0) } ?? "未记录")
                    metric("轨迹点数", attempt.pointCount.map(String.init) ?? "未记录")
                    metric("运动时长", attempt.duration.map { "\($0) ms" } ?? "未记录")
                }
                if let trace = attempt.trace {
                    Label("日志原始逐点数据 · 折线连接，无平滑拟合", systemImage: "checkmark.seal")
                        .font(.callout).foregroundStyle(.secondary)
                    Picker("图形", selection: $kind) {
                        ForEach(PlotKind.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    TracePlot(samples: samples, trace: trace, kind: kind, selected: current)
                        .frame(height: 295)
                    HStack {
                        Text("横纵轴分别缩放，请以刻度为准。圆点为实录点，折线只连接相邻点。")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("导出图表…", systemImage: "square.and.arrow.up") { exportChart(trace) }
                    }
                    HStack {
                        Button(playing ? "暂停" : "播放", systemImage: playing ? "pause.fill" : "play.fill") {
                            if time >= duration { time = 0 }
                            previousTick = Date(); playing.toggle()
                        }.buttonStyle(.borderedProminent)
                        Button("上一点", systemImage: "backward.end") { step(-1) }
                        Button("下一点", systemImage: "forward.end") { step(1) }
                        Picker("速度", selection: $speed) {
                            Text("0.25×").tag(0.25); Text("1×").tag(1.0); Text("2×").tag(2.0)
                        }.frame(width: 130)
                        Spacer()
                        Text("\(Int(time)) / \(Int(duration)) ms").monospacedDigit()
                    }
                    Slider(value: $time, in: 0...max(1, duration), onEditingChanged: { _ in playing = false })
                    if let p = current {
                        Text("点 \(p.id)  ·  a = \(p.x, specifier: "%.3f")  ·  b = \(p.y, specifier: "%.3f")  ·  c = \(p.delta) ms  ·  累计 \(p.time) ms")
                            .font(.callout.monospaced()).textSelection(.enabled)
                    }
                    Table(samples, selection: Binding<Int?>(get: { current?.id }, set: { id in
                        if let p = samples.first(where: { $0.id == id }) { playing = false; time = Double(p.time) }
                    })) {
                        TableColumn("点") { Text(String($0.id)) }.width(45)
                        TableColumn("水平 a") { Text($0.x.formatted(.number.precision(.fractionLength(3)))) }
                        TableColumn("纵向 b") { Text($0.y.formatted(.number.precision(.fractionLength(3)))) }
                        TableColumn("间隔 c / ms") { Text(String($0.delta)) }
                        TableColumn("累计 / ms") { Text(String($0.time)) }
                    }.frame(height: 215)
                } else {
                    ContentUnavailableView("这份旧日志没有逐点轨迹", systemImage: "waveform.path",
                        description: Text("只记录了点数、时长和纵向范围，无法还原真实抖动。用更新后的 Demo 生成新日志即可查看完整轨迹；此处不会生成示意线冒充实录。"))
                        .frame(height: 280)
                }
                DisclosureGroup("原始记录") {
                    Text(attempt.raw.isEmpty ? "此记录来自手拖 JSON，可在轨迹表中查看全部点。" : attempt.raw)
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(24)
        }
        .onReceive(timer) { now in
            guard playing else { return }
            time = min(duration, time + now.timeIntervalSince(previousTick) * 1000 * speed)
            previousTick = now
            if time >= duration { playing = false }
        }
    }
    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(title).font(.caption).foregroundStyle(.secondary); Text(value).font(.headline).monospacedDigit() }
    }
    @MainActor private func exportChart(_ trace: TracePayload) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "轨迹-\(attempt.id + 1)-\(kind.rawValue.replacingOccurrences(of: " / ", with: "-" )).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let view = VStack(alignment: .leading, spacing: 20) {
            Text("\(attempt.title) · \(attempt.status)").font(.title2.bold())
            Text("\(trace.tracks.count) 点 · \(Int(duration)) ms · 提交终点 \(trace.moveLength, specifier: "%.3f")")
            TracePlot(samples: samples, trace: trace, kind: kind, selected: nil).frame(height: 380)
            Text("原始采样点，直线连接；横纵轴分别缩放，无平滑拟合。").font(.caption)
        }.padding(32).frame(width: 1000).background(.white).foregroundStyle(.black).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        do { try data.write(to: url, options: .atomic) }
        catch { NSAlert(error: error).runModal() }
    }
    private func step(_ delta: Int) {
        playing = false
        let index = min(samples.count - 1, max(0, (current?.id ?? 0) + delta))
        if samples.indices.contains(index) { time = Double(samples[index].time) }
    }
}

struct TracePlot: View {
    let samples: [Sample]
    let trace: TracePayload
    let kind: PlotKind
    let selected: Sample?
    private var speedProfile: TrajectorySpeedProfile { TrajectorySpeedProfile(samples: samples) }
    private func speedColor(_ fraction: Double?) -> Color {
        guard let fraction else { return .gray }
        return Color(hue: (1 - fraction) / 3, saturation: 0.9, brightness: 0.85)
    }
    private func x(_ p: Sample) -> Double { kind.isSpatial ? p.x : Double(p.time) }
    private func y(_ p: Sample) -> Double {
        switch kind { case .space: -p.y; case .horizontal: p.x; case .vertical: p.y; case .interval: Double(p.delta) }
    }
    private var xRange: ClosedRange<Double> {
        if kind.isSpatial { return min(0, samples.map(\.x).min() ?? 0)...max(Double(trace.canvasLength), samples.map(\.x).max() ?? 0, 1) }
        return 0...max(1, Double(samples.last?.time ?? 0))
    }
    private var yRange: ClosedRange<Double> {
        let values = samples.map(y)
        let minimum = values.min() ?? 0, maximum = values.max() ?? 1
        let padding = max(2, (maximum - minimum) * 0.18)
        return (minimum - padding)...(maximum + padding)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            chart
            if kind.isSpatial { speedLegend }
        }
    }
    @ViewBuilder private var speedLegend: some View {
        let profile = speedProfile
        if let minimum = profile.minimum, let maximum = profile.maximum {
            if maximum > minimum {
                HStack(spacing: 8) {
                    Text("慢 \(minimum, specifier: "%.3f")")
                    LinearGradient(colors: [speedColor(0), speedColor(0.5), speedColor(1)], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 125, height: 9).clipShape(Capsule())
                    Text("快 \(maximum, specifier: "%.3f")")
                    Spacer(minLength: 0)
                }.font(.caption).monospacedDigit()
            } else {
                Label("全段速度相同：\(minimum, specifier: "%.3f") 单位/秒", systemImage: "circle.fill")
                    .font(.caption).foregroundStyle(speedColor(0))
            }
            Text("按本条轨迹的速度范围着色 · 单位/秒 · 紫点为当前播放位置 · 无有效时间间隔的线段为灰色")
                .font(.caption2).foregroundStyle(.secondary)
        } else {
            Text("无有效时间间隔，无法计算速度；线段显示为灰色。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private var chart: some View {
        let profile = speedProfile
        return Chart {
            if kind.isSpatial {
                ForEach(profile.segments) { segment in
                    ForEach([segment.start, segment.end]) { point in
                        LineMark(x: .value("横轴", x(point)), y: .value("纵轴", y(point)), series: .value("线段", segment.id))
                            .interpolationMethod(.linear)
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .foregroundStyle(speedColor(profile.fraction(for: segment.speed)))
                    }
                    PointMark(x: .value("横轴", x(segment.end)), y: .value("纵轴", y(segment.end)))
                        .symbolSize(14).foregroundStyle(speedColor(profile.fraction(for: segment.speed)))
                }
                if let first = samples.first {
                    PointMark(x: .value("横轴", x(first)), y: .value("纵轴", y(first)))
                        .symbolSize(14).foregroundStyle(.gray)
                }
            } else {
                ForEach(samples) { p in
                    LineMark(x: .value("横轴", x(p)), y: .value("纵轴", y(p)))
                        .interpolationMethod(.linear).foregroundStyle(.blue)
                    PointMark(x: .value("横轴", x(p)), y: .value("纵轴", y(p)))
                        .symbolSize(12).foregroundStyle(.blue.opacity(0.5))
                }
            }
            if kind.isSpatial {
                RuleMark(x: .value("提交终点", trace.moveLength))
                    .lineStyle(StrokeStyle(dash: [4, 4])).foregroundStyle(.secondary)
            }
            if let selected {
                PointMark(x: .value("当前横轴", x(selected)), y: .value("当前纵轴", y(selected)))
                    .symbolSize(75).foregroundStyle(kind.isSpatial ? Color.purple : Color.orange)
            }
        }
        .chartXScale(domain: xRange).chartYScale(domain: yRange)
        .chartLegend(.hidden)
        .chartXAxisLabel(kind.isSpatial ? "水平 a / 组件单位（虚线为提交终点）" : "累计时间 / ms")
        .chartYAxisLabel(kind.isSpatial ? "纵向 b / 向下为正" : kind == .horizontal ? "水平 a" : kind == .vertical ? "纵向 b" : "间隔 c / ms")
        .chartXAxis {
            AxisMarks { value in
                AxisGridLine(); AxisTick()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        if kind.isSpatial { Text(v.formatted(.number.precision(.fractionLength(3)))) }
                        else { Text(v.formatted(.number.precision(.fractionLength(0)))) }
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine(); AxisTick()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        if kind == .interval { Text(v.formatted(.number.precision(.fractionLength(0)))) }
                        else { Text((kind.isSpatial ? -v : v).formatted(.number.precision(.fractionLength(3)))) }
                    }
                }
            }
        }
        .accessibilityLabel("实际采样点及相邻点的直线连接。纵横轴分别按标尺缩放，不代表相同物理比例。")
    }
}
