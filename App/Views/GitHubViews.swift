import FCKit
import SwiftUI

/// Settings ▸ GitHub.
struct GitHubSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var showSignIn = false
    @State private var showTokenSheet = false

    @State private var showGuide: Bool?

    var body: some View {
        @Bindable var model = model
        Section {
            DisclosureGroup(isExpanded: Binding(get: { showGuide ?? !model.gitHubIsReady }, set: { showGuide = $0 })) {
                GitHubSetupGuide().padding(.top, 6)
            } label: {
                Label("How to back up to your own GitHub repository", systemImage: "questionmark.circle")
            }
            LabeledContent("Account") { account }
            LabeledContent("Repository") {
                HStack(spacing: 6) {
                    TextField("Repository", text: $model.gitHubRepository, prompt: Text("https://github.com/owner/repository"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .onSubmit { model.normalizeGitHubRepository() }
                        .onAppear { model.normalizeGitHubRepository() }
                    if model.gitHubSignedInWithApp {
                        Menu {
                            ForEach(model.gitHubAccessibleRepositories, id: \.self) { repo in
                                Button(repo.description) { model.gitHubRepository = repo.webURL.absoluteString }
                            }
                            if !model.gitHubAccessibleRepositories.isEmpty { Divider() }
                            Link("Choose Repositories on GitHub…", destination: FCSnapshotGitHubApp.installURL)
                            Button("Reload List") { Task { await model.refreshGitHubAccessibleRepositories() } }
                        } label: {
                            Image(systemName: "chevron.up.chevron.down")
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Repositories FC Snapshot may use")
                    }
                }
            }
            TextField("Branch", text: $model.gitHubBranch, prompt: Text("Default branch"))
            TextField("Folder in the repository", text: $model.gitHubFolder, prompt: Text("Top level"))
            LabeledContent("Status") { status }
            Toggle("Upload every new backup automatically", isOn: $model.gitHubAutoUpload)
                .help("Backups of simulated boards (simulation mode) are never uploaded")
        } header: {
            Text("GitHub")
        } footer: {
            Text("Each backup is uploaded as one commit into its own folder, named board first, then label, firmware and time (e.g. BETAFPVMATRIX-3IN1_race_INAV-9.1.0_2026-12-06_0704), so GitHub's file list shows what each one is. “latest-settings/<BOARD>.diff.txt” always holds a board's newest `diff all`; its history on GitHub shows how the settings changed.")
        }
        .sheet(isPresented: $showSignIn) { GitHubSignInSheet() }
        .sheet(isPresented: $showTokenSheet) { GitHubTokenSheet() }
    }

    @ViewBuilder private var account: some View {
        if model.gitHubToken.isEmpty {
            HStack {
                Button("Use Access Token…") { showTokenSheet = true }
                    .buttonStyle(.link)
                    .disabled(model.gitHubRepositoryRef == nil)
                    .help(model.gitHubRepositoryRef == nil ? "Enter the repository first" : "For people who prefer a personal access token")
                Button { showSignIn = true } label: { Label("Sign in with GitHub", systemImage: "person.crop.circle.badge.checkmark") }
                    .buttonStyle(.glassProminent)
            }
        } else if model.gitHubSignedInWithApp {
            HStack {
                Text(model.gitHubLogin.isEmpty ? "Signed in" : "Signed in as \(model.gitHubLogin)").foregroundStyle(.secondary)
                Button("Sign Out") { model.signOutOfGitHub() }
            }
        } else {
            HStack {
                Text("Access token in the Keychain").foregroundStyle(.secondary)
                Button("Replace…") { showTokenSheet = true }
                Button("Remove") { model.setGitHubToken("") }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch model.gitHubStatus {
        case .notConfigured:
            Text(model.gitHubToken.isEmpty ? "Not signed in"
                 : model.gitHubRepositoryRef == nil ? "Choose a repository" : "Not connected").foregroundStyle(.secondary)
        case .checking:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking…").foregroundStyle(.secondary) }
        case .connected(let info, let branch):
            HStack(spacing: 6) {
                Image(systemName: info.canWrite ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(info.canWrite ? Color.themeAccent : .orange)
                Text(info.canWrite
                     ? "Connected (\(info.isPrivate ? "private" : "public"), \(branch))"
                     : "Read-only access")
                    .fixedSize()
                    .help(info.fullName)
                Button("Check Again") { model.checkGitHub() }.buttonStyle(.link)
            }
        case .needsAccess(let repo):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("No access yet").help("FC Snapshot hasn’t been given access to \(repo.description) on GitHub.")
                Link("Give Access…", destination: FCSnapshotGitHubApp.installURL)
                Button("Check Again") { model.checkGitHub() }.buttonStyle(.link)
            }
        case .failed(let error):
            HStack(spacing: 6) {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                Text(error.title).help(error.message + (error.recovery.map { "\n" + $0 } ?? ""))
                if model.gitHubSignedInWithApp {
                    Link("Give Access…", destination: FCSnapshotGitHubApp.installURL)
                }
                Button("Check Again") { model.checkGitHub() }.buttonStyle(.link)
            }
        }
    }
}

/// The setup steps, shown in Settings until GitHub is connected.
struct GitHubSetupGuide: View {
    @Environment(AppModel.self) private var model

    /// github.com/new with a suggested name, private by default.
    private static let newRepositoryURL = URL(string: "https://github.com/new?name=fc-snapshot-backups&visibility=private&description=Flight%20controller%20backups%20from%20FC%20Snapshot")!

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("FC Snapshot uploads your backups to a repository in **your own** GitHub account. Nobody else can write to it, and you decide who can read it.")
                .fixedSize(horizontal: false, vertical: true)
            step(1, "**Create a repository** for your backups, or use one you already have. Private is recommended: settings dumps can contain details of your radio setup.", done: model.gitHubRepositoryRef != nil) {
                Link("Create Repository on GitHub", destination: Self.newRepositoryURL)
            }
            step(2, "**Sign in with GitHub** (button below). FC Snapshot shows a code; enter it on github.com and sign in there with your own password. No GitHub account yet? You can create one on that page.", done: !model.gitHubToken.isEmpty) { EmptyView() }
            step(3, "**Give FC Snapshot access to the repository:** on GitHub choose “Only select repositories”, pick your backup repository and click Install. FC Snapshot can then read and write files in that repository only.", done: model.gitHubSignedInWithApp ? model.gitHubRepositoryRef.map(model.gitHubAppCanUse) ?? false : !model.gitHubToken.isEmpty) {
                Link("Choose Repositories on GitHub", destination: FCSnapshotGitHubApp.installURL)
            }
            step(4, "**Choose the repository** below if it isn't filled in. When the status says Connected, use **Upload to GitHub** on any snapshot, or switch on automatic upload below to upload every new backup.", done: model.gitHubIsReady) { EmptyView() }
            Text("To get backups back, for example on another Mac: sign in the same way and use **File ▸ Import from GitHub…**.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func step<Extra: View>(_ n: Int, _ text: LocalizedStringKey, done: Bool, @ViewBuilder extra: () -> Extra) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(done ? Color.themeAccent : Color.themeAccent.opacity(0.2)).frame(width: 22, height: 22)
                if done {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.black.opacity(0.7))
                } else {
                    Text("\(n)").font(.callout.weight(.bold))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                extra()
            }
        }
    }
}

/// Sign in with GitHub: show a code, the user enters it on github.com and signs in there.
struct GitHubSignInSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var code: GitHubDeviceCode?
    @State private var error: FCError?
    @State private var signedIn = false
    @State private var copied = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Sign in with GitHub", systemImage: "person.crop.circle.badge.checkmark")
                .font(.title2.weight(.semibold))

            if let error {
                InlineBanner(systemImage: "xmark.octagon.fill", title: error.title,
                             message: error.message + (error.recovery.map { " " + $0 } ?? ""), tint: .red)
            } else if signedIn {
                signedInView
            } else if let code {
                Text("Enter this code on GitHub and sign in with your own GitHub account. Your password is only typed on github.com, never in FC Snapshot.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Text(code.userCode)
                        .font(.system(size: 34, weight: .bold, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(.horizontal, 24).padding(.vertical, 10)
                        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 12))
                    Spacer()
                }
                HStack {
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code.userCode, forType: .string)
                        copied = true
                        openURL(code.verificationURL)
                    } label: {
                        Label(copied ? "Code Copied — Open GitHub Again" : "Copy Code and Open GitHub", systemImage: "safari")
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    Spacer()
                }
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for you to approve on GitHub…").foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Contacting GitHub…") }
            }

            HStack {
                if error != nil { Button("Try Again") { start() } }
                Spacer()
                Button(signedIn ? "Done" : "Cancel") { dismiss() }
                    .keyboardShortcut(signedIn ? .defaultAction : .cancelAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onAppear(perform: start)
        .onDisappear { task?.cancel() }
    }

    private var needsAccess: Bool {
        guard let repo = model.gitHubRepositoryRef else { return model.gitHubAccessibleRepositories.isEmpty }
        return !model.gitHubAppCanUse(repo)
    }

    @ViewBuilder private var signedInView: some View {
        InlineBanner(systemImage: "checkmark.seal.fill",
                     title: model.gitHubLogin.isEmpty ? "Signed in" : "Signed in as \(model.gitHubLogin)",
                     message: needsAccess
                        ? "One more step: give FC Snapshot access to your backup repository."
                        : "FC Snapshot may use: " + model.gitHubAccessibleRepositories.map(\.description).joined(separator: ", "),
                     tint: Color.themeAccent)
        if needsAccess {
            HStack {
                Link(destination: FCSnapshotGitHubApp.installURL) {
                    Label("Choose Repositories on GitHub", systemImage: "safari")
                }
                .buttonStyle(.glassProminent)
                Button("I've Done That") { Task { await model.refreshGitHubAccessibleRepositories(); model.checkGitHub() } }
            }
            Text("On GitHub, pick “Only select repositories”, choose your backup repository and click Install (or Save, if FC Snapshot is already installed).")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func start() {
        task?.cancel()
        error = nil
        code = nil
        copied = false
        let flow = GitHubDeviceFlow()
        task = Task {
            do {
                let code = try await flow.requestCode()
                self.code = code
                let token = try await flow.waitForToken(code)
                await model.finishGitHubSignIn(token)
                signedIn = true
            } catch is CancellationError {
            } catch {
                self.error = FCError.gitHub(error)
            }
        }
    }
}

/// Step-by-step: create a fine-grained token on GitHub (pre-filled) and paste it.
struct GitHubTokenSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var saved = false

    /// GitHub's token page with name, owner, lifetime and the Contents permission pre-filled.
    private var newTokenURL: URL {
        var c = URLComponents(string: "https://github.com/settings/personal-access-tokens/new")!
        var items = [URLQueryItem(name: "name", value: "FC Snapshot"),
                     URLQueryItem(name: "description", value: "Uploads flight controller backups from FC Snapshot"),
                     URLQueryItem(name: "expires_in", value: "none"),
                     URLQueryItem(name: "contents", value: "write")]
        if let owner = model.gitHubRepositoryRef?.owner { items.insert(URLQueryItem(name: "target_name", value: owner), at: 2) }
        c.queryItems = items
        return c.url!
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Connect FC Snapshot to GitHub", systemImage: "key.horizontal.fill")
                .font(.title2.weight(.semibold))
            Text("FC Snapshot needs an access token that may write to **\(model.gitHubRepositoryRef?.description ?? "your repository")**. It's stored in the macOS Keychain and only sent to GitHub.")
                .fixedSize(horizontal: false, vertical: true)

            step(1, "Open the token page on GitHub (sign in if asked). Name, expiry and the “Contents: Read and write” permission are already filled in.") {
                Link(destination: newTokenURL) { Label("Open GitHub", systemImage: "safari") }
                    .buttonStyle(.glass)
            }
            step(2, "Under **Repository access**, choose **Only select repositories** and pick **\(model.gitHubRepositoryRef?.name ?? "the repository")**.") { EmptyView() }
            step(3, "Click **Generate token**, then copy it.") { EmptyView() }
            step(4, "Paste the token here:") {
                TextField("Token", text: $token, prompt: Text("github_pat_…"))
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .onSubmit(save)
            }

            if saved { result }

            HStack {
                Spacer()
                Button(saved && model.gitHubIsReady ? "Done" : "Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save and Connect", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 560)
        .onChange(of: model.gitHubIsReady) { _, ready in
            if ready && saved {
                Task { try? await Task.sleep(for: .seconds(1)); dismiss() }
            }
        }
    }

    private func save() {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        model.setGitHubToken(value)
        saved = true
    }

    @ViewBuilder private var result: some View {
        switch model.gitHubStatus {
        case .checking:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking the token…") }
        case .connected(let info, _) where info.canWrite:
            InlineBanner(systemImage: "checkmark.seal.fill", title: "Connected",
                         message: "FC Snapshot can upload to \(info.fullName).", tint: Color.themeAccent)
        case .connected(let info, _):
            InlineBanner(systemImage: "exclamationmark.triangle.fill", title: "Read-only token",
                         message: "The token can read \(info.fullName) but not write to it. Set “Contents” to “Read and write” on GitHub, or create a new token.",
                         tint: .orange)
        case .failed(let error):
            InlineBanner(systemImage: "xmark.octagon.fill", title: error.title,
                         message: error.message + (error.recovery.map { " " + $0 } ?? ""), tint: .red)
        case .notConfigured, .needsAccess:
            EmptyView()
        }
    }

    private func step<Content: View>(_ n: Int, _ text: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.callout.weight(.bold))
                .frame(width: 22, height: 22)
                .background(.tint.opacity(0.2), in: .circle)
            VStack(alignment: .leading, spacing: 8) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                content()
            }
        }
    }
}

/// Upload / uploading / on GitHub, for the snapshot header.
struct GitHubUploadButton: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot

    var body: some View {
        if model.gitHubIsConfigured {
            Group {
                if model.gitHubUploads[snapshot.id] == .uploading {
                    Button {} label: {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Uploading…") }
                    }
                    .disabled(true)
                } else if model.isOnGitHub(snapshot) {
                    Menu {
                        Button("Open on GitHub", systemImage: "safari") { model.openOnGitHub(snapshot) }
                        Button("Upload Again", systemImage: "arrow.up.circle") { model.uploadToGitHub([snapshot]) }
                    } label: {
                        Label("On GitHub", systemImage: "checkmark.icloud")
                    } primaryAction: {
                        model.openOnGitHub(snapshot)
                    }
                    .help("Open this snapshot's folder on GitHub")
                } else {
                    Button { model.uploadToGitHub([snapshot]) } label: {
                        Label("Upload to GitHub", systemImage: "icloud.and.arrow.up")
                    }
                    .disabled(!model.canUploadToGitHub)
                    .help(model.canUploadToGitHub ? "Upload this snapshot to \(model.gitHubRepositoryRef?.description ?? "GitHub") as one commit"
                          : model.simulationEnabled ? "Uploading is off in simulation mode"
                          : "GitHub isn't connected. Check Settings ▸ GitHub.")
                }
            }
            .buttonStyle(.glass).tint(nil)
            .controlSize(.large)
            .fixedSize()
        }
    }
}

/// File ▸ Import from GitHub…
struct GitHubImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var remote: [RemoteSnapshot] = []
    @State private var loading = true
    @State private var error: FCError?
    @State private var selection: Set<String> = []
    @State private var importing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Import from GitHub", systemImage: "icloud.and.arrow.down")
                .font(.title2.weight(.semibold))
            Text("Snapshots in \(model.gitHubRepositoryRef?.description ?? "the repository"). Imported ones go into the “\(AppModel.gitHubImportFolder)” folder; flash images are checked against their SHA-256.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Group {
                if loading {
                    HStack { Spacer(); ProgressView("Loading the repository…"); Spacer() }.frame(maxHeight: .infinity)
                } else if let error {
                    InlineBanner(systemImage: "xmark.octagon.fill", title: error.title,
                                 message: error.message + (error.recovery.map { " " + $0 } ?? ""), tint: .red)
                        .frame(maxHeight: .infinity, alignment: .top)
                } else if remote.isEmpty {
                    ContentUnavailableView("No snapshots on GitHub yet", systemImage: "tray",
                                           description: Text("Upload a snapshot first."))
                } else {
                    List(remote, selection: $selection) { item in
                        row(item).tag(item.id)
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(minHeight: 280)

            HStack {
                Button("Reload") { Task { await load() } }.disabled(loading || importing)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button {
                    importSelected()
                } label: {
                    if importing { ProgressView().controlSize(.small) } else { Text(importTitle) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(importable.isEmpty || importing)
            }
        }
        .padding(24)
        .frame(width: 640, height: 520)
        .task { await load() }
    }

    private var importable: [RemoteSnapshot] { remote.filter { selection.contains($0.id) && !model.isInLibrary($0) } }
    private var importTitle: String { importable.count > 1 ? "Import \(importable.count) Snapshots" : "Import" }

    private func row(_ item: RemoteSnapshot) -> some View {
        let s = item.sidecar
        return HStack(spacing: 12) {
            IconTile(systemImage: (s?.kind ?? .settingsOnly).symbol, tint: (s?.kind ?? .settingsOnly).tint, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(s?.board ?? item.baseName).font(.headline)
                    if let label = s?.label, !label.isEmpty { Text(label).foregroundStyle(Color.subtle) }
                }
                Text([s.map { "\($0.variant.displayName) \($0.version)" }, s?.displayMCU,
                      s?.createdAt.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Color.subtle)
            }
            Spacer()
            if model.isInLibrary(item) {
                Pill(text: "In library", systemImage: "checkmark", tint: Color.neutralTint)
            } else {
                Text(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func load() async {
        guard let sync = model.makeGitHubSync() else {
            error = FCError(.network, title: "GitHub isn't set up", message: "Enter the repository and an access token in Settings ▸ GitHub.")
            loading = false
            return
        }
        loading = true
        error = nil
        do {
            remote = try await sync.remoteSnapshots()
            selection = Set(remote.filter { !model.isInLibrary($0) }.map(\.id))
        } catch {
            self.error = FCError.gitHub(error)
        }
        loading = false
    }

    private func importSelected() {
        guard let sync = model.makeGitHubSync() else { return }
        importing = true
        Task {
            let count = await model.importFromGitHub(importable, sync: sync)
            importing = false
            if count > 0 { dismiss() }
        }
    }
}
