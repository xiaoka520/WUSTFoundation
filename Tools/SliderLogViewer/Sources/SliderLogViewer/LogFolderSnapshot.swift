import Foundation

struct LogFileStamp: Equatable {
    let modified: Date
    let created: Date
    let size: UInt64
    // Atomic saves replace the inode, sometimes without changing byte count.
    let inode: UInt64
}

struct LogFolderEntry: Identifiable, Equatable {
    let url: URL
    let stamp: LogFileStamp
    var id: URL { url }
}

enum LogFolderSnapshot {
    static func read(_ folders: [URL]) -> [URL: LogFileStamp] {
        var result: [URL: LogFileStamp] = [:]
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            for entry in files where ["log", "json"].contains(entry.pathExtension.lowercased()) {
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: entry.path),
                      attributes[.type] as? FileAttributeType == .typeRegular else { continue }
                let url = entry.resolvingSymlinksInPath()
                result[url] = LogFileStamp(modified: attributes[.modificationDate] as? Date ?? .distantPast,
                    created: attributes[.creationDate] as? Date ?? .distantPast,
                    size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
                    inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0)
            }
        }
        return result
    }

    static func newest(in files: [URL: LogFileStamp]) -> URL? {
        ordered(in: files).first?.url
    }

    static func ordered(in files: [URL: LogFileStamp]) -> [LogFolderEntry] {
        files.keys.sorted { lhs, rhs in
            let left = files[lhs]!, right = files[rhs]!
            if left.created != right.created { return left.created > right.created }
            if left.modified != right.modified { return left.modified > right.modified }
            return lhs.path > rhs.path
        }.map { LogFolderEntry(url: $0, stamp: files[$0]!) }
    }
}
