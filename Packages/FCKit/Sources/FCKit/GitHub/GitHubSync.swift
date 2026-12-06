import Foundation

/// Where snapshots go in the repository.
public struct GitHubSettings: Sendable, Equatable {
    public var repository: GitHubRepository
    /// Empty: the repository's default branch.
    public var branch: String
    /// Folder inside the repository; empty for the top level.
    public var folder: String

    public init(repository: GitHubRepository, branch: String = "", folder: String = "") {
        self.repository = repository
        self.branch = branch.trimmingCharacters(in: .whitespaces)
        self.folder = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }
}

/// A snapshot found in the repository.
public struct RemoteSnapshot: Sendable, Identifiable, Hashable {
    /// Repository path of the snapshot's folder.
    public var folderPath: String
    public var baseName: String
    public var files: [String: GitHubTreeFile]
    public var sidecar: SnapshotSidecar?

    public var id: String { folderPath }
    public var size: Int { files.values.reduce(0) { $0 + $1.size } }

    public static func == (a: RemoteSnapshot, b: RemoteSnapshot) -> Bool { a.folderPath == b.folderPath && a.files == b.files }
    public func hash(into hasher: inout Hasher) { hasher.combine(folderPath) }
}

/// Uploads snapshots to a GitHub repository and imports them back.
///
/// Layout: `<folder>/<BOARD>/<snapshot name>/<snapshot name>.{bin,diff.txt,dump.txt,json}`, one commit per upload.
/// `<folder>/<BOARD>/latest.diff.txt` always holds the newest uploaded `diff all` of that board, so its history
/// on GitHub shows how the board's settings changed over time.
public struct GitHubSync: Sendable {
    public let client: GitHubClient
    public let settings: GitHubSettings

    public init(client: GitHubClient, settings: GitHubSettings) {
        self.client = client
        self.settings = settings
    }

    public static let latestDiffName = "latest.diff.txt"

    public var repository: GitHubRepository { settings.repository }

    /// The branch to use: the configured one, or the repository's default branch.
    public func resolvedBranch() async throws -> String {
        if !settings.branch.isEmpty { return settings.branch }
        return try await client.repositoryInfo(repository).defaultBranch
    }

    public static func boardFolder(for sidecar: SnapshotSidecar) -> String {
        SnapshotNaming.sanitize(sidecar.board, fallback: "UNKNOWN").uppercased()
    }

    func join(_ parts: String...) -> String {
        ([settings.folder] + parts).filter { !$0.isEmpty }.joined(separator: "/")
    }

    public func remoteFolder(for snapshot: Snapshot) -> String {
        join(Self.boardFolder(for: snapshot.sidecar), snapshot.baseName)
    }

    /// The snapshot's folder on github.com.
    public func webURL(for snapshot: Snapshot, branch: String) -> URL {
        let path = remoteFolder(for: snapshot).split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")
        return URL(string: "\(repository.webURL.absoluteString)/tree/\(branch)/\(path)") ?? repository.webURL
    }

    // MARK: Upload

    /// Uploads a snapshot as one commit. `updateLatest` also replaces the board's `latest.diff.txt`.
    public func upload(_ snapshot: Snapshot, updateLatest: Bool) async throws -> GitHubCommitResult {
        let branch = try await resolvedBranch()
        let folder = remoteFolder(for: snapshot)
        var files: [String: Data] = [:]
        for type in SnapshotNaming.FileType.allCases {
            let url = snapshot.url(type)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            files[folder + "/" + url.lastPathComponent] = try Data(contentsOf: url)
        }
        guard !files.isEmpty else {
            throw FCError(.fileError, title: "Nothing to upload", message: "The snapshot's files are missing.")
        }
        if updateLatest, let diff = try? Data(contentsOf: snapshot.diffURL) {
            files[join(Self.boardFolder(for: snapshot.sidecar), Self.latestDiffName)] = diff
        }
        let s = snapshot.sidecar
        var message = "\(s.kind == .full ? "Firmware + settings" : "Settings") backup of \(s.board) · \(s.variant.displayName) \(s.version)"
        if !s.label.isEmpty { message += " · \(s.label)" }
        message += "\n\nTaken \(s.createdAt.formatted(.iso8601)) with \(s.appVersion ?? "FC Snapshot")."
        if let sha = s.sha256 { message += "\nFlash image SHA-256: \(sha)" }
        // The same snapshot uploaded earlier under another name (its label was changed since): replace it.
        let replaced = try await earlierCopies(of: snapshot)
        let deleting = replaced.flatMap { $0.files.values.map(\.path) }
        if !replaced.isEmpty {
            message += "\nReplaces " + replaced.map(\.baseName).joined(separator: ", ") + " (renamed)."
        }
        // Never let GitHub fill in the account's private email address.
        let author = try await client.noreplyAuthor()
        return try await client.commit(repository, branch: branch, files: files, deleting: deleting, message: message, author: author)
    }

    /// Folders in the repository that hold this same snapshot under a different name: same board folder,
    /// same time/firmware/board part of the name (only the label differs) and the same time taken in the details.
    func earlierCopies(of snapshot: Snapshot) async throws -> [RemoteSnapshot] {
        let s = snapshot.sidecar
        // Names are DATE_TIME_FIRMWARE_VERSION_BOARD[_label]; the fields before the label never contain "_".
        let unlabeled = snapshot.baseName.split(separator: "_", omittingEmptySubsequences: false).prefix(5).joined(separator: "_")
        let boardPath = join(Self.boardFolder(for: s))
        let candidates = try await listRemoteSnapshots().filter {
            ($0.folderPath as NSString).deletingLastPathComponent == boardPath && $0.baseName != snapshot.baseName
                && ($0.baseName == unlabeled || $0.baseName.hasPrefix(unlabeled + "_"))
        }
        var result: [RemoteSnapshot] = []
        for var candidate in candidates {
            guard let json = candidate.files[SnapshotNaming.fileName(candidate.baseName, .sidecar)],
                  let sidecar = try? SnapshotSidecar.decode(try await client.blob(repository, sha: json.sha)) else { continue }
            candidate.sidecar = sidecar
            if sidecar.createdAt == s.createdAt && sidecar.kind == s.kind && sidecar.sha256 == s.sha256 { result.append(candidate) }
        }
        return result
    }

    // MARK: Listing and import

    /// Snapshot folders in the repository (sidecars not loaded yet).
    public func listRemoteSnapshots() async throws -> [RemoteSnapshot] {
        let branch = try await resolvedBranch()
        let prefix = settings.folder.isEmpty ? "" : settings.folder + "/"
        var byFolder: [String: [String: GitHubTreeFile]] = [:]
        for file in try await client.listFiles(repository, branch: branch) where file.path.hasPrefix(prefix) {
            let folder = (file.path as NSString).deletingLastPathComponent
            byFolder[folder, default: [:]][(file.path as NSString).lastPathComponent] = file
        }
        return byFolder.compactMap { folder, files in
            let base = (folder as NSString).lastPathComponent
            guard files[SnapshotNaming.fileName(base, .sidecar)] != nil else { return nil }
            return RemoteSnapshot(folderPath: folder, baseName: base, files: files, sidecar: nil)
        }
        .sorted { $0.baseName > $1.baseName }
    }

    /// Lists the repository's snapshots with their details.
    public func remoteSnapshots() async throws -> [RemoteSnapshot] {
        let list = try await listRemoteSnapshots()
        return try await withThrowingTaskGroup(of: RemoteSnapshot.self) { group in
            var running = 0
            var result: [RemoteSnapshot] = []
            for var remote in list {
                if running >= 6, let done = try await group.next() { result.append(done); running -= 1 }
                group.addTask {
                    if let json = remote.files[SnapshotNaming.fileName(remote.baseName, .sidecar)] {
                        remote.sidecar = try? SnapshotSidecar.decode(try await client.blob(repository, sha: json.sha))
                    }
                    return remote
                }
                running += 1
            }
            for try await done in group { result.append(done) }
            return result.sorted { ($0.sidecar?.createdAt ?? .distantPast) > ($1.sidecar?.createdAt ?? .distantPast) }
        }
    }

    /// Downloads a snapshot, checks its flash image and adds it to the library.
    public func download(_ remote: RemoteSnapshot, into store: SnapshotStore, group: String?) async throws -> Snapshot {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "fcsnap-github-\(UUID().uuidString)")
        let folder = staging.appending(path: remote.baseName)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        for type in SnapshotNaming.FileType.allCases {
            let name = SnapshotNaming.fileName(remote.baseName, type)
            guard let file = remote.files[name] else { continue }
            try await client.blob(repository, sha: file.sha).write(to: folder.appending(path: name))
        }
        let sidecar = try SnapshotSidecar.decode(Data(contentsOf: folder.appending(path: SnapshotNaming.fileName(remote.baseName, .sidecar))))
        if sidecar.kind == .full {
            let image = folder.appending(path: SnapshotNaming.fileName(remote.baseName, .image))
            guard fm.fileExists(atPath: image.path), let expected = sidecar.sha256, try FlashImage.sha256(of: image) == expected else {
                throw FCError(.checksumMismatch, title: "The snapshot on GitHub is damaged",
                              message: "The firmware image of \(remote.baseName) is missing or doesn't match its SHA-256.")
            }
        }
        return try await store.adopt(folder: folder, baseName: remote.baseName, group: group)
    }
}
