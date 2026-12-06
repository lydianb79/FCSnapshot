import Foundation

/// A snapshot in the library: its sidecar plus the files on disk.
public struct Snapshot: Sendable, Identifiable, Hashable {
    public var sidecar: SnapshotSidecar
    /// The folder holding the snapshot's files (normally its own folder).
    public var folder: URL
    public var baseName: String
    public var imageSize: Int?
    /// The user folder ("dev", "good", …) the snapshot is filed in; nil when it sits directly in the library.
    public var group: String?

    public var id: URL { folder.appending(path: SnapshotNaming.fileName(baseName, .sidecar)) }
    public func url(_ type: SnapshotNaming.FileType) -> URL { folder.appending(path: SnapshotNaming.fileName(baseName, type)) }
    public var imageURL: URL? { sidecar.kind == .full ? url(.image) : nil }
    public var diffURL: URL { url(.diff) }
    public var dumpURL: URL { url(.dump) }
    public var sidecarURL: URL { url(.sidecar) }
    public var isFull: Bool { sidecar.kind == .full }
    /// The settings text to restore: the `diff all`, or the `dump all` for snapshots imported from a dump.
    public var settingsURL: URL { sidecar.settingsFile == .dump ? dumpURL : diffURL }
    /// The snapshot has a folder of its own (as opposed to loose files copied into a folder by hand).
    var hasOwnFolder: Bool { folder.lastPathComponent == baseName }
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

/// The snapshot library: plain files in a user-chosen folder, one subfolder per snapshot, optionally
/// filed into user folders one level down:
/// ```
/// Library/
///     2026-12-05_2058_BTFL_4.5.1_SPEEDYBEEF405V4_before-filter-test/   ← unfiled snapshot
///         ….bin / .diff.txt / .dump.txt / .json
///     good/                                                            ← user folder
///         2026-12-06_1012_INAV_9.1.0_MATEKF722SE/
/// ```
/// Loose sidecars (copied in by hand) are read too, in the library or in a user folder.
public actor SnapshotStore {
    public let root: URL
    private let fileManager = FileManager.default
    private let timeZone: TimeZone

    public init(root: URL, timeZone: TimeZone = .current) {
        self.root = root
        self.timeZone = timeZone
    }

    // MARK: Loading

    public func loadAll() throws -> [Snapshot] {
        var snapshots = try snapshots(in: root, group: nil)
        for group in try loadGroups() {
            snapshots += (try? self.snapshots(in: groupURL(group), group: group)) ?? []
        }
        return snapshots.sorted { $0.sidecar.createdAt > $1.sidecar.createdAt }
    }

    /// User folders, sorted by name (including empty ones).
    public func loadGroups() throws -> [String] {
        try directories(in: root).filter(isGroupFolder).map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func snapshots(in directory: URL, group: String?) throws -> [Snapshot] {
        var result: [Snapshot] = []
        let contents = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                           options: [.skipsHiddenFiles])
        for url in contents {
            if isDirectory(url) {
                guard !isGroupFolder(url) else { continue }
                let inner = (try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                for json in inner where json.pathExtension == "json" {
                    if let snapshot = load(sidecarAt: json, group: group) { result.append(snapshot) }
                }
            } else if url.pathExtension == "json", let snapshot = load(sidecarAt: url, group: group) {
                result.append(snapshot)
            }
        }
        return result
    }

    private func load(sidecarAt url: URL, group: String?) -> Snapshot? {
        guard let data = try? Data(contentsOf: url), let sidecar = try? SnapshotSidecar.decode(data) else { return nil }
        let base = String(url.lastPathComponent.dropLast(".json".count))
        let folder = url.deletingLastPathComponent()
        let image = folder.appending(path: SnapshotNaming.fileName(base, .image))
        let size = (try? fileManager.attributesOfItem(atPath: image.path)[.size] as? Int) ?? nil
        return Snapshot(sidecar: sidecar, folder: folder, baseName: base, imageSize: size, group: group)
    }

    /// A user folder is a directory in the library that holds no snapshot files itself.
    private func isGroupFolder(_ url: URL) -> Bool {
        guard url.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL, isDirectory(url) else { return false }
        let inner = (try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let snapshotExtensions: Set<String> = ["json", "bin", "txt"]
        return !inner.contains { !isDirectory($0) && snapshotExtensions.contains($0.pathExtension) }
            && !SnapshotNaming.looksLikeSnapshotName(url.lastPathComponent)
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    private func directories(in url: URL) throws -> [URL] {
        try fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            .filter(isDirectory)
    }

    private func groupURL(_ group: String?) -> URL {
        group.map { root.appending(path: $0) } ?? root
    }

    // MARK: Saving

    /// Saves a new snapshot, into `group` if given (the folder is created if needed).
    public func save(_ draft: SnapshotDraft, group: String? = nil) throws -> Snapshot {
        let parent = groupURL(group)
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        let base = uniqueBaseName(SnapshotNaming.baseName(for: draft.sidecar, timeZone: timeZone), in: parent)
        let folder = parent.appending(path: base)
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
        return load(sidecarAt: folder.appending(path: SnapshotNaming.fileName(base, .sidecar)), group: group)!
    }

    /// Renames the label: renames every file and the snapshot's folder consistently, then updates the sidecar.
    public func rename(_ snapshot: Snapshot, label: String) throws -> Snapshot {
        var sidecar = snapshot.sidecar
        sidecar.label = label
        let newBase = SnapshotNaming.baseName(for: sidecar, timeZone: timeZone)
        guard newBase != snapshot.baseName else { return try updateSidecar(snapshot, sidecar) }
        let parent = snapshot.hasOwnFolder ? snapshot.folder.deletingLastPathComponent() : snapshot.folder
        let finalBase = uniqueBaseName(newBase, in: parent)
        for type in SnapshotNaming.FileType.allCases {
            let old = snapshot.url(type)
            guard fileManager.fileExists(atPath: old.path) else { continue }
            try fileManager.moveItem(at: old, to: snapshot.folder.appending(path: SnapshotNaming.fileName(finalBase, type)))
        }
        var folder = snapshot.folder
        if snapshot.hasOwnFolder {
            let newFolder = parent.appending(path: finalBase)
            try fileManager.moveItem(at: folder, to: newFolder)
            folder = newFolder
        }
        let moved = Snapshot(sidecar: sidecar, folder: folder, baseName: finalBase, imageSize: snapshot.imageSize, group: snapshot.group)
        return try updateSidecar(moved, sidecar)
    }

    public func updateNotes(_ snapshot: Snapshot, notes: String) throws -> Snapshot {
        var sidecar = snapshot.sidecar
        sidecar.notes = notes
        return try updateSidecar(snapshot, sidecar)
    }

    @discardableResult
    /// Gives a snapshot saved before snapshot IDs existed its permanent ID (written to its details file).
    public func ensureID(_ snapshot: Snapshot) throws -> Snapshot {
        guard snapshot.sidecar.snapshotID == nil else { return snapshot }
        var sidecar = snapshot.sidecar
        sidecar.snapshotID = UUID().uuidString
        return try updateSidecar(snapshot, sidecar)
    }

    private func updateSidecar(_ snapshot: Snapshot, _ sidecar: SnapshotSidecar) throws -> Snapshot {
        try sidecar.encoded().write(to: snapshot.sidecarURL, options: .atomic)
        var updated = snapshot
        updated.sidecar = sidecar
        return updated
    }

    /// Copies a snapshot under a new label ("<label> copy"), in the same user folder.
    public func duplicate(_ snapshot: Snapshot) throws -> Snapshot {
        var sidecar = snapshot.sidecar
        sidecar.label = sidecar.label.isEmpty ? "copy" : sidecar.label + " copy"
        sidecar.snapshotID = UUID().uuidString   // a copy is a snapshot of its own
        let parent = groupURL(snapshot.group)
        let base = uniqueBaseName(SnapshotNaming.baseName(for: sidecar, timeZone: timeZone), in: parent)
        let folder = parent.appending(path: base)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        for type in SnapshotNaming.FileType.allCases where type != .sidecar {
            let source = snapshot.url(type)
            guard fileManager.fileExists(atPath: source.path) else { continue }
            try fileManager.copyItem(at: source, to: folder.appending(path: SnapshotNaming.fileName(base, type)))
        }
        try sidecar.encoded().write(to: folder.appending(path: SnapshotNaming.fileName(base, .sidecar)), options: .atomic)
        return load(sidecarAt: folder.appending(path: SnapshotNaming.fileName(base, .sidecar)), group: snapshot.group)!
    }

    /// Saves edited settings as a new snapshot next to the original, which stays untouched.
    /// A firmware + settings snapshot keeps its flash image (which still holds the original settings);
    /// the edited text replaces the settings file the snapshot restores from (diff, or dump for imported dumps).
    public func saveEditedCopy(of original: Snapshot, settingsText: String, label: String, notes: String,
                               date: Date = Date()) throws -> Snapshot {
        var sidecar = original.sidecar
        sidecar.label = label
        sidecar.notes = notes
        sidecar.createdAt = date
        sidecar.editedFrom = original.baseName
        sidecar.snapshotID = UUID().uuidString
        let edited = original.sidecar.settingsFile ?? .diff
        let diff = edited == .diff ? settingsText : ((try? String(contentsOf: original.diffURL, encoding: .utf8)) ?? "")
        let dump = edited == .dump ? settingsText : ((try? String(contentsOf: original.dumpURL, encoding: .utf8)) ?? "")
        var imageCopy: URL?
        if let image = original.imageURL {
            let temp = fileManager.temporaryDirectory.appending(path: "fcsnapshot-copy-\(UUID().uuidString).bin")
            try fileManager.copyItem(at: image, to: temp)
            imageCopy = temp
        }
        return try save(SnapshotDraft(sidecar: sidecar, imageFile: imageCopy, diff: diff, dump: dump), group: original.group)
    }

    /// Moves the snapshot to the Trash (its folder, or its files if it has no folder of its own).
    public func trash(_ snapshot: Snapshot) throws {
        if snapshot.hasOwnFolder {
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

    private func uniqueBaseName(_ base: String, in parent: URL) -> String {
        var candidate = base
        var counter = 2
        while fileManager.fileExists(atPath: parent.appending(path: candidate).path)
                || fileManager.fileExists(atPath: parent.appending(path: SnapshotNaming.fileName(candidate, .sidecar)).path) {
            candidate = "\(base)-\(counter)"
            counter += 1
        }
        return candidate
    }

    // MARK: User folders

    /// Makes a folder name safe for the file system: no slashes or colons, no leading dot.
    public static func sanitizeGroupName(_ name: String) -> String {
        var clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while clean.hasPrefix(".") { clean.removeFirst() }
        return String(clean.prefix(60))
    }

    @discardableResult
    public func createGroup(_ name: String) throws -> String {
        let clean = Self.sanitizeGroupName(name)
        guard !clean.isEmpty else {
            throw FCError(.fileError, title: "Folder name missing", message: "Enter a name for the folder.")
        }
        let url = root.appending(path: clean)
        guard !fileManager.fileExists(atPath: url.path) else {
            throw FCError(.fileError, title: "Folder already exists", message: "There is already a folder named “\(clean)”.")
        }
        try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
        return clean
    }

    @discardableResult
    public func renameGroup(_ old: String, to new: String) throws -> String {
        let clean = Self.sanitizeGroupName(new)
        guard !clean.isEmpty else {
            throw FCError(.fileError, title: "Folder name missing", message: "Enter a name for the folder.")
        }
        guard clean != old else { return old }
        let target = root.appending(path: clean)
        guard !fileManager.fileExists(atPath: target.path) || clean.lowercased() == old.lowercased() else {
            throw FCError(.fileError, title: "Folder already exists", message: "There is already a folder named “\(clean)”.")
        }
        try fileManager.moveItem(at: root.appending(path: old), to: target)
        return clean
    }

    /// Removes a user folder. Its snapshots are kept: they move back into the library.
    public func deleteGroup(_ name: String) throws {
        let url = root.appending(path: name)
        for item in try fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            try fileManager.moveItem(at: item, to: root.appending(path: uniqueBaseName(item.lastPathComponent, in: root)))
        }
        try fileManager.removeItem(at: url)
    }

    /// Moves a snapshot into a user folder (nil = back into the library itself).
    public func move(_ snapshot: Snapshot, to group: String?) throws -> Snapshot {
        guard snapshot.group != group else { return snapshot }
        let parent = groupURL(group)
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        if snapshot.hasOwnFolder {
            let name = uniqueBaseName(snapshot.baseName, in: parent)
            let target = parent.appending(path: name)
            try fileManager.moveItem(at: snapshot.folder, to: target)
            var moved = snapshot
            moved.folder = target
            moved.group = group
            // The folder may have been renamed to stay unique; keep file names matching it.
            if name != snapshot.baseName {
                for type in SnapshotNaming.FileType.allCases {
                    let old = target.appending(path: SnapshotNaming.fileName(snapshot.baseName, type))
                    if fileManager.fileExists(atPath: old.path) {
                        try fileManager.moveItem(at: old, to: target.appending(path: SnapshotNaming.fileName(name, type)))
                    }
                }
                moved.baseName = name
            }
            return moved
        }
        // Loose files: give them a folder of their own at the destination.
        let name = uniqueBaseName(snapshot.baseName, in: parent)
        let target = parent.appending(path: name)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: false)
        for type in SnapshotNaming.FileType.allCases {
            let old = snapshot.url(type)
            if fileManager.fileExists(atPath: old.path) {
                try fileManager.moveItem(at: old, to: target.appending(path: SnapshotNaming.fileName(name, type)))
            }
        }
        return Snapshot(sidecar: snapshot.sidecar, folder: target, baseName: name, imageSize: snapshot.imageSize, group: group)
    }
}
