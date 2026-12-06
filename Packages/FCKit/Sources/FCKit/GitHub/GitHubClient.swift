import Foundation

/// `owner/name` of a GitHub repository.
public struct GitHubRepository: Sendable, Hashable, CustomStringConvertible {
    public var owner: String
    public var name: String

    public init(owner: String, name: String) {
        self.owner = owner
        self.name = name
    }

    /// Accepts `owner/name`, `github.com/owner/name` or a full https/git URL.
    public init?(string: String) {
        var text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "git@github.com:", "github.com/", "www.github.com/"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if text.lowercased().hasPrefix("github.com/") { text = String(text.dropFirst("github.com/".count)) }
        if text.hasSuffix(".git") { text = String(text.dropLast(4)) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let owner = String(parts[0]), name = String(parts[1])
        guard owner.unicodeScalars.allSatisfy(allowed.contains), name.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        self.init(owner: owner, name: name)
    }

    public var description: String { "\(owner)/\(name)" }
    public var webURL: URL { URL(string: "https://github.com/\(owner)/\(name)")! }
}

/// What the token can see of the repository.
public struct GitHubRepositoryInfo: Sendable, Equatable {
    public var fullName: String
    public var isPrivate: Bool
    public var defaultBranch: String
    public var canWrite: Bool
}

/// A file in the repository tree.
public struct GitHubTreeFile: Sendable, Hashable {
    public var path: String
    public var sha: String
    public var size: Int
}

public enum GitHubCommitResult: Sendable, Equatable {
    case committed(sha: String)
    /// Every file was already there with the same content.
    case unchanged
}

/// Minimal GitHub REST client (contents and Git data APIs) for backing up snapshots.
public struct GitHubClient: Sendable {
    public static let apiBase = URL(string: "https://api.github.com")!
    /// GitHub's limit for a single file pushed through the API.
    public static let maxFileSize = 100 * 1024 * 1024

    let token: String
    let session: URLSession
    let base: URL

    public init(token: String, session: URLSession = .shared, base: URL = GitHubClient.apiBase) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
        self.base = base
    }

    // MARK: Repository

    public func repositoryInfo(_ repo: GitHubRepository) async throws -> GitHubRepositoryInfo {
        struct Response: Decodable {
            struct Permissions: Decodable { var push: Bool? }
            var full_name: String
            var `private`: Bool
            var default_branch: String?
            var permissions: Permissions?
        }
        let r: Response = try await get("repos/\(repo)", context: repo)
        return GitHubRepositoryInfo(fullName: r.full_name, isPrivate: r.private, defaultBranch: r.default_branch ?? "main",
                                    canWrite: r.permissions?.push ?? false)
    }

    /// The commit a branch points to, or nil if the branch (or the whole repository) doesn't exist yet.
    public func headCommit(_ repo: GitHubRepository, branch: String) async throws -> String? {
        struct Ref: Decodable { struct Object: Decodable { var sha: String }; var object: Object }
        do {
            let ref: Ref = try await get("repos/\(repo)/git/ref/heads/\(branch)", context: repo)
            return ref.object.sha
        } catch let error as GitHubHTTPError where error.status == 404 || error.status == 409 {
            return nil  // 409: "Git Repository is empty."
        }
    }

    /// All files on a branch (empty if the branch doesn't exist yet).
    public func listFiles(_ repo: GitHubRepository, branch: String) async throws -> [GitHubTreeFile] {
        guard let head = try await headCommit(repo, branch: branch) else { return [] }
        struct Tree: Decodable {
            struct Entry: Decodable { var path: String; var type: String; var sha: String; var size: Int? }
            var tree: [Entry]
            var truncated: Bool?
        }
        let tree: Tree = try await get("repos/\(repo)/git/trees/\(head)?recursive=1", context: repo)
        return tree.tree.filter { $0.type == "blob" }.map { GitHubTreeFile(path: $0.path, sha: $0.sha, size: $0.size ?? 0) }
    }

    /// Downloads a file's content by its blob SHA.
    public func blob(_ repo: GitHubRepository, sha: String) async throws -> Data {
        struct Blob: Decodable { var content: String; var encoding: String }
        let blob: Blob = try await get("repos/\(repo)/git/blobs/\(sha)", context: repo)
        guard blob.encoding == "base64",
              let data = Data(base64Encoded: blob.content, options: .ignoreUnknownCharacters) else {
            throw FCError(.network, title: "GitHub sent an unexpected file", message: "A file couldn't be decoded (\(blob.encoding)).")
        }
        return data
    }

    // MARK: Committing

    /// Writes `files` (repository path → content) to `branch` as a single commit.
    /// Creates the first commit of an empty repository and the branch if needed.
    /// Commit author: the account's GitHub "noreply" address, so no private email ends up in a (public) repository.
    public struct Author: Sendable, Equatable {
        public var name: String
        public var email: String
        public init(name: String, email: String) { self.name = name; self.email = email }
        var json: [String: String] { ["name": name, "email": email] }
    }

    /// The signed-in account as a commit author with its private "noreply" address.
    public func noreplyAuthor() async throws -> Author {
        struct User: Decodable { var login: String; var id: Int }
        let user: User = try await get("user")
        return Author(name: user.login, email: "\(user.id)+\(user.login)@users.noreply.github.com")
    }

    public func commit(_ repo: GitHubRepository, branch: String, files: [String: Data], deleting: [String] = [],
                       message: String, author: Author? = nil) async throws -> GitHubCommitResult {
        if let tooBig = files.first(where: { $0.value.count > Self.maxFileSize }) {
            throw FCError(.fileError, title: "File too large for GitHub",
                          message: "\((tooBig.key as NSString).lastPathComponent) is \(ByteCountFormatter.string(fromByteCount: Int64(tooBig.value.count), countStyle: .file)). GitHub accepts files up to 100 MB.")
        }
        var parent = try await headCommit(repo, branch: branch)
        if parent == nil, try await isEmpty(repo) {
            // The Git data API doesn't work on an empty repository: create the first commit through the contents API.
            parent = try await initialize(repo, branch: branch, author: author)
        }

        var baseTree: String?
        if let parent {
            struct Commit: Decodable { struct Tree: Decodable { var sha: String }; var tree: Tree }
            let commit: Commit = try await get("repos/\(repo)/git/commits/\(parent)", context: repo)
            baseTree = commit.tree.sha
        }

        struct Created: Decodable { var sha: String }
        var entries: [[String: String]] = []
        for (path, data) in files.sorted(by: { $0.key < $1.key }) {
            let blob: Created = try await send("POST", "repos/\(repo)/git/blobs",
                                               body: ["content": data.base64EncodedString(), "encoding": "base64"], context: repo)
            entries.append(["path": path, "mode": "100644", "type": "blob", "sha": blob.sha])
        }
        var treeEntries: [[String: Any]] = entries
        if baseTree != nil {
            // A null SHA removes the file from the new tree.
            for path in deleting.sorted() where files[path] == nil {
                treeEntries.append(["path": path, "mode": "100644", "type": "blob", "sha": NSNull()])
            }
        }
        var treeBody: [String: Any] = ["tree": treeEntries]
        if let baseTree { treeBody["base_tree"] = baseTree }
        let tree: Created = try await send("POST", "repos/\(repo)/git/trees", body: treeBody, context: repo)
        if tree.sha == baseTree { return .unchanged }

        var commitBody: [String: Any] = ["message": message, "tree": tree.sha]
        if let author { commitBody["author"] = author.json; commitBody["committer"] = author.json }
        commitBody["parents"] = parent.map { [$0] } ?? []
        let commit: Created = try await send("POST", "repos/\(repo)/git/commits", body: commitBody, context: repo)

        if parent != nil {
            let _: Ignored = try await send("PATCH", "repos/\(repo)/git/refs/heads/\(branch)", body: ["sha": commit.sha, "force": false], context: repo)
        } else {
            let _: Ignored = try await send("POST", "repos/\(repo)/git/refs", body: ["ref": "refs/heads/\(branch)", "sha": commit.sha], context: repo)
        }
        return .committed(sha: commit.sha)
    }

    private func isEmpty(_ repo: GitHubRepository) async throws -> Bool {
        do {
            let _: [Ignored] = try await get("repos/\(repo)/commits?per_page=1", context: repo)
            return false
        } catch let error as GitHubHTTPError where error.status == 409 {
            return true
        }
    }

    /// Creates a README as the repository's first commit on `branch`; returns that commit.
    private func initialize(_ repo: GitHubRepository, branch: String, author: Author?) async throws -> String {
        struct Response: Decodable { struct Commit: Decodable { var sha: String }; var commit: Commit }
        let readme = """
        # Flight controller backups

        Snapshots of Betaflight and INAV flight controllers, uploaded by [FC Snapshot](https://github.com/lydianb79/FCSnapshot).
        Each folder holds the flash image (`.bin`), the CLI `diff all` and `dump all`, and the snapshot's details (`.json`).

        """
        var body: [String: Any] = ["message": "Set up FC Snapshot backups",
                                   "content": Data(readme.utf8).base64EncodedString(), "branch": branch]
        if let author { body["author"] = author.json; body["committer"] = author.json }
        let response: Response = try await send("PUT", "repos/\(repo)/contents/README.md", body: body, context: repo)
        return response.commit.sha
    }

    // MARK: HTTP

    private struct Ignored: Decodable {}

    func get<T: Decodable>(_ path: String, context: GitHubRepository? = nil) async throws -> T {
        try await send("GET", path, body: nil as [String: Any]?, context: context)
    }

    func send<T: Decodable>(_ method: String, _ path: String, body: [String: Any]?, context: GitHubRepository?) async throws -> T {
        guard let url = URL(string: path, relativeTo: base) else {
            throw FCError(.network, title: "GitHub request failed", message: "Invalid request path \(path).")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 120
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("FC-Snapshot", forHTTPHeaderField: "User-Agent")
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw FCError(.network, title: "GitHub isn't reachable",
                          message: "The request to GitHub failed: \(error.localizedDescription)",
                          recovery: "Check the internet connection and try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw GitHubHTTPError(status: status, body: data, repository: context,
                                  rateLimited: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0")
        }
        if T.self == Ignored.self { return Ignored() as! T }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw FCError(.network, title: "GitHub sent an unexpected answer",
                          message: "The answer to \(method) \(path) couldn't be read.",
                          details: String(data: data.prefix(2000), encoding: .utf8))
        }
    }
}

/// A non-2xx answer from GitHub, turned into a plain-language `FCError` by `userError`.
public struct GitHubHTTPError: Error, Sendable {
    public var status: Int
    public var body: Data
    public var repository: GitHubRepository?
    public var rateLimited: Bool

    public var gitHubMessage: String {
        struct Body: Decodable { var message: String? }
        return (try? JSONDecoder().decode(Body.self, from: body))?.message ?? ""
    }

    public var userError: FCError {
        let details = "HTTP \(status): \(gitHubMessage)"
        let repo = repository?.description ?? "the repository"
        switch status {
        case 401:
            return FCError(.permissionDenied, title: "GitHub didn't accept the sign-in",
                           message: "The sign-in or access token is wrong, expired or was revoked.",
                           recovery: "Sign in with GitHub again in Settings ▸ GitHub.", details: details)
        case 403 where rateLimited:
            return FCError(.network, title: "GitHub rate limit reached",
                           message: "Too many requests to GitHub in a short time.", recovery: "Wait a few minutes and try again.", details: details)
        case 403:
            return FCError(.permissionDenied, title: "No write access to \(repo)",
                           message: "GitHub refused the change. FC Snapshot needs “Contents: Read and write” for this repository.",
                           recovery: "Signed in with GitHub: give FC Snapshot access to the repository on GitHub. Using a token: edit it on GitHub and grant that permission.", details: details)
        case 404:
            return FCError(.network, title: "Repository not found",
                           message: "\(repo) doesn't exist, or FC Snapshot has no access to it.",
                           recovery: "Check the address. Signed in with GitHub: give FC Snapshot access to this repository. Using a token: make sure the token includes it.", details: details)
        default:
            return FCError(.network, title: "GitHub request failed",
                           message: gitHubMessage.isEmpty ? "GitHub answered with HTTP \(status)." : gitHubMessage, details: details)
        }
    }
}

extension FCError {
    /// Wraps any error, turning GitHub HTTP errors into plain-language ones.
    public static func gitHub(_ error: any Error) -> FCError {
        if let http = error as? GitHubHTTPError { return http.userError }
        return wrap(error)
    }
}
