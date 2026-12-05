import Foundation

/// A snapshot packed into one shareable file (`.fcsnap`, a zip of the snapshot's folder).
public enum SnapshotArchive {
    public static let fileExtension = "fcsnap"
    public static let typeIdentifier = "local.fcsnapshot.snapshot"
    static let ditto = URL(filePath: "/usr/bin/ditto")

    /// Writes `snapshot` as a `.fcsnap` file.
    public static func export(_ snapshot: Snapshot, to url: URL) async throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "fcsnap-export-\(UUID().uuidString)")
        let folder = staging.appending(path: snapshot.baseName)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        for type in SnapshotNaming.FileType.allCases {
            let source = snapshot.url(type)
            if fm.fileExists(atPath: source.path) {
                try fm.copyItem(at: source, to: folder.appending(path: source.lastPathComponent))
            }
        }
        try? fm.removeItem(at: url)
        let result = try await ProcessRunner.run(ditto, ["-c", "-k", "--keepParent", folder.path, url.path])
        guard result.succeeded else {
            throw FCError(.fileError, title: "Export failed", message: "The snapshot couldn't be packed.", details: result.output)
        }
    }

    /// Unpacks a `.fcsnap` file, checks it, and adds it to the library.
    public static func importArchive(_ url: URL, into store: SnapshotStore, group: String?) async throws -> Snapshot {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "fcsnap-import-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let result = try await ProcessRunner.run(ditto, ["-x", "-k", url.path, staging.path])
        guard result.succeeded else {
            throw FCError(.fileError, title: "Not a snapshot file", message: "\(url.lastPathComponent) couldn't be unpacked.", details: result.output)
        }
        // The sidecar sits in the snapshot folder (or directly in the archive).
        let enumerator = fm.enumerator(at: staging, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        guard let json = (enumerator?.allObjects as? [URL])?.first(where: { $0.pathExtension == "json" && !$0.path.contains("__MACOSX") }),
              let sidecar = try? SnapshotSidecar.decode(Data(contentsOf: json)) else {
            throw FCError(.fileError, title: "Not a snapshot file", message: "\(url.lastPathComponent) doesn't contain an FC Snapshot.")
        }
        let base = String(json.lastPathComponent.dropLast(".json".count))
        let folder = json.deletingLastPathComponent()
        if sidecar.kind == .full {
            let image = folder.appending(path: SnapshotNaming.fileName(base, .image))
            guard fm.fileExists(atPath: image.path), let expected = sidecar.sha256,
                  try FlashImage.sha256(of: image) == expected else {
                throw FCError(.checksumMismatch, title: "The snapshot file is damaged",
                              message: "The firmware image in \(url.lastPathComponent) is missing or doesn't match its SHA-256.")
            }
        }
        return try await store.adopt(folder: folder, baseName: base, group: group)
    }
}

extension SnapshotStore {
    /// Moves a snapshot's files from `folder` into the library (renamed if the name is taken).
    public func adopt(folder: URL, baseName: String, group: String?) throws -> Snapshot {
        let fm = FileManager.default
        let parent = group.map { root.appending(path: $0) } ?? root
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        var name = baseName
        var counter = 2
        while fm.fileExists(atPath: parent.appending(path: name).path) {
            name = "\(baseName)-\(counter)"
            counter += 1
        }
        let target = parent.appending(path: name)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        for type in SnapshotNaming.FileType.allCases {
            let source = folder.appending(path: SnapshotNaming.fileName(baseName, type))
            if fm.fileExists(atPath: source.path) {
                try fm.moveItem(at: source, to: target.appending(path: SnapshotNaming.fileName(name, type)))
            }
        }
        guard let snapshot = try loadAll().first(where: { $0.folder.standardizedFileURL == target.standardizedFileURL }) else {
            throw FCError(.fileError, title: "Import failed", message: "The snapshot couldn't be added to the library.")
        }
        return snapshot
    }
}
