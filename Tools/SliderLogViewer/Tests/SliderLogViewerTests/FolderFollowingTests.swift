import Foundation
import Testing
@testable import SliderLogViewer

@MainActor struct FolderFollowingTests {
    private func write(_ url: URL, code: Int? = nil) throws {
        var record: [String: Any] = ["attempt": 1, "status": "generated", "payload": [
            "canvasLength": 280, "moveLength": 99, "tracks": [
                ["a": 0, "b": 0, "c": 0], ["a": 99, "b": 2, "c": 47]
            ]
        ]]
        if let code { record["errorCode"] = code }
        let data = try JSONSerialization.data(withJSONObject: ["source": "WUSTDemo", "records": [record]])
        try data.write(to: url, options: .atomic)
    }

    @Test func followsNewFilesAndReloadsAtomicallyReplacedResults() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = ViewerModel(monitoredFolders: [folder])
        model.latest()
        #expect(model.file == nil)
        let first = folder.appendingPathComponent("first.json")
        try write(first)
        model.refreshWatchedFiles()
        #expect(model.file == first)
        #expect(model.selected?.status == "已生成 · 尚无校验结果")
        let selection = model.selection
        try write(first, code: 1)
        model.refreshWatchedFiles()
        #expect(model.selected?.code == 1)
        #expect(model.selection == selection)

        let second = folder.appendingPathComponent("second.json")
        try write(second)
        model.refreshWatchedFiles()
        #expect(model.file == second)
        #expect(Set(model.entries.map(\.url)) == [first, second])
        // A late result for an older file must not steal focus from the new trajectory.
        try write(first, code: 0)
        model.refreshWatchedFiles()
        #expect(model.file == second)
    }

    @Test func pauseHoldsTheCurrentFileAndResumeFindsMissedFiles() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appendingPathComponent("first.json")
        try write(first)
        let model = ViewerModel(monitoredFolders: [folder])
        model.latest()
        model.autoFollow = false
        let second = folder.appendingPathComponent("second.json")
        try write(second)
        model.refreshWatchedFiles()
        #expect(model.file == first)
        #expect(Set(model.entries.map(\.url)) == [first, second])
        model.autoFollow = true
        model.refreshWatchedFiles()
        #expect(model.file == second)
    }

    @Test func handlesLateCreatedFoldersAndRetriesIncompleteFilesWithoutAlerts() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = ViewerModel(monitoredFolders: [folder])
        model.latest()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("trace.json")
        try Data("{".utf8).write(to: file)
        model.refreshWatchedFiles()
        #expect(model.error == nil)
        #expect(model.followMessage != nil)
        #expect(model.document == nil)
        try write(file, code: 0)
        model.refreshWatchedFiles()
        #expect(model.file == file)
        #expect(model.selected?.code == 0)
        #expect(model.followMessage == nil)
    }

    @Test func backgroundLoopLoadsAFileAndStopsOnCancellation() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = ViewerModel(monitoredFolders: [folder])
        model.latest()
        let watcher = Task { await model.watchFiles() }
        defer { watcher.cancel() }
        let file = folder.appendingPathComponent("trace.json")
        try write(file)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while model.file == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.file == file)
        watcher.cancel()
        await watcher.value
    }

    @Test func folderBrowserListsEveryFileAndKeepsHistoryWhenSelectingAndFollowing() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let traces = root.appendingPathComponent("Trajectories", isDirectory: true)
        try FileManager.default.createDirectory(at: traces, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first.json")
        let second = traces.appendingPathComponent("second.json")
        try write(first, code: 0)
        try write(second, code: 1)
        try Data("ignored".utf8).write(to: root.appendingPathComponent("note.txt"))
        let model = ViewerModel(monitoredFolders: [root])
        model.useFolder(root, remember: false)
        #expect(Set(model.entries.map(\.url)) == [first, second])
        model.open(first)
        #expect(model.selected?.code == 0)
        #expect(model.entries.count == 2)
        let third = traces.appendingPathComponent("third.json")
        try write(third)
        model.refreshWatchedFiles()
        #expect(model.file == third)
        #expect(Set(model.entries.map(\.url)) == [first, second, third])
        model.open(second)
        #expect(model.selected?.code == 1)
        #expect(model.entries.count == 3)
    }

    @Test func changingFoldersClearsTheOldCatalogAndStopsFollowingTheOldFolder() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let firstFolder = root.appendingPathComponent("A", isDirectory: true)
        let nextFolder = root.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: firstFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nextFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try write(firstFolder.appendingPathComponent("first.json"))
        let model = ViewerModel(monitoredFolders: [firstFolder])
        model.useFolder(firstFolder, remember: false)
        #expect(model.entries.count == 1)
        model.useFolder(nextFolder, remember: false)
        #expect(model.folder == nextFolder)
        #expect(model.entries.isEmpty)
        #expect(model.document == nil)
        try write(firstFolder.appendingPathComponent("unrelated.json"))
        model.refreshWatchedFiles()
        #expect(model.entries.isEmpty)
        let newFile = nextFolder.appendingPathComponent("new.json")
        try write(newFile)
        model.refreshWatchedFiles()
        #expect(model.file == newFile)
        #expect(model.entries.map(\.url) == [newFile])
    }
}
