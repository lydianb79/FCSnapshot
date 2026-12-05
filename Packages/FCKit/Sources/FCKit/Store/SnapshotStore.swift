import Foundation

/// A snapshot in the library: its sidecar plus the files on disk.
public struct Snapshot: Sendable, Identifiable, Hashable {
    public var sidecar: SnapshotSidecar
    /// The snapshot's folder (one folder per snapshot).
    public var folder: URL
    public var baseName: String
    public var imageSize: Int?

    public var id: URL { folder.appending(path: SnapshotNaming.fileName(baseName, .sidecar)) }
    public func url(_ type: SnapshotNaming.FileType) -> URL { folder.appending(path: SnapshotNaming.fileName(baseName, type)) }
    public var imageURL: URL? { sidecar.kind == .full ? url(.image) : nil }
    public var diffURL: URL { url(.diff) }
    public var dumpURL: URL { url(.dump) }
    public var sidecarURL: URL { url(.sidecar) }
    public var isFull: Bool { sidecar.kind == .full }
}

/// What a workflow hands to the store to save.
public struct SnapshotDraft: Sendable {
    public var sidecar: SnapshotSidecar
    public var imageFile: URL?
    public var diff: String
    public var dump: String

    public init(sidecar: SnapshotSidecar, imageFile: URL?, diff: String, dump: String) {
        self.sidecar = sidecar
        self.imageFile = imageFile
        self.diff = diff
        self.dump = dump
    }
}

/// The snapshot library: plain files in a user-chosen folder, one subfolder per snapshot:
/// ```
/// 2026-12-05_2058_BTFL_4.5.1_SPEEDYBEEF405V4_before-filter-test/
///     2026-12-05_2058_BTFL_4.5.1_SPEEDYBEEF405V4_before-filter-test.bin / .diff.txt / .dump.txt / .json
/// ```
/// Loose sidecars directly in the root folder are read too, so files copied in by hand still show up.
public actor SnapshotStore {
    public let root: URL
    private let fileManager = FileManager.default
    private let timeZone: TimeZone

    public init(root: URL, timeZone: TimeZone = .current) {
        self.root = root
        self.timeZone = timeZone
    }

    public func loadAll() throws -> [Snapshot] {
        let contents = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                           options: [.skipsHiddenFiles])
        var snapshots: [Snapshot] = []
        for url in contents {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory {
                let inner = (try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                for json in inner where json.pathExtension == "json" {
                    if let snapshot = load(sidecarAt: json) { snapshots.append(snapshot) }
                }
            } else if url.pathExtension == "json", let snapshot = load(sidecarAt: url) {
                snapshots.append(snapshot)
            }
        }
        return snapshots.sorted { $0.sidecar.createdAt > $1.sidecar.createdAt }
    }

    private func load(sidecarAt url: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url), let sidecar = try? SnapshotSidecar.decode(data) else { return nil }
        let base = String(url.lastPathComponent.dropLast(".json".count))
        let folder = url.deletingLastPathComponent()
        let image = folder.appending(path: SnapshotNaming.fileName(base, .image))
        let size = (try? fileManager.attributesOfItem(atPath: image.path)[.size] as? Int) ?? nil
        return Snapshot(sidecar: sidecar, folder: folder, baseName: base, imageSize: size)
    }

    public func save(_ draft: SnapshotDraft) throws -> Snapshot {
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let base = uniqueBaseName(SnapshotNaming.baseName(for: draft.sidecar, timeZone: timeZone))
        let folder = root.appending(path: base)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            if draft.sidecar.kind == .full {
                guard let image = draft.imageFile else {
                    throw FCError(.fileError, title: "Missing flash image", message: "The full snapshot has no flash image.")
                }
                try fileManager.moveItem(at: image, to: folder.appending(path: SnapshotNaming.fileName(base, .image)))
            }
            try Data(draft.diff.utf8).write(to: folder.appending(path: SnapshotNaming.fileName(base, .diff)), options: .atomic)
            try Data(draft.dump.utf8).write(to: folder.appending(path: SnapshotNaming.fileName(base, .dump)), options: .atomic)
            try draft.sidecar.encoded().write(to: folder.appending(path: SnapshotNaming.fileName(base, .sidecar)), options: .atomic)
        } catch {
            try? fileManager.removeItem(at: folder)
            throw FCError(.fileError, title: "Could not save the snapshot", message: error.localizedDescription)
        }
        return load(sidecarAt: folder.appending(path: SnapshotNaming.fileName(base, .sidecar)))!
    }

    /// Renames the label: renames every file and the folder consistently, then updates the sidecar.
    public func rename(_ snapshot: Snapshot, label: String) throws -> Snapshot {
        var sidecar = snapshot.sidecar
        sidecar.label = label
        let newBase = SnapshotNaming.baseName(for: sidecar, timeZone: timeZone)
        guard newBase != snapshot.baseName else { return try updateSidecar(snapshot, sidecar) }
        let finalBase = uniqueBaseName(newBase)
        for type in SnapshotNaming.FileType.allCases {
            let old = snapshot.url(type)
            guard fileManager.fileExists(atPath: old.path) else { continue }
            try fileManager.moveItem(at: old, to: snapshot.folder.appending(path: SnapshotNaming.fileName(finalBase, type)))
        }
        var folder = snapshot.folder
        if folder.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL && folder.lastPathComponent == snapshot.baseName {
            let newFolder = root.appending(path: finalBase)
            try fileManager.moveItem(at: folder, to: newFolder)
            folder = newFolder
        }
        let moved = Snapshot(sidecar: sidecar, folder: folder, baseName: finalBase, imageSize: snapshot.imageSize)
        return try updateSidecar(moved, sidecar)
    }

    public func updateNotes(_ snapshot: Snapshot, notes: String) throws -> Snapshot {
        var sidecar = snapshot.sidecar
        sidecar.notes = notes
        return try updateSidecar(snapshot, sidecar)
    }

    @discardableResult
    private func updateSidecar(_ snapshot: Snapshot, _ sidecar: SnapshotSidecar) throws -> Snapshot {
        try sidecar.encoded().write(to: snapshot.sidecarURL, options: .atomic)
        var updated = snapshot
        updated.sidecar = sidecar
        return updated
    }

    /// Copies a snapshot under a new label ("<label> copy").
    public func duplicate(_ snapshot: Snapshot) throws -> Snapshot {
        var sidecar = snapshot.sidecar
        sidecar.label = sidecar.label.isEmpty ? "copy" : sidecar.label + " copy"
        let base = uniqueBaseName(SnapshotNaming.baseName(for: sidecar, timeZone: timeZone))
        let folder = root.appending(path: base)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        for type in SnapshotNaming.FileType.allCases where type != .sidecar {
            let source = snapshot.url(type)
            guard fileManager.fileExists(atPath: source.path) else { continue }
            try fileManager.copyItem(at: source, to: folder.appending(path: SnapshotNaming.fileName(base, type)))
        }
        try sidecar.encoded().write(to: folder.appending(path: SnapshotNaming.fileName(base, .sidecar)), options: .atomic)
        return load(sidecarAt: folder.appending(path: SnapshotNaming.fileName(base, .sidecar)))!
    }

    /// Moves the snapshot to the Trash (its folder, or its files if it lives loose in the root).
    public func trash(_ snapshot: Snapshot) throws {
        if snapshot.folder.standardizedFileURL != root.standardizedFileURL {
            try fileManager.trashItem(at: snapshot.folder, resultingItemURL: nil)
        } else {
            for type in SnapshotNaming.FileType.allCases where fileManager.fileExists(atPath: snapshot.url(type).path) {
                try fileManager.trashItem(at: snapshot.url(type), resultingItemURL: nil)
            }
        }
    }

    public func readDiff(_ snapshot: Snapshot) -> String {
        (try? String(contentsOf: snapshot.diffURL, encoding: .utf8)) ?? ""
    }

    private func uniqueBaseName(_ base: String) -> String {
        var candidate = base
        var counter = 2
        while fileManager.fileExists(atPath: root.appending(path: candidate).path)
                || fileManager.fileExists(atPath: root.appending(path: SnapshotNaming.fileName(candidate, .sidecar)).path) {
            candidate = "\(base)-\(counter)"
            counter += 1
        }
        return candidate
    }
}
