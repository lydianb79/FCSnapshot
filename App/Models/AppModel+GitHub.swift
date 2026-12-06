import AppKit
import FCKit
import Foundation

enum GitHubStatus: Equatable {
    case notConfigured
    case checking
    case connected(GitHubRepositoryInfo, branch: String)
    /// Signed in with the GitHub App, but the user hasn't given it access to this repository.
    case needsAccess(GitHubRepository)
    case failed(FCError)
}

enum GitHubUploadState: Equatable {
    case uploading
    case failed(FCError)
}

extension AppModel {
    var gitHubRepositoryRef: GitHubRepository? { GitHubRepository(string: gitHubRepository) }

    /// Repository and token are filled in (the connection may still fail).
    var gitHubIsConfigured: Bool { gitHubRepositoryRef != nil && !gitHubToken.isEmpty }

    /// Configured and the last check succeeded with write access.
    var gitHubIsReady: Bool {
        if case .connected(let info, _) = gitHubStatus { return info.canWrite }
        return false
    }

    var gitHubBranchInUse: String? {
        if case .connected(_, let branch) = gitHubStatus { return branch }
        return nil
    }

    func makeGitHubSync() -> GitHubSync? {
        guard let repo = gitHubRepositoryRef, !gitHubToken.isEmpty else { return nil }
        return GitHubSync(client: GitHubClient(token: gitHubToken),
                          settings: GitHubSettings(repository: repo, branch: gitHubBranch, folder: gitHubFolder))
    }

    /// Shows the repository as its full address (accepts owner/name, URLs, git remotes).
    func normalizeGitHubRepository() {
        if let repo = GitHubRepository(string: gitHubRepository), gitHubRepository != repo.webURL.absoluteString {
            gitHubRepository = repo.webURL.absoluteString
        }
    }

    /// Stores the token from "Sign in with GitHub" and picks a repository if there's an obvious one.
    func finishGitHubSignIn(_ token: GitHubUserToken) async {
        guard GitHubToken.save(token.accessToken) else {
            presentedError = FCError(.fileError, title: "The sign-in couldn't be saved", message: "The Keychain refused to store it.")
            return
        }
        gitHubToken = token.accessToken
        gitHubSignedInWithApp = true
        let client = GitHubClient(token: token.accessToken)
        gitHubLogin = (try? await client.currentUser()) ?? ""
        await refreshGitHubAccessibleRepositories()
        log.info("Signed in to GitHub as \(gitHubLogin)")
        checkGitHub()
    }

    /// Reloads which repositories the sign-in may use; fills in the repository when it's the only one.
    func refreshGitHubAccessibleRepositories() async {
        guard gitHubSignedInWithApp, !gitHubToken.isEmpty else { gitHubAccessibleRepositories = []; return }
        let repos = (try? await GitHubClient(token: gitHubToken).accessibleRepositories()) ?? []
        gitHubAccessibleRepositories = repos
        // Only fill in an empty field; never replace a repository the user chose.
        if repos.count == 1, gitHubRepositoryRef == nil {
            gitHubRepository = repos[0].webURL.absoluteString
        }
    }

    func gitHubAppCanUse(_ repo: GitHubRepository) -> Bool {
        gitHubAccessibleRepositories.contains { $0.description.lowercased() == repo.description.lowercased() }
    }

    func signOutOfGitHub() {
        GitHubToken.save("")
        gitHubToken = ""
        gitHubLogin = ""
        gitHubSignedInWithApp = false
        gitHubAccessibleRepositories = []
        checkGitHub()
    }

    func setGitHubToken(_ token: String) {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !GitHubToken.save(token) {
            presentedError = FCError(.fileError, title: "The token couldn't be saved", message: "The Keychain refused to store the GitHub token.")
            return
        }
        gitHubToken = token
        gitHubSignedInWithApp = false
        gitHubAccessibleRepositories = []
        if token.isEmpty { gitHubLogin = "" }
        checkGitHub()
    }

    /// Re-checks after the repository, branch or folder changed (debounced while typing).
    func gitHubSettingsChanged() {
        gitHubSettingsTask?.cancel()
        gitHubSettingsTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            checkGitHub()
        }
    }

    /// Checks the repository and token, then loads which snapshots are already uploaded.
    func checkGitHub() {
        guard let sync = makeGitHubSync() else {
            gitHubStatus = .notConfigured
            gitHubRemoteNames = []
            return
        }
        gitHubStatus = .checking
        Task {
            if gitHubSignedInWithApp { await refreshGitHubAccessibleRepositories() }
            // GitHub reports the *user's* permission on the repository; with the app, access also needs the app installed there.
            if gitHubSignedInWithApp, !gitHubAppCanUse(sync.repository) {
                gitHubStatus = .needsAccess(sync.repository)
                gitHubRemoteNames = []
                return
            }
            do {
                let info = try await sync.client.repositoryInfo(sync.repository)
                let branch = gitHubBranch.trimmingCharacters(in: .whitespaces).isEmpty ? info.defaultBranch : gitHubBranch
                gitHubStatus = .connected(info, branch: branch)
                await refreshGitHubRemote(sync)
            } catch {
                gitHubStatus = .failed(FCError.gitHub(error))
                gitHubRemoteNames = []
            }
        }
    }

    private func refreshGitHubRemote(_ sync: GitHubSync) async {
        if let remote = try? await sync.listRemoteSnapshots() {
            gitHubRemoteNames = Set(remote.map(\.baseName))
        }
    }

    func isOnGitHub(_ snapshot: Snapshot) -> Bool { gitHubRemoteNames.contains(snapshot.baseName) }

    func gitHubURL(for snapshot: Snapshot) -> URL? {
        guard let sync = makeGitHubSync(), let branch = gitHubBranchInUse else { return nil }
        return sync.webURL(for: snapshot, branch: branch)
    }

    /// Not in simulation mode: simulated backups are test data and don't belong in the user's repository.
    var canUploadToGitHub: Bool { gitHubIsReady && !simulationEnabled }

    /// Uploads snapshots one after another (each is one commit).
    func uploadToGitHub(_ items: [Snapshot]) {
        guard let sync = makeGitHubSync() else { return }
        let items = items.filter { gitHubUploads[$0.id] != .uploading }
        for item in items { gitHubUploads[item.id] = .uploading }
        Task {
            for item in items {
                // Snapshots from older versions get their permanent ID first, so later renames can be matched.
                let snapshot = (try? await store?.ensureID(item)) ?? item
                if snapshot.id != item.id { gitHubUploads[item.id] = nil; gitHubUploads[snapshot.id] = .uploading }
                do {
                    // Only the board's newest snapshot may replace latest-settings/<BOARD>.diff.txt.
                    let board = GitHubSync.boardFolder(for: snapshot.sidecar)
                    let newer = snapshots.contains {
                        GitHubSync.boardFolder(for: $0.sidecar) == board && $0.sidecar.createdAt > snapshot.sidecar.createdAt
                    }
                    let result = try await sync.upload(snapshot, updateLatest: !newer)
                    gitHubUploads[snapshot.id] = nil
                    gitHubRemoteNames.insert(snapshot.baseName)
                    switch result {
                    case .committed(let sha): log.info("Uploaded \(snapshot.baseName) to \(sync.repository) (commit \(sha.prefix(7)))")
                    case .unchanged: log.info("\(snapshot.baseName) is already on GitHub, nothing changed")
                    }
                } catch {
                    let fc = FCError.gitHub(error)
                    gitHubUploads[snapshot.id] = .failed(fc)
                    log.append(LogEntry(category: .app, level: .error, message: "GitHub upload of \(snapshot.baseName) failed: \(fc.message)"))
                    presentedError = fc
                }
            }
        }
    }

    func openOnGitHub(_ snapshot: Snapshot) {
        if let url = gitHubURL(for: snapshot) { NSWorkspace.shared.open(url) }
    }

    /// Imports snapshots from the repository into the library (into the "From GitHub" folder).
    func importFromGitHub(_ remote: [RemoteSnapshot], sync: GitHubSync) async -> Int {
        guard let store else { return 0 }
        var imported: [URL] = []
        for item in remote {
            do {
                let snapshot = try await sync.download(item, into: store, group: Self.gitHubImportFolder)
                imported.append(snapshot.id)
                log.info("Imported \(item.baseName) from GitHub")
            } catch {
                presentedError = FCError.gitHub(error)
                break
            }
        }
        reloadLibrary()
        if !imported.isEmpty { selection = Set(imported) }
        return imported.count
    }

    static let gitHubImportFolder = "From GitHub"

    /// Whether a snapshot with this name is already in the library.
    func isInLibrary(_ remote: RemoteSnapshot) -> Bool {
        snapshots.contains { $0.baseName == remote.baseName || ($0.sidecar.sha256 != nil && $0.sidecar.sha256 == remote.sidecar?.sha256
                                                                 && $0.sidecar.createdAt == remote.sidecar?.createdAt) }
    }
}
