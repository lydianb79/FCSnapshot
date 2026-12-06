import Foundation
import Synchronization
import Testing
@testable import FCKit

/// An in-memory GitHub repository behind the REST endpoints `GitHubClient` uses.
final class FakeGitHub: Sendable {
    struct State {
        var blobs: [String: Data] = [:]
        var trees: [String: [String: String]] = [:]       // tree sha → path → blob sha
        var commits: [String: (tree: String, parents: [String], message: String)] = [:]
        var authorEmails: [String] = []
        var refs: [String: String] = [:]                   // branch → commit sha
        var isPrivate = false
        var canWrite = true
        var token = "good-token"
        var requests: [String] = []
        var pendingPolls = 2
        var deviceFlowEnabled = true
        var installedRepos = ["pilot/FlightControllerDumps"]
    }

    let state = Mutex(State())
    let host = "fake-\(UUID().uuidString.lowercased()).test"
    var base: URL { URL(string: "https://\(host)/")! }

    nonisolated(unsafe) static var servers: [String: FakeGitHub] = [:]
    static let lock = NSLock()

    init() {
        Self.lock.withLock { Self.servers[host] = self }
    }

    func client(token: String = "good-token") -> GitHubClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeGitHubProtocol.self]
        return GitHubClient(token: token, session: URLSession(configuration: config), base: base)
    }

    var commitCount: Int { state.withLock { $0.commits.count } }
    func file(_ path: String, branch: String = "main") -> Data? {
        state.withLock { s in
            guard let head = s.refs[branch], let tree = s.commits[head]?.tree, let blob = s.trees[tree]?[path] else { return nil }
            return s.blobs[blob]
        }
    }

    private static func hash(_ data: Data) -> String { String(FlashImage.sha256(of: data).prefix(40)) }

    func handle(_ request: URLRequest) -> (Int, Any) {
        let url = request.url!
        let path = url.path.split(separator: "/").map(String.init)   // repos owner name …
        let method = request.httpMethod ?? "GET"
        let body = request.httpBody ?? request.httpBodyStream.map { stream -> Data in
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            return data
        } ?? Data()
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]

        return state.withLock { s -> (Int, Any) in
            s.requests.append("\(method) \(url.path)")
            let form = Dictionary(uniqueKeysWithValues: (URLComponents(string: "?" + (String(data: body, encoding: .utf8) ?? ""))?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") })
            if url.path == "/login/device/code" {
                guard form["client_id"] == "test-client" else { return (200, ["error": "incorrect_client_credentials"]) }
                guard s.deviceFlowEnabled else { return (200, ["error": "device_flow_disabled"]) }
                return (200, ["device_code": "dev-123", "user_code": "ABCD-1234", "verification_uri": "https://github.com/login/device",
                              "expires_in": 900, "interval": 5])
            }
            if url.path == "/login/oauth/access_token" {
                guard form["device_code"] == "dev-123",
                      form["grant_type"] == "urn:ietf:params:oauth:grant-type:device_code" else { return (200, ["error": "bad_verification_code"]) }
                if s.pendingPolls > 0 { s.pendingPolls -= 1; return (200, ["error": "authorization_pending"]) }
                return (200, ["access_token": s.token, "token_type": "bearer", "scope": ""])
            }
            guard request.value(forHTTPHeaderField: "Authorization") == "Bearer \(s.token)" else {
                return (401, ["message": "Bad credentials"])
            }
            if url.path == "/user" { return (200, ["login": "pilot", "id": 4242]) }
            if url.path == "/user/installations" { return (200, ["installations": [["id": 7]]]) }
            if url.path == "/user/installations/7/repositories" {
                return (200, ["repositories": s.installedRepos.map { ["full_name": $0] }])
            }
            guard path.count >= 3, path[0] == "repos" else { return (404, ["message": "Not Found"]) }
            let rest = Array(path.dropFirst(3))
            let empty = s.commits.isEmpty
            let writes = method != "GET"
            if writes && !s.canWrite { return (403, ["message": "Resource not accessible by personal access token"]) }

            switch (method, rest.first, rest.dropFirst().first) {
            case ("GET", nil, _):
                return (200, ["full_name": "\(path[1])/\(path[2])", "private": s.isPrivate, "default_branch": "main",
                              "permissions": ["push": s.canWrite]])
            case ("GET", "commits", _):
                return empty ? (409, ["message": "Git Repository is empty."]) : (200, [[String: Any]()])
            case ("PUT", "contents", _):
                let filePath = rest.dropFirst().joined(separator: "/")
                guard empty else { return (422, ["message": "unexpected"]) }
                let data = Data(base64Encoded: json["content"] as! String)!
                let blob = Self.hash(data); s.blobs[blob] = data
                let tree = Self.hash(Data("tree:\(filePath)=\(blob)".utf8)); s.trees[tree] = [filePath: blob]
                let commit = UUID().uuidString.lowercased(); s.commits[commit] = (tree, [], json["message"] as? String ?? "")
                s.authorEmails.append((json["author"] as? [String: String])?["email"] ?? "PRIVATE")
                s.refs[json["branch"] as? String ?? "main"] = commit
                return (201, ["commit": ["sha": commit]])
            case ("GET", "git", "ref"):
                if empty { return (409, ["message": "Git Repository is empty."]) }
                let branch = rest.dropFirst(3).joined(separator: "/")
                guard let sha = s.refs[branch] else { return (404, ["message": "Not Found"]) }
                return (200, ["object": ["sha": sha]])
            case ("GET", "git", "commits"):
                guard let c = s.commits[rest[2]] else { return (404, ["message": "Not Found"]) }
                return (200, ["tree": ["sha": c.tree]])
            case ("POST", "git", "blobs"):
                if empty { return (409, ["message": "Git Repository is empty."]) }
                let data = Data(base64Encoded: json["content"] as! String)!
                let sha = Self.hash(data); s.blobs[sha] = data
                return (201, ["sha": sha])
            case ("GET", "git", "blobs"):
                guard let data = s.blobs[rest[2]] else { return (404, ["message": "Not Found"]) }
                return (200, ["content": data.base64EncodedString(options: .lineLength76Characters), "encoding": "base64"])
            case ("POST", "git", "trees"):
                var map = (json["base_tree"] as? String).flatMap { s.trees[$0] } ?? [:]
                for entry in json["tree"] as! [[String: Any]] { map[entry["path"] as! String] = entry["sha"] as? String }  // null removes
                let sha = Self.hash(Data(map.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n").utf8))
                s.trees[sha] = map
                return (201, ["sha": sha])
            case ("GET", "git", "trees"):
                let treeish = s.commits[rest[2]]?.tree ?? rest[2]   // GitHub accepts a commit SHA here too
                guard let map = s.trees[treeish] else { return (404, ["message": "Not Found"]) }
                return (200, ["tree": map.map { ["path": $0.key, "type": "blob", "sha": $0.value, "size": s.blobs[$0.value]?.count ?? 0] },
                              "truncated": false])
            case ("POST", "git", "commits"):
                let sha = UUID().uuidString.lowercased()
                s.commits[sha] = (json["tree"] as! String, json["parents"] as? [String] ?? [], json["message"] as? String ?? "")
                s.authorEmails.append((json["author"] as? [String: String])?["email"] ?? "PRIVATE")
                return (201, ["sha": sha])
            case ("PATCH", "git", "refs"):
                let branch = rest.dropFirst(3).joined(separator: "/")
                guard s.refs[branch] != nil else { return (422, ["message": "Reference does not exist"]) }
                s.refs[branch] = json["sha"] as? String
                return (200, ["object": ["sha": json["sha"] as! String]])
            case ("POST", "git", "refs"):
                let ref = (json["ref"] as! String).replacingOccurrences(of: "refs/heads/", with: "")
                guard s.refs[ref] == nil else { return (422, ["message": "Reference already exists"]) }
                s.refs[ref] = json["sha"] as? String
                return (201, ["ref": json["ref"] as! String])
            default:
                return (404, ["message": "Not Found: \(method) \(url.path)"])
            }
        }
    }
}

final class FakeGitHubProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let server = FakeGitHub.lock.withLock { FakeGitHub.servers[request.url!.host!] }!
        let (status, body) = server.handle(request)
        let data = try! JSONSerialization.data(withJSONObject: body)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("GitHub backup")
struct GitHubTests {
    let repo = GitHubRepository(owner: "pilot", name: "FlightControllerDumps")

    func makeLibrary() async throws -> (SnapshotStore, Snapshot) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-gh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = SnapshotStore(root: dir, timeZone: utc)
        let image = FileManager.default.temporaryDirectory.appending(path: "img-\(UUID().uuidString).bin")
        let bytes = Data((0..<4096).map { UInt8($0 % 251) })
        try bytes.write(to: image)
        var sidecar = sampleSidecar()
        sidecar.sha256 = FlashImage.sha256(of: bytes)
        let snapshot = try await store.save(SnapshotDraft(sidecar: sidecar, imageFile: image, diff: "# diff all\nset a = 1\n", dump: "# dump\n"))
        return (store, snapshot)
    }

    @Test func parsesRepositoryNames() {
        #expect(GitHubRepository(string: "pilot/FlightControllerDumps")?.description == "pilot/FlightControllerDumps")
        #expect(GitHubRepository(string: "https://github.com/pilot/FlightControllerDumps.git")?.description == "pilot/FlightControllerDumps")
        #expect(GitHubRepository(string: "github.com/pilot/FlightControllerDumps/tree/main")?.description == "pilot/FlightControllerDumps")
        #expect(GitHubRepository(string: "git@github.com:pilot/FlightControllerDumps.git")?.description == "pilot/FlightControllerDumps")
        #expect(GitHubRepository(string: "FlightControllerDumps") == nil)
        #expect(GitHubRepository(string: "a b/c") == nil)
    }

    @Test func firstUploadInitialisesEmptyRepoAndCommitsOnce() async throws {
        let server = FakeGitHub()
        let (_, snapshot) = try await makeLibrary()
        let sync = GitHubSync(client: server.client(), settings: GitHubSettings(repository: repo))

        let result = try await sync.upload(snapshot, updateLatest: true)
        guard case .committed = result else { Issue.record("expected a commit, got \(result)"); return }
        #expect(server.commitCount == 2)  // README + the backup
        let folder = GitHubSync.folderName(for: snapshot)
        #expect(server.file("\(folder)/\(snapshot.baseName).bin") == (try Data(contentsOf: snapshot.url(.image))))
        #expect(server.file("\(folder)/\(snapshot.baseName).json") != nil)
        #expect(server.file("latest-settings/SPEEDYBEEF405V4.diff.txt") == Data("# diff all\nset a = 1\n".utf8))
        #expect(server.file("README.md") != nil)
        // No commit may fall back to the account's private email address.
        #expect(server.state.withLock { $0.authorEmails } == ["4242+pilot@users.noreply.github.com", "4242+pilot@users.noreply.github.com"])

        // Uploading the same snapshot again changes nothing.
        #expect(try await sync.upload(snapshot, updateLatest: true) == .unchanged)
        #expect(server.commitCount == 2)
    }

    @Test func folderAndBranchSettings() async throws {
        let server = FakeGitHub()
        let (_, snapshot) = try await makeLibrary()
        let sync = GitHubSync(client: server.client(), settings: GitHubSettings(repository: repo, branch: "backups", folder: "/quads/"))
        _ = try await sync.upload(snapshot, updateLatest: false)
        #expect(server.file("quads/\(GitHubSync.folderName(for: snapshot))/\(snapshot.baseName).diff.txt", branch: "backups") != nil)
        #expect(server.file("quads/latest-settings/SPEEDYBEEF405V4.diff.txt", branch: "backups") == nil)
        #expect(sync.webURL(for: snapshot, branch: "backups").absoluteString
                == "https://github.com/pilot/FlightControllerDumps/tree/backups/quads/\(GitHubSync.folderName(for: snapshot))")
    }

    @Test func listsAndImportsIntoAnotherLibrary() async throws {
        let server = FakeGitHub()
        let (_, snapshot) = try await makeLibrary()
        let sync = GitHubSync(client: server.client(), settings: GitHubSettings(repository: repo))
        _ = try await sync.upload(snapshot, updateLatest: true)

        let remote = try await sync.remoteSnapshots()
        #expect(remote.count == 1)
        let first = try #require(remote.first)
        #expect(first.baseName == snapshot.baseName)
        #expect(first.sidecar?.board == "SPEEDYBEEF405V4")

        let (other, _) = try await makeLibrary()
        let imported = try await sync.download(first, into: other, group: "From GitHub")
        #expect(imported.group == "From GitHub")
        #expect(try Data(contentsOf: imported.url(.image)) == (try Data(contentsOf: snapshot.url(.image))))
        #expect(try Data(contentsOf: imported.diffURL) == (try Data(contentsOf: snapshot.diffURL)))
    }

    @Test func damagedImageIsRejectedOnImport() async throws {
        let server = FakeGitHub()
        let (_, snapshot) = try await makeLibrary()
        let sync = GitHubSync(client: server.client(), settings: GitHubSettings(repository: repo))
        _ = try await sync.upload(snapshot, updateLatest: false)
        // Someone replaces the image on GitHub.
        try Data([9, 9, 9]).write(to: snapshot.url(.image))
        _ = try await sync.upload(snapshot, updateLatest: false)

        let (other, _) = try await makeLibrary()
        let remote = try #require(try await sync.remoteSnapshots().first)
        await #expect(throws: FCError.self) { try await sync.download(remote, into: other, group: nil) }
    }

    @Test func plainLanguageErrors() async throws {
        let server = FakeGitHub()
        let (_, snapshot) = try await makeLibrary()

        let badToken = GitHubSync(client: server.client(token: "wrong"), settings: GitHubSettings(repository: repo))
        do {
            _ = try await badToken.upload(snapshot, updateLatest: false)
            Issue.record("expected an error")
        } catch {
            #expect(FCError.gitHub(error).title == "GitHub didn't accept the sign-in")
        }

        server.state.withLock { $0.canWrite = false }
        let readOnly = GitHubSync(client: server.client(), settings: GitHubSettings(repository: repo))
        #expect(try await server.client().repositoryInfo(repo).canWrite == false)
        do {
            _ = try await readOnly.upload(snapshot, updateLatest: false)
            Issue.record("expected an error")
        } catch {
            #expect(FCError.gitHub(error).title.contains("No write access"))
        }
    }

    @Test func signInWithDeviceCode() async throws {
        let server = FakeGitHub()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeGitHubProtocol.self]
        let flow = GitHubDeviceFlow(clientID: "test-client", session: URLSession(configuration: config), base: server.base)

        let code = try await flow.requestCode()
        #expect(code.userCode == "ABCD-1234")
        #expect(code.verificationURL.absoluteString == "https://github.com/login/device")
        let token = try await flow.waitForToken(code, pollInterval: .milliseconds(10))
        #expect(token.accessToken == "good-token")
        #expect(server.state.withLock { $0.pendingPolls } == 0)

        let client = server.client(token: token.accessToken)
        #expect(try await client.currentUser() == "pilot")
        #expect(try await client.accessibleRepositories().map(\.description) == ["pilot/FlightControllerDumps"])
    }

    @Test func deviceFlowDisabledIsExplained() async throws {
        let server = FakeGitHub()
        server.state.withLock { $0.deviceFlowEnabled = false }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeGitHubProtocol.self]
        let flow = GitHubDeviceFlow(clientID: "test-client", session: URLSession(configuration: config), base: server.base)
        do {
            _ = try await flow.requestCode()
            Issue.record("expected an error")
        } catch let error as FCError {
            #expect(error.title == "GitHub sign-in is switched off")
        }
    }

    @Test func renamedSnapshotReplacesItsEarlierFolder() async throws {
        let server = FakeGitHub()
        let (store, snapshot) = try await makeLibrary()
        let sync = GitHubSync(client: server.client(), settings: GitHubSettings(repository: repo))
        // A second snapshot of the same board in the same minute with another label must survive.
        _ = try await sync.upload(snapshot, updateLatest: true)
        let oldFolder = GitHubSync.folderName(for: snapshot)
        #expect(server.file("\(oldFolder)/\(snapshot.baseName).json") != nil)

        let renamed = try await store.rename(snapshot, label: "after-crash")
        #expect(renamed.baseName != snapshot.baseName)
        guard case .committed = try await sync.upload(renamed, updateLatest: true) else { Issue.record("expected a commit"); return }

        #expect(server.file("\(oldFolder)/\(snapshot.baseName).json") == nil)
        #expect(server.file("\(oldFolder)/\(snapshot.baseName).bin") == nil)
        #expect(server.file("\(GitHubSync.folderName(for: renamed))/\(renamed.baseName).bin") != nil)
        #expect(try await sync.listRemoteSnapshots().map(\.baseName) == [renamed.baseName])
    }

    @Test func differentSnapshotWithSimilarNameIsKept() async throws {
        let server = FakeGitHub()
        let (store, first) = try await makeLibrary()
        let sync = GitHubSync(client: server.client(), settings: GitHubSettings(repository: repo))
        _ = try await sync.upload(first, updateLatest: true)
        // Another backup taken in the same minute (different flash image), saved with its own label.
        let image = FileManager.default.temporaryDirectory.appending(path: "img-\(UUID().uuidString).bin")
        let bytes = Data([7, 7, 7, 7])
        try bytes.write(to: image)
        var sidecar = sampleSidecar(label: "second")
        sidecar.sha256 = FlashImage.sha256(of: bytes)
        let second = try await store.save(SnapshotDraft(sidecar: sidecar, imageFile: image, diff: "# diff\n", dump: "# dump\n"))
        _ = try await sync.upload(second, updateLatest: true)
        #expect(Set(try await sync.listRemoteSnapshots().map(\.baseName)) == [first.baseName, second.baseName])
    }

    @Test func variantsOfOneBoardEachKeepTheirFolder() async throws {
        let server = FakeGitHub()
        let (store, original) = try await makeLibrary()
        let sync = GitHubSync(client: server.client(), settings: GitHubSettings(repository: repo))
        _ = try await sync.upload(original, updateLatest: true)
        // Same flash image and time taken, different label: duplicates and edited copies are variants.
        let duplicate = try await store.duplicate(original)
        let tuned = try await store.saveEditedCopy(of: original, settingsText: "# diff all\nset p_roll = 50\n",
                                                   label: "high-p", notes: "", date: original.sidecar.createdAt)
        #expect(duplicate.sidecar.snapshotID != original.sidecar.snapshotID)
        #expect(tuned.sidecar.snapshotID != original.sidecar.snapshotID)
        _ = try await sync.upload(duplicate, updateLatest: true)
        _ = try await sync.upload(tuned, updateLatest: true)
        // Renaming a variant replaces only that variant's folder.
        let renamedDuplicate = try await store.rename(duplicate, label: "race")
        _ = try await sync.upload(renamedDuplicate, updateLatest: true)
        #expect(Set(try await sync.listRemoteSnapshots().map(\.baseName))
                == [original.baseName, tuned.baseName, renamedDuplicate.baseName])
    }

    @Test func foldersWithoutAnIDAreNeverRemoved() async throws {
        let server = FakeGitHub()
        let (store, snapshot) = try await makeLibrary()
        // A snapshot saved by an older app version has no ID in its details file.
        var legacy = snapshot.sidecar
        legacy.snapshotID = nil
        try legacy.encoded().write(to: snapshot.sidecarURL)
        let old = try #require(try await store.loadAll().first)
        #expect(old.sidecar.snapshotID == nil)
        let sync = GitHubSync(client: server.client(), settings: GitHubSettings(repository: repo))
        _ = try await sync.upload(old, updateLatest: true)

        // The app gives it an ID before uploading the renamed version; the old folder can't be matched, so it stays.
        let renamed = try await store.ensureID(try await store.rename(old, label: "renamed"))
        #expect(renamed.sidecar.snapshotID != nil)
        _ = try await sync.upload(renamed, updateLatest: true)
        #expect(Set(try await sync.listRemoteSnapshots().map(\.baseName)) == [old.baseName, renamed.baseName])
    }

    @Test func folderNamesStartWithBoardAndLabel() async throws {
        let (store, snapshot) = try await makeLibrary()
        // sampleSidecar: SPEEDYBEEF405V4, label "before-filter-test", Betaflight 4.5.1, 2026-12-05 20:58 UTC.
        #expect(GitHubSync.folderName(for: snapshot) == "SPEEDYBEEF405V4_before-filter-test_BTFL-4.5.1_2026-12-05_2058")
        let unlabeled = try await store.rename(snapshot, label: "")
        #expect(GitHubSync.folderName(for: unlabeled) == "SPEEDYBEEF405V4_BTFL-4.5.1_2026-12-05_2058")
    }

    @Test func snapshotsInTheOldBoardFolderLayoutAreStillFound() async throws {
        let server = FakeGitHub()
        let (_, snapshot) = try await makeLibrary()
        let sync = GitHubSync(client: server.client(), settings: GitHubSettings(repository: repo))
        // Upload once, then move the files into the old <BOARD>/<name>/ layout as an earlier version did.
        _ = try await sync.upload(snapshot, updateLatest: false)
        let client = server.client()
        var files: [String: Data] = [:]
        for type in SnapshotNaming.FileType.allCases {
            files["SPEEDYBEEF405V4/\(snapshot.baseName)/\(SnapshotNaming.fileName(snapshot.baseName, type))"] = try Data(contentsOf: snapshot.url(type))
        }
        let newFolder = GitHubSync.folderName(for: snapshot)
        let deleting = SnapshotNaming.FileType.allCases.map { "\(newFolder)/\(SnapshotNaming.fileName(snapshot.baseName, $0))" }
        _ = try await client.commit(repo, branch: "main", files: files, deleting: deleting, message: "old layout")
        #expect(try await sync.listRemoteSnapshots().map(\.folderPath) == ["SPEEDYBEEF405V4/\(snapshot.baseName)"])

        // Uploading again moves it to the new folder (same snapshot ID) and removes the old one.
        _ = try await sync.upload(snapshot, updateLatest: false)
        #expect(try await sync.listRemoteSnapshots().map(\.folderPath) == [newFolder])
    }
}
