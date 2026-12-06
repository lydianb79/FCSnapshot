import Foundation

/// The GitHub App users sign in to. Its client ID is public; every user signs in with their own account
/// and chooses which repositories the app may use.
public enum FCSnapshotGitHubApp {
    public static let clientID = "Iv23liauqPus5e0HhDpJ"
    public static let slug = "fc-snapshot-by-rock-fpv"
    /// Where a user picks the repositories FC Snapshot may use.
    public static let installURL = URL(string: "https://github.com/apps/\(slug)/installations/new")!
}

/// A code the user enters on github.com to sign in.
public struct GitHubDeviceCode: Sendable, Equatable {
    public var deviceCode: String
    public var userCode: String
    public var verificationURL: URL
    public var expiresAt: Date
    public var interval: Int
}

public struct GitHubUserToken: Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
}

/// GitHub's device flow: the app shows a code, the user signs in on github.com (with their own password)
/// and approves; the app then receives a token. No password ever goes through the app.
public struct GitHubDeviceFlow: Sendable {
    let clientID: String
    let session: URLSession
    let base: URL

    public init(clientID: String = FCSnapshotGitHubApp.clientID, session: URLSession = .shared,
                base: URL = URL(string: "https://github.com/")!) {
        self.clientID = clientID
        self.session = session
        self.base = base
    }

    public func requestCode() async throws -> GitHubDeviceCode {
        struct Response: Decodable {
            var device_code: String?; var user_code: String?; var verification_uri: String?
            var expires_in: Int?; var interval: Int?; var error: String?; var error_description: String?
        }
        let r: Response = try await post("login/device/code", ["client_id": clientID])
        guard let device = r.device_code, let user = r.user_code, let uri = r.verification_uri.flatMap(URL.init(string:)) else {
            throw Self.error(r.error, r.error_description)
        }
        return GitHubDeviceCode(deviceCode: device, userCode: user, verificationURL: uri,
                                expiresAt: Date().addingTimeInterval(TimeInterval(r.expires_in ?? 900)), interval: max(r.interval ?? 5, 1))
    }

    /// Polls until the user approved (or declined, or the code expired). Cancel the task to stop waiting.
    public func waitForToken(_ code: GitHubDeviceCode, pollInterval: Duration? = nil) async throws -> GitHubUserToken {
        struct Response: Decodable {
            var access_token: String?; var refresh_token: String?; var expires_in: Int?
            var error: String?; var error_description: String?; var interval: Int?
        }
        var interval = pollInterval ?? .seconds(code.interval)
        while true {
            try await Task.sleep(for: interval)
            let r: Response = try await post("login/oauth/access_token", [
                "client_id": clientID, "device_code": code.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
            if let token = r.access_token {
                return GitHubUserToken(accessToken: token, refreshToken: r.refresh_token,
                                       expiresAt: r.expires_in.map { Date().addingTimeInterval(TimeInterval($0)) })
            }
            switch r.error {
            case "authorization_pending": continue
            case "slow_down": interval = .seconds(r.interval ?? (code.interval + 5)); continue
            default: throw Self.error(r.error, r.error_description)
            }
        }
    }

    static func error(_ code: String?, _ description: String?) -> FCError {
        switch code {
        case "expired_token":
            return FCError(.timeout, title: "The sign-in code expired", message: "The code wasn't entered on GitHub in time.",
                           recovery: "Click Sign in with GitHub again.")
        case "access_denied":
            return FCError(.cancelled, title: "Sign-in cancelled", message: "GitHub says the request was declined.")
        case "device_flow_disabled":
            return FCError(.network, title: "GitHub sign-in is switched off",
                           message: "The FC Snapshot GitHub App doesn't have “Enable Device Flow” turned on.",
                           recovery: "Use an access token instead, or ask the app's owner to enable Device Flow.")
        default:
            return FCError(.network, title: "GitHub sign-in failed", message: description ?? code ?? "GitHub sent an unexpected answer.")
        }
    }

    private func post<T: Decodable>(_ path: String, _ form: [String: String]) async throws -> T {
        var request = URLRequest(url: URL(string: path, relativeTo: base)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("FC-Snapshot", forHTTPHeaderField: "User-Agent")
        var c = URLComponents()
        c.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((c.percentEncodedQuery ?? "").utf8)
        let data: Data
        do {
            (data, _) = try await session.data(for: request)
        } catch {
            throw FCError(.network, title: "GitHub isn't reachable", message: error.localizedDescription,
                          recovery: "Check the internet connection and try again.")
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw FCError(.network, title: "GitHub sign-in failed", message: "GitHub sent an unexpected answer.",
                          details: String(data: data.prefix(1000), encoding: .utf8))
        }
    }
}

extension GitHubClient {
    /// The signed-in user's login name.
    public func currentUser() async throws -> String {
        struct User: Decodable { var login: String }
        let user: User = try await get("user")
        return user.login
    }

    /// Repositories this token may use (for a GitHub App sign-in: the ones the user granted the app).
    public func accessibleRepositories() async throws -> [GitHubRepository] {
        struct Installations: Decodable { struct Item: Decodable { var id: Int }; var installations: [Item] }
        struct Repos: Decodable { struct Repo: Decodable { var full_name: String }; var repositories: [Repo] }
        let installations: Installations = try await get("user/installations?per_page=100")
        var result: [GitHubRepository] = []
        for installation in installations.installations {
            let repos: Repos = try await get("user/installations/\(installation.id)/repositories?per_page=100")
            result += repos.repositories.compactMap { GitHubRepository(string: $0.full_name) }
        }
        return result.sorted { $0.description.lowercased() < $1.description.lowercased() }
    }
}
