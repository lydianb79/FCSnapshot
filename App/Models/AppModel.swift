import AppKit
import FCKit
import Observation
import SwiftUI

/// Status of a connected board, shown on the device card.
enum BoardStatus: Equatable {
    case identifying
    case ready(FirmwareIdentity, MCUFamily?)
    case busy(FCError)
    case notResponding(String)
    case bootloader(BackendKind?, [MCUFamily])

    var identity: FirmwareIdentity? {
        if case .ready(let identity, _) = self { return identity }
        return nil
    }

    var family: MCUFamily? {
        switch self {
        case .ready(_, let family): family
        case .bootloader(_, let families): families.count == 1 ? families.first : nil
        default: nil
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case date = "Date", version = "Version", board = "Board"
    var id: String { rawValue }
}

/// Sidebar folder filter: snapshots directly in the library, or in one user folder.
enum GroupFilter: Hashable {
    case unfiled
    case named(String)
}

struct LibraryFilter: Equatable {
    var group: GroupFilter?
    var variant: FirmwareVariant?
    var board: String?
    var mcu: String?
    var version: String?
    var kind: SnapshotKind?

    var isActive: Bool { group != nil || variant != nil || board != nil || mcu != nil || version != nil || kind != nil }
}

@MainActor @Observable
final class AppModel {
    let log = LogStore()
    let matrix = SupportMatrix.shared

    // MARK: Preferences

    var askBeforeDFU: Bool { didSet { UserDefaults.standard.set(askBeforeDFU, forKey: "askBeforeDFU") } }
    var toolDirectory: URL? {
        didSet {
            UserDefaults.standard.set(toolDirectory?.path, forKey: "toolDirectory")
            refreshTools()
        }
    }
    var simulationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(simulationEnabled, forKey: "simulationEnabled")
            startMonitoring()
        }
    }
    var showLog: Bool { didSet { UserDefaults.standard.set(showLog, forKey: "showLog") } }
    /// Use the built-in DFU implementation instead of dfu-util (on by default).
    var useNativeDFU: Bool {
        didSet {
            UserDefaults.standard.set(useNativeDFU, forKey: "useNativeDFU")
            refreshTools()
        }
    }
    /// Show the menu bar helper.
    var showMenuBarExtra: Bool { didSet { UserDefaults.standard.set(showMenuBarExtra, forKey: "showMenuBarExtra") } }
    /// Save the board's current state into the "Auto" folder before every restore.
    var safetyBackup: Bool { didSet { UserDefaults.standard.set(safetyBackup, forKey: "safetyBackup") } }
    /// Firmware restores: the safety backup also reads the board's flash.
    var safetyBackupReadsFlash: Bool { didSet { UserDefaults.standard.set(safetyBackupReadsFlash, forKey: "safetyBackupReadsFlash") } }

    // MARK: GitHub

    /// `owner/name`; empty when GitHub isn't set up.
    var gitHubRepository: String { didSet { UserDefaults.standard.set(gitHubRepository, forKey: "gitHubRepository"); gitHubSettingsChanged() } }
    var gitHubBranch: String { didSet { UserDefaults.standard.set(gitHubBranch, forKey: "gitHubBranch"); gitHubSettingsChanged() } }
    var gitHubFolder: String { didSet { UserDefaults.standard.set(gitHubFolder, forKey: "gitHubFolder"); gitHubSettingsChanged() } }
    /// Upload every new backup automatically.
    var gitHubAutoUpload: Bool { didSet { UserDefaults.standard.set(gitHubAutoUpload, forKey: "gitHubAutoUpload") } }
    /// Cached from the Keychain.
    var gitHubToken: String = ""
    /// Signed in with the FC Snapshot GitHub App (otherwise: a personal access token).
    var gitHubSignedInWithApp: Bool { didSet { UserDefaults.standard.set(gitHubSignedInWithApp, forKey: "gitHubSignedInWithApp") } }
    /// The signed-in account's login name.
    var gitHubLogin: String { didSet { UserDefaults.standard.set(gitHubLogin, forKey: "gitHubLogin") } }
    /// Repositories the sign-in may use (GitHub App: the ones the user granted).
    var gitHubAccessibleRepositories: [GitHubRepository] = []
    var gitHubStatus: GitHubStatus = .notConfigured
    /// Snapshot names already in the repository.
    var gitHubRemoteNames: Set<String> = []
    var gitHubUploads: [URL: GitHubUploadState] = [:]
    var showGitHubImport = false
    var gitHubSettingsTask: Task<Void, Never>?

    // MARK: Library

    private(set) var libraryURL: URL?
    private(set) var snapshots: [Snapshot] = []
    private(set) var store: SnapshotStore?
    private var watcher: FolderWatcher?
    var selection: Set<URL> = []
    var searchText = ""
    /// Incremented by ⌘F to focus the search field.
    var searchFocusRequest = 0
    var filter = LibraryFilter()
    var sort: LibrarySort = .date
    var libraryError: FCError?

    // MARK: Devices

    let simulationHub = SimulationHub()
    private(set) var environment: any HardwareEnvironment
    private(set) var boards: [ConnectedBoard] = []
    private(set) var boardStatus: [String: BoardStatus] = [:]
    var selectedBoardID: String?
    private var monitorTask: Task<Void, Never>?
    private var unplugTask: Task<Void, Never>?
    private let realDevices: IOKitDeviceSource

    // MARK: Tools & operations

    private(set) var toolPaths: [ExternalTool: URL] = [:]
    /// Homebrew's `brew`, if installed (Apple silicon or Intel location).
    private(set) var homebrewURL: URL?
    var showToolsOnboarding = false
    var operation: OperationModel?
    var presentedError: FCError?

    var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).map { "FC Snapshot \($0)" } ?? "FC Snapshot"
    }

    init() {
        let defaults = UserDefaults.standard
        askBeforeDFU = defaults.object(forKey: "askBeforeDFU") as? Bool ?? false
        toolDirectory = defaults.string(forKey: "toolDirectory").map { URL(filePath: $0) }
        simulationEnabled = defaults.bool(forKey: "simulationEnabled")
        showLog = defaults.bool(forKey: "showLog")
        safetyBackup = defaults.object(forKey: "safetyBackup") as? Bool ?? false
        showMenuBarExtra = defaults.object(forKey: "showMenuBarExtra") as? Bool ?? true
        useNativeDFU = defaults.object(forKey: "useNativeDFU") as? Bool ?? true
        safetyBackupReadsFlash = defaults.object(forKey: "safetyBackupReadsFlash") as? Bool ?? true
        gitHubRepository = defaults.string(forKey: "gitHubRepository") ?? ""
        gitHubBranch = defaults.string(forKey: "gitHubBranch") ?? ""
        gitHubFolder = defaults.string(forKey: "gitHubFolder") ?? ""
        gitHubAutoUpload = defaults.object(forKey: "gitHubAutoUpload") as? Bool ?? false  // uploading is opt-in
        gitHubSignedInWithApp = defaults.bool(forKey: "gitHubSignedInWithApp")
        gitHubLogin = defaults.string(forKey: "gitHubLogin") ?? ""
        realDevices = IOKitDeviceSource(log: log.activityLog)
        environment = RealHardwareEnvironment(devices: realDevices, tools: ToolLocator())
        refreshTools()
        if let url = LibraryLocation.resolve() { openLibrary(url) }
        startMonitoring()
        log.info("\(appVersion) started")
        if !gitHubRepository.isEmpty || gitHubSignedInWithApp {
            gitHubToken = GitHubToken.read() ?? ""
            checkGitHub()
        }
    }

    // MARK: - Library

    func chooseLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        panel.message = "Choose a folder for your flight controller snapshots. You can sync it with iCloud Drive or Dropbox."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try LibraryLocation.store(url)
        } catch {
            presentedError = FCError(.fileError, title: "Can't use this folder", message: error.localizedDescription)
            return
        }
        openLibrary(url)
    }

    func openLibrary(_ url: URL) {
        watcher?.stop()
        libraryURL = url
        store = SnapshotStore(root: url)
        watcher = FolderWatcher(url: url) { [weak self] in self?.reloadLibrary() }
        selection = []
        reloadLibrary()
        log.info("Library: \(url.path)")
    }

    func reloadLibrary() {
        guard let store else { return }
        Task {
            do {
                snapshots = try await store.loadAll()
                groups = (try? await store.loadGroups()) ?? []
                if case .named(let name) = filter.group, !groups.contains(name) { filter.group = nil }
                libraryError = nil
                selection = selection.filter { id in snapshots.contains { $0.id == id } }
            } catch {
                libraryError = FCError(.fileError, title: "The library folder can't be read",
                                       message: error.localizedDescription,
                                       recovery: "Check that the folder (or its volume) is available, or choose another folder.")
            }
        }
    }

    var filteredSnapshots: [Snapshot] {
        var result = snapshots.filter { snapshot in
            let s = snapshot.sidecar
            if let v = filter.variant, s.variant != v { return false }
            if let b = filter.board, s.board != b { return false }
            if let m = filter.mcu, (s.displayMCU ?? "Unknown") != m { return false }
            if let v = filter.version, s.version != v { return false }
            if let k = filter.kind, s.kind != k { return false }
            switch filter.group {
            case .unfiled?: if snapshot.group != nil { return false }
            case .named(let name)?: if snapshot.group != name { return false }
            case nil: break
            }
            guard !searchText.isEmpty else { return true }
            let haystack = [s.board, s.targetName, s.version, s.variant.rawValue, s.variant.displayName, s.mcu ?? "", s.label,
                            s.notes, s.gitHash, snapshot.baseName].joined(separator: " ")
            return searchText.split(separator: " ").allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
        }
        switch sort {
        case .date: result.sort { $0.sidecar.createdAt > $1.sidecar.createdAt }
        case .version: result.sort { $0.sidecar.version.compare($1.sidecar.version, options: .numeric) == .orderedDescending }
        case .board: result.sort { ($0.sidecar.board, $1.sidecar.createdAt) < ($1.sidecar.board, $0.sidecar.createdAt) }
        }
        return result
    }

    /// The MCU of this board as recorded by an earlier firmware backup in the library
    /// (INAV doesn't report its MCU, but the bootloader layout identifies it).
    func libraryMCU(for identity: FirmwareIdentity) -> String? {
        snapshots
            .filter { $0.sidecar.variant == identity.variant && $0.sidecar.targetName == identity.targetName
                && $0.sidecar.boardIdentifier == identity.boardIdentifier && $0.sidecar.bootloader != nil }
            .max { $0.sidecar.createdAt < $1.sidecar.createdAt }?
            .sidecar.displayMCU
    }

    func distinct(_ key: (SnapshotSidecar) -> String) -> [String] {
        Array(Set(snapshots.map { key($0.sidecar) })).sorted()
    }

    /// User folders in the library ("dev", "good", …).
    private(set) var groups: [String] = []

    /// Where new backups and imports go by default: the folder selected in the sidebar.
    var defaultGroupForNew: String? {
        if case .named(let name) = filter.group { return name }
        return nil
    }

    func createGroup(_ name: String) {
        guard let store else { return }
        Task {
            do {
                let created = try await store.createGroup(name)
                reloadLibrary()
                filter = LibraryFilter(group: .named(created))
            } catch {
                presentedError = FCError.wrap(error)
            }
        }
    }

    func renameGroup(_ old: String, to new: String) {
        guard let store else { return }
        Task {
            do {
                let renamed = try await store.renameGroup(old, to: new)
                if filter.group == .named(old) { filter.group = .named(renamed) }
                reloadLibrary()
            } catch {
                presentedError = FCError(.fileError, title: "Rename failed", message: FCError.wrap(error).message)
            }
        }
    }

    func deleteGroup(_ name: String) {
        guard let store else { return }
        Task {
            do {
                try await store.deleteGroup(name)
                if filter.group == .named(name) { filter.group = nil }
                reloadLibrary()
            } catch {
                presentedError = FCError(.fileError, title: "Folder not deleted", message: FCError.wrap(error).message)
            }
        }
    }

    /// Moves snapshots into a user folder (nil = back into the library).
    func move(_ items: [Snapshot], to group: String?) {
        guard let store, !items.isEmpty else { return }
        Task {
            var moved: [URL] = []
            for snapshot in items {
                do {
                    moved.append(try await store.move(snapshot, to: group).id)
                } catch {
                    presentedError = FCError(.fileError, title: "Move failed", message: FCError.wrap(error).message)
                }
            }
            reloadLibrary()
            selection = Set(moved)
        }
    }

    /// Snapshots dragged from the list arrive as their folder (or sidecar) URLs.
    func snapshots(for urls: [URL]) -> [Snapshot] {
        let wanted = Set(urls.map(\.standardizedFileURL))
        return snapshots.filter { wanted.contains($0.folder.standardizedFileURL) || wanted.contains($0.id.standardizedFileURL) }
    }

    var selectedSnapshots: [Snapshot] { snapshots.filter { selection.contains($0.id) } }
    var selectedSnapshot: Snapshot? { selectedSnapshots.count == 1 ? selectedSnapshots.first : nil }

    /// How a library snapshot relates to the connected board in its current mode:
    /// firmware running → can its settings be restored; DFU mode → can its firmware be restored.
    func match(for snapshot: Snapshot) -> BoardMatch {
        if let identity = selectedIdentity {
            if let problem = RestoreCompatibility.settingsRestoreProblem(snapshot: snapshot.sidecar, identity: identity) {
                return .incompatible(problem)
            }
            return .sameBoard
        }
        if let (device, _, families) = selectedBootloader {
            if let problem = RestoreCompatibility.firmwareRestoreProblem(snapshot: snapshot.sidecar, bootloader: device.usbID,
                                                                         families: families) {
                return .incompatible(problem)
            }
            if let known = identityBeforeDFU, known.board.caseInsensitiveCompare(snapshot.sidecar.board) == .orderedSame {
                return .sameBoard
            }
            return .compatible
        }
        return .unknown
    }

    // MARK: Library actions

    func rename(_ snapshot: Snapshot, label: String) {
        guard let store else { return }
        Task {
            do {
                let renamed = try await store.rename(snapshot, label: label)
                selection = [renamed.id]
                reloadLibrary()
                // Keep GitHub in step: the upload replaces the folder under the old name.
                if isOnGitHub(snapshot) && gitHubAutoUpload && canUploadToGitHub {
                    gitHubRemoteNames.remove(snapshot.baseName)
                    uploadToGitHub([renamed])
                }
            } catch {
                presentedError = FCError(.fileError, title: "Rename failed", message: error.localizedDescription)
            }
        }
    }

    func updateNotes(_ snapshot: Snapshot, notes: String) {
        guard let store, notes != snapshot.sidecar.notes else { return }
        Task {
            do {
                _ = try await store.updateNotes(snapshot, notes: notes)
                reloadLibrary()
            } catch {
                presentedError = FCError(.fileError, title: "Notes not saved", message: error.localizedDescription)
            }
        }
    }

    /// Saves edited settings as a new backup; the original is never changed.
    func saveEditedCopy(of snapshot: Snapshot, settingsText: String, label: String, notes: String) {
        guard let store else { return }
        Task {
            do {
                let copy = try await store.saveEditedCopy(of: snapshot, settingsText: settingsText, label: label, notes: notes)
                reloadLibrary()
                selection = [copy.id]
                log.info("Saved edited settings as \(copy.baseName)")
            } catch {
                presentedError = FCError(.fileError, title: "Couldn't save the edited copy", message: FCError.wrap(error).message)
            }
        }
    }

    func duplicate(_ snapshot: Snapshot) {
        guard let store else { return }
        Task {
            do {
                let copy = try await store.duplicate(snapshot)
                reloadLibrary()
                selection = [copy.id]
            } catch {
                presentedError = FCError(.fileError, title: "Duplicate failed", message: error.localizedDescription)
            }
        }
    }

    func trash(_ snapshots: [Snapshot]) {
        guard let store else { return }
        Task {
            for snapshot in snapshots {
                do {
                    try await store.trash(snapshot)
                } catch {
                    presentedError = FCError(.fileError, title: "Couldn't move to Trash", message: error.localizedDescription)
                }
            }
            selection = []
            reloadLibrary()
        }
    }

    func reveal(_ snapshots: [Snapshot]) {
        NSWorkspace.shared.activateFileViewerSelecting(snapshots.map(\.folder))
    }

    func exportDiff(_ snapshot: Snapshot) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = snapshot.settingsURL.lastPathComponent
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.copyItem(at: snapshot.settingsURL, to: url)
        } catch {
            presentedError = FCError(.fileError, title: "Export failed", message: error.localizedDescription)
        }
    }

    // MARK: - Devices

    func startMonitoring() {
        monitorTask?.cancel()
        boards = []
        boardStatus = [:]
        selectedBoardID = nil
        if simulationEnabled {
            environment = SimulatedHardwareEnvironment(hub: simulationHub)
            log.info("Simulation mode on: real USB devices are hidden")
        } else {
            environment = RealHardwareEnvironment(devices: realDevices, tools: ToolLocator(customDirectory: toolDirectory),
                                                  useNativeDFU: useNativeDFU)
        }
        let source = environment.devices
        monitorTask = Task { [weak self] in
            for await snapshot in source.snapshots() {
                guard let self, !Task.isCancelled else { return }
                self.updateBoards(DeviceClassifier.boards(in: snapshot, matrix: self.matrix))
            }
        }
    }

    private func updateBoards(_ newBoards: [ConnectedBoard]) {
        let oldIDs = Set(boards.map(\.id))
        withAnimation(.snappy) {
            boards = newBoards
            boardStatus = boardStatus.filter { key, _ in newBoards.contains { $0.id == key } }
        }
        for board in newBoards where !oldIDs.contains(board.id) {
            log.info("Connected: \(describe(board))", .device)
            switch board {
            case .firmware:
                identify(board)
            case .bootloader(_, let backend, let candidates):
                boardStatus[board.id] = .bootloader(backend, candidates.compactMap { matrix.family(id: $0) })
            }
        }
        for id in oldIDs where !newBoards.contains(where: { $0.id == id }) {
            log.info("Disconnected: \(id)", .device)
        }
        if newBoards.isEmpty && !isBusy && (operation?.kind.isCompact != true) {
            // Unplugged (not just re-enumerating during a reboot the app started).
            unplugTask?.cancel()
            unplugTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled, self.boards.isEmpty else { return }
                self.identityBeforeDFU = nil
                self.keptSettings = nil
            }
        }
        if selectedBoardID == nil || !newBoards.contains(where: { $0.id == selectedBoardID }) {
            withAnimation(.snappy) { selectedBoardID = newBoards.first?.id }
        }
    }

    private func describe(_ board: ConnectedBoard) -> String {
        switch board {
        case .firmware(let port, _): "\(port.path) (\(port.usb?.usbID.description ?? "?"))"
        case .bootloader(let device, _, _): "bootloader \(device.usbID)"
        }
    }

    var selectedBoard: ConnectedBoard? { boards.first { $0.id == selectedBoardID } }
    var selectedBoardStatus: BoardStatus? { selectedBoardID.flatMap { boardStatus[$0] } }

    /// Reads the identity of a running board for the device card (port opened briefly, then closed).
    func identify(_ board: ConnectedBoard) {
        guard case .firmware(let port, _) = board else { return }
        if let operation, !operation.isFinished { return }  // the workflow owns the port
        boardStatus[board.id] = .identifying
        let environment = self.environment
        let log = self.log.activityLog
        let matrix = self.matrix
        Task {
            // Let the firmware finish booting after enumeration.
            try? await Task.sleep(for: .milliseconds(600) * environment.timeScale)
            let status: BoardStatus
            do {
                let transport = try await environment.openSerial(port, log: log)
                let session = FirmwareSession(transport: transport, matrix: matrix, log: log)
                defer { Task { await session.close() } }
                let identity = try await session.identify()
                var family = matrix.family(for: identity)
                if family == nil, let usb = port.usb {
                    let candidates = matrix.families(forNormalMode: usb.usbID)
                    if candidates.count == 1 { family = candidates.first }
                }
                status = .ready(identity, family)
            } catch let error as FCError where error.kind == .portBusy {
                status = .busy(error)
            } catch {
                status = .notResponding(FCError.wrap(error).message)
            }
            guard boards.contains(where: { $0.id == board.id }) else { return }
            if case .ready = status {
                // Running firmware again: what was saved before DFU may be out of date now.
                identityBeforeDFU = nil
                keptSettings = nil
            }
            withAnimation(.snappy) { boardStatus[board.id] = status }
        }
    }

    // MARK: - Check Library

    enum LibraryCheckState {
        case running(Double)
        case done(LibraryCheckReport)
        case failed(FCError)
    }

    var libraryCheck: LibraryCheckState?

    func checkLibrary() {
        guard let store else { return }
        libraryCheck = .running(0)
        Task {
            do {
                let report = try await store.check { value in
                    Task { @MainActor [weak self] in
                        if case .running? = self?.libraryCheck { self?.libraryCheck = .running(value) }
                    }
                }
                libraryCheck = .done(report)
                log.info("Library check: \(report.checked) checked, \(report.issues.count) problem(s)")
            } catch {
                libraryCheck = .failed(FCError.wrap(error))
            }
        }
    }

    // MARK: - Compare with the connected board

    struct LiveComparison: Identifiable {
        let id = UUID()
        let left: CompareSide
        let right: CompareSide
    }

    var liveComparison: LiveComparison?
    private(set) var isReadingBoard = false

    var canCompareWithBoard: Bool { !isBusy && selectedSnapshot != nil && selectedIdentity != nil }

    /// Reads the board's current settings and compares them with the selected snapshot.
    func compareWithBoard() {
        guard canCompareWithBoard, let snapshot = selectedSnapshot, case .firmware(let port, _) = selectedBoard else { return }
        isReadingBoard = true
        let reader = BoardSettingsReader(environment: environment, matrix: matrix, log: log.activityLog)
        Task {
            defer { isReadingBoard = false }
            do {
                let (identity, diff) = try await reader.read(port: port)
                liveComparison = LiveComparison(left: CompareSide(snapshot: snapshot),
                                                right: CompareSide(board: identity, diff: diff, readAt: Date()))
            } catch {
                presentedError = FCError(.protocolError, title: "Couldn't read the board's settings", message: FCError.wrap(error).message)
            }
        }
    }

    // MARK: - Import existing settings files

    var pendingImport: PendingImport?

    func chooseSettingsFileToImport() {
        guard store != nil else {
            presentedError = FCError(.fileError, title: "No library folder", message: "Choose a library folder first.")
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.plainText, .text, .data]
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        panel.message = "Choose a .fcsnap snapshot file, or a diff all / dump all file saved from the Betaflight or INAV CLI."
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls)
    }

    /// Imports `.fcsnap` snapshot files directly, and opens the import sheet for a settings text file.
    func importFiles(_ urls: [URL]) {
        guard let store else {
            presentedError = FCError(.fileError, title: "No library folder", message: "Choose a library folder first, then open the file again.")
            return
        }
        let archives = urls.filter { $0.pathExtension.lowercased() == SnapshotArchive.fileExtension }
        if let text = urls.first(where: { $0.pathExtension.lowercased() != SnapshotArchive.fileExtension }) {
            prepareImport(text)
        }
        guard !archives.isEmpty else { return }
        let group = defaultGroupForNew
        Task {
            var imported: [URL] = []
            for url in archives {
                do {
                    imported.append(try await SnapshotArchive.importArchive(url, into: store, group: group).id)
                    log.info("Imported \(url.lastPathComponent)")
                } catch {
                    presentedError = FCError.wrap(error)
                }
            }
            reloadLibrary()
            if !imported.isEmpty { selection = Set(imported) }
        }
    }

    func exportSnapshot(_ snapshot: Snapshot) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = snapshot.baseName + "." + SnapshotArchive.fileExtension
        panel.message = "Save the snapshot as one file to share or archive. FC Snapshot opens it with a double-click."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await SnapshotArchive.export(snapshot, to: url)
                log.info("Exported \(snapshot.baseName) to \(url.path)")
            } catch {
                presentedError = FCError.wrap(error)
            }
        }
    }

    /// Reads a settings file and opens the import sheet (also used for drag and drop).
    func prepareImport(_ url: URL) {
        guard store != nil else { return }
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              text.contains("set ") || text.contains("# version") || text.contains("feature ") else {
            presentedError = FCError(.fileError, title: "Not a settings file",
                                     message: "\(url.lastPathComponent) doesn't look like a diff or dump from the Betaflight or INAV CLI.")
            return
        }
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        pendingImport = PendingImport(fileName: url.lastPathComponent, fileDate: date, parsed: SettingsFileParser.parse(text))
    }

    func importSettings(_ pending: PendingImport, variant: FirmwareVariant, version: String, board: String, mcu: String,
                        date: Date, label: String, notes: String, group: String?) {
        guard let store else { return }
        let parsed = pending.parsed
        let board = board.trimmingCharacters(in: .whitespaces)
        let mcuName = mcu.trimmingCharacters(in: .whitespaces).isEmpty ? nil : mcu.trimmingCharacters(in: .whitespaces)
        let identity = FirmwareIdentity(
            variant: variant, version: version.trimmingCharacters(in: .whitespaces),
            boardIdentifier: parsed.boardIdentifier ?? "",
            targetName: variant == .inav ? board : (parsed.targetName ?? board),
            boardName: variant == .inav ? "" : board,
            buildDate: parsed.buildDate ?? "", gitHash: parsed.gitHash ?? "", mcuName: mcuName)
        var sidecar = SnapshotSidecar(
            kind: .settingsOnly, createdAt: date, identity: identity, mcu: mcuName,
            mcuFamily: matrix.family(forMCU: mcuName)?.id, backend: nil, flash: nil, bootloader: nil, sha256: nil,
            label: label, notes: notes, settingsOnlyReason: "Imported from \(pending.fileName).", appVersion: appVersion)
        sidecar.importedFrom = pending.fileName
        Task {
            do {
                let snapshot = try await store.importSettings(text: parsed.text, kind: parsed.kind, sidecar: sidecar, group: group)
                reloadLibrary()
                selection = [snapshot.id]
                log.info("Imported \(pending.fileName) as \(snapshot.baseName)")
            } catch {
                presentedError = FCError(.fileError, title: "Import failed", message: FCError.wrap(error).message)
            }
        }
    }

    // MARK: - Simulation

    /// Connects a simulated board. Only one is connected at a time, so any other is unplugged first.
    func connectSimulatedBoard(_ profile: SimulatedBoardProfile, inBootloader: Bool = false) {
        for plugged in simulationHub.pluggedProfiles { simulationHub.unplug(plugged.id) }
        simulationHub.plug(profile, mode: inBootloader ? .bootloader : .firmware)
    }

    func disconnectSimulatedBoard() {
        for plugged in simulationHub.pluggedProfiles { simulationHub.unplug(plugged.id) }
    }

    // MARK: - Tools

    func refreshTools() {
        let locator = ToolLocator(customDirectory: toolDirectory)
        var paths: [ExternalTool: URL] = [:]
        for tool in ExternalTool.allCases {
            if let url = locator.locate(tool) { paths[tool] = url }
        }
        toolPaths = paths
        homebrewURL = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
            .map { URL(filePath: $0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        if !simulationEnabled, monitorTask != nil {
            environment = RealHardwareEnvironment(devices: realDevices, tools: locator, useNativeDFU: useNativeDFU)
        }
    }

    /// The flash tool the selected board needs for a full snapshot, if it isn't installed.
    var missingToolForSelectedBoard: ExternalTool? {
        guard let board = selectedBoard, let tool = requiredTool(for: board), toolPaths[tool] == nil else { return nil }
        return tool
    }

    /// Tools still needed: dfu-util isn't when the built-in DFU is on.
    var missingTools: [ExternalTool] {
        ExternalTool.allCases.filter { toolPaths[$0] == nil && !(useNativeDFU && $0 == .dfuUtil) }
    }

    /// The tool a board will need for a full snapshot/restore, if any.
    func requiredTool(for board: ConnectedBoard) -> ExternalTool? {
        if simulationEnabled { return nil }
        let tool = requiredToolIgnoringNative(for: board)
        return useNativeDFU && tool == .dfuUtil ? nil : tool
    }

    private func requiredToolIgnoringNative(for board: ConnectedBoard) -> ExternalTool? {
        if let family = boardStatus[board.id]?.family { return family.backend.tool }
        switch board {
        case .bootloader(_, let backend, _): return backend?.tool
        case .firmware(let port, _):
            guard let usb = port.usb else { return nil }
            return matrix.families(forNormalMode: usb.usbID).compactMap(\.backend.tool).first
        }
    }

    /// Returns false (and shows onboarding) if the board's flash tool is missing.
    private func ensureTool(for board: ConnectedBoard) -> Bool {
        refreshTools()
        if let tool = requiredTool(for: board), toolPaths[tool] == nil {
            showToolsOnboarding = true
            return false
        }
        return true
    }

    // MARK: - Operations

    var isBusy: Bool { (operation.map { !$0.isFinished } ?? false) || isReadingBoard }

    /// What the app knew about the board before the app rebooted it into DFU. Names a flash-only backup and
    /// lets a firmware restore check the board name. Cleared when the board is unplugged.
    private(set) var identityBeforeDFU: FirmwareIdentity?
    /// The board's own settings, read when the app put it into DFU (for "Restore Firmware Only").
    private(set) var keptSettings: KeptSettings?

    var selectedIdentity: FirmwareIdentity? {
        guard case .firmware = selectedBoard else { return nil }
        return selectedBoardStatus?.identity
    }

    /// The board in DFU mode. Its possible MCU families are narrowed to the board the app saw before
    /// rebooting it into DFU, because many chips share one bootloader USB ID (e.g. every STM32: 0483:df11).
    private var selectedBootloader: (USBDeviceInfo, BackendKind?, [MCUFamily])? {
        guard case .bootloader(let device, let backend, _) = selectedBoard else { return nil }
        if let known = identityBeforeDFU, let family = matrix.family(for: known), family.bootloader.usbIDs.contains(device.usbID) {
            return (device, backend, [family])
        }
        if case .bootloader(_, let families) = selectedBoardStatus { return (device, backend, families) }
        return (device, backend, [])
    }

    // Settings: firmware running.

    var canBackUpSettings: Bool { !isBusy && store != nil && selectedIdentity != nil }

    /// Why the selected snapshot's settings can't be restored onto the connected board (nil = they can).
    var settingsRestoreProblem: String? {
        guard let identity = selectedIdentity else { return "Settings are restored while the firmware is running." }
        guard let snapshot = selectedSnapshot else { return "Select a snapshot in the list." }
        return RestoreCompatibility.settingsRestoreProblem(snapshot: snapshot.sidecar, identity: identity)
    }

    var canRestoreSettings: Bool { !isBusy && settingsRestoreProblem == nil }

    // Firmware + settings: DFU mode.

    var canBackUpFirmware: Bool {
        guard !isBusy, store != nil, let (_, backend, _) = selectedBootloader else { return false }
        return backend == .dfuUtil || backend == .picotool
    }

    /// Why the selected snapshot can't be written to the board in DFU mode (nil = it can).
    var firmwareRestoreProblem: String? {
        guard let (device, backend, families) = selectedBootloader else { return "Firmware is restored in DFU mode." }
        guard backend == .dfuUtil || backend == .picotool else { return "FC Snapshot can't write through this bootloader." }
        guard let snapshot = selectedSnapshot else { return "Select a snapshot in the list." }
        return RestoreCompatibility.firmwareRestoreProblem(snapshot: snapshot.sidecar, bootloader: device.usbID, families: families)
    }

    var canRestoreFirmware: Bool { !isBusy && firmwareRestoreProblem == nil }

    var canEnterDFU: Bool { !isBusy && selectedIdentity != nil }

    var canExitDFU: Bool {
        guard !isBusy, case .bootloader(_, let backend, _) = selectedBoard else { return false }
        return backend != nil && backend != .settingsOnly
    }

    /// Back up whatever the current mode allows (⌘N / ⇧⌘N are mode specific; this picks the right one).
    func backUpSettings() { if canBackUpSettings { openBackupSheet(full: false) } }
    func backUpFirmware() { if canBackUpFirmware { openBackupSheet(full: true) } }

    private func openBackupSheet(full: Bool) {
        refreshTools()
        let op = makeOperation(kind: .snapshot, steps: full ? WorkflowStep.fullSnapshotSteps : WorkflowStep.settingsSnapshotSteps,
                               startImmediately: false)
        op.isFullSnapshot = full
        op.group = defaultGroupForNew
        operation = op
    }

    func startSnapshot(_ op: OperationModel) {
        guard let store, let board = selectedBoard else { return }
        if op.isFullSnapshot && missingToolForSelectedBoard != nil { return }
        op.phase = .running
        let workflow = SnapshotWorkflow(environment: environment, store: store, matrix: matrix, log: log.activityLog, events: op.eventHandler())
        let options = SnapshotOptions(label: op.label, notes: op.notes, appVersion: appVersion, knownIdentity: identityBeforeDFU,
                                      group: op.group)
        op.task = Task {
            do {
                let snapshot: Snapshot
                switch board {
                case .firmware(let port, _):
                    snapshot = try await workflow.runSettings(port: port, options: options)
                case .bootloader(let device, _, _):
                    snapshot = try await workflow.runFull(device: device, options: options)
                }
                op.resultSnapshot = snapshot
                op.succeed(snapshot.isFull ? "Firmware and settings backed up." : "Settings backed up.")
                reloadLibrary()
                selection = [snapshot.id]
                // Simulated boards produce test data: never push that to the user's repository.
                if gitHubAutoUpload && gitHubIsReady && !simulationEnabled { uploadToGitHub([snapshot]) }
            } catch {
                op.fail(FCError.wrap(error))
                log.append(LogEntry(category: .app, level: .error, message: "Backup failed: \(FCError.wrap(error).message)"))
            }
        }
    }

    /// From the settings backup sheet: switch to DFU mode to back up firmware + settings instead.
    func switchToDFUForFirmwareBackup() {
        operation = nil
        enterDFU()
    }

    /// After restoring the firmware of an edited copy: apply its edited settings text.
    func applyEditedSettings(after op: OperationModel) {
        guard let snapshot = op.snapshot else { return }
        dismissOperation()
        selection = [snapshot.id]
        restoreSettings()
    }

    /// The safety backup the user ticked in the restore confirmation (asked after confirming).
    private func safetyProvider(for op: OperationModel) -> SafetyBackupProvider? {
        guard let store else { return nil }
        let readFlash = safetyBackupReadsFlash
        let version = appVersion
        return { [weak op] in
            await MainActor.run {
                guard op?.wantsSafetyBackup == true else { return nil }
                return SafetyBackupOptions(store: store, readFlash: readFlash, appVersion: version)
            }
        }
    }

    /// Adds the (optional) safety backup step before `step`.
    private func withSafety(_ steps: [WorkflowStep], before step: WorkflowStep) -> [WorkflowStep] {
        guard let index = steps.firstIndex(of: step) else { return steps }
        var result = steps
        result.insert(.safetyBackup, at: index)
        return result
    }

    func restoreSettings() {
        guard canRestoreSettings, let snapshot = selectedSnapshot, case .firmware(let port, _) = selectedBoard else { return }
        let op = makeOperation(kind: .applySettings, steps: withSafety(WorkflowStep.settingsRestoreSteps, before: .applySettings))
        op.snapshot = snapshot
        operation = op
        runSettingsRestore(op, snapshot: snapshot, port: port)
    }

    /// Why "Restore Firmware Only" isn't possible for the selected snapshot (nil = it is).
    var firmwareOnlyRestoreProblem: String? {
        if let problem = firmwareRestoreProblem { return problem }
        guard let kept = keptSettings else {
            return "Keeping the board's settings needs them read first: exit DFU, then use Enter DFU Mode in this app."
        }
        if let snapshot = selectedSnapshot, snapshot.sidecar.variant != kept.identity.variant {
            return "The board's settings are for \(kept.identity.variant.displayName); this firmware is \(snapshot.sidecar.variant.displayName)."
        }
        return nil
    }

    var canRestoreFirmwareOnly: Bool { !isBusy && firmwareOnlyRestoreProblem == nil }

    /// Writes the snapshot's firmware, then puts the board's own settings (read before DFU) back.
    func restoreFirmwareOnly() {
        guard canRestoreFirmwareOnly, let snapshot = selectedSnapshot, let board = selectedBoard, let kept = keptSettings else { return }
        guard ensureTool(for: board) else { return }
        let op = makeOperation(kind: .restore, steps: withSafety(WorkflowStep.firmwareOnlyRestoreSteps, before: .writeFlash))
        op.snapshot = snapshot
        op.keepsSettings = true
        operation = op
        runRestore(op, snapshot: snapshot, board: board, keep: kept)
    }

    func restoreFirmware() {
        guard canRestoreFirmware, let snapshot = selectedSnapshot, let board = selectedBoard else { return }
        guard ensureTool(for: board) else { return }
        let op = makeOperation(kind: .restore, steps: withSafety(WorkflowStep.firmwareRestoreSteps, before: .writeFlash))
        op.snapshot = snapshot
        operation = op
        runRestore(op, snapshot: snapshot, board: board)
    }

    private func runRestore(_ op: OperationModel, snapshot: Snapshot, board: ConnectedBoard, keep: KeptSettings? = nil) {
        let workflow = RestoreWorkflow(environment: environment, matrix: matrix, log: log.activityLog, events: op.eventHandler())
        let prompt = op.promptHandler()
        let ask = askBeforeDFU
        let known = identityBeforeDFU
        op.wantsSafetyBackup = safetyBackup
        let safety = safetyProvider(for: op)
        op.task = Task {
            do {
                let result = try await workflow.run(snapshot: snapshot, board: board, askBeforeBootloader: ask,
                                                    knownIdentity: known, keepSettings: keep, safety: safety, prompt: prompt)
                if result.matchesSnapshot {
                    if keep != nil {
                        op.rejectedSettings = result.rejectedSettings
                        op.succeed(result.rejectedSettings.isEmpty
                                   ? "Firmware \(snapshot.sidecar.variant.rawValue) \(snapshot.sidecar.version) restored, and the board's own settings were put back."
                                   : "Firmware \(snapshot.sidecar.variant.rawValue) \(snapshot.sidecar.version) restored and the board's settings put back; \(result.rejectedSettings.count) line(s) were rejected by this firmware version.")
                    } else if snapshot.sidecar.editedFrom != nil {
                        op.succeed("Firmware written: \(snapshot.sidecar.variant.rawValue) \(snapshot.sidecar.version) runs again. This backup has edited settings — click “Apply Edited Settings” to put them on the board.")
                    } else {
                        op.succeed("The board runs \(snapshot.sidecar.variant.rawValue) \(snapshot.sidecar.version) from the snapshot again.")
                    }
                } else {
                    op.fail(FCError(.verificationFailed, title: "Unexpected firmware after restore",
                                    message: "The flash was verified, but the board reports \(result.identity.map { "\($0.variant.rawValue) \($0.version)" } ?? "nothing") instead of \(snapshot.sidecar.variant.rawValue) \(snapshot.sidecar.version)."))
                }
            } catch let failure as RestoreFailure {
                op.fail(failure.error, retryFromBootloader: failure.boardInBootloader, manualCommand: failure.manualCommand)
            } catch {
                op.fail(FCError.wrap(error))
            }
        }
    }

    /// Retry a failed restore from bootloader mode.
    func retryRestore(_ op: OperationModel) {
        guard let snapshot = op.snapshot,
              let board = boards.first(where: \.isBootloader) ?? selectedBoard else {
            presentedError = FCError(.bootloaderNotFound, title: "No board in bootloader mode",
                                     message: "Connect the board in bootloader mode (hold BOOT while plugging in), then retry.")
            return
        }
        let retry = makeOperation(kind: .restore, steps: withSafety(WorkflowStep.firmwareRestoreSteps, before: .writeFlash))
        retry.snapshot = snapshot
        operation = retry
        runRestore(retry, snapshot: snapshot, board: board)
    }

    private func runSettingsRestore(_ op: OperationModel, snapshot: Snapshot, port: SerialPortInfo) {
        let workflow = SettingsRestoreWorkflow(environment: environment, matrix: matrix, log: log.activityLog, events: op.eventHandler())
        let prompt = op.promptHandler()
        let diff = (try? String(contentsOf: snapshot.settingsURL, encoding: .utf8)) ?? ""
        op.wantsSafetyBackup = safetyBackup
        let safety = safetyProvider(for: op)
        op.task = Task {
            do {
                let rejected = try await workflow.run(diff: diff, sidecar: snapshot.sidecar, port: port, safety: safety, prompt: prompt)
                op.rejectedSettings = rejected
                reloadLibrary()
                op.succeed(rejected.isEmpty ? "All settings were applied and saved." : "Settings saved; \(rejected.count) line(s) were rejected by the firmware.")
            } catch {
                op.fail(FCError.wrap(error))
            }
        }
    }

    func enterDFU() {
        guard canEnterDFU, case .firmware(let port, _) = selectedBoard else { return }
        let op = makeOperation(kind: .enterDFU, steps: [.enterBootloader, .detectBootloader])
        operation = op
        let control = BootloaderControl(environment: environment, matrix: matrix, log: log.activityLog, events: op.eventHandler())
        let confirm = askBeforeDFU
        let board = selectedBoardStatus?.identity?.board ?? "the board"
        let knownIdentity = selectedBoardStatus?.identity
        op.task = Task {
            if confirm, !(await op.ask(.confirmBootloaderReboot(board: board))) {
                op.fail(.cancelled)
                return
            }
            do {
                let (device, kept) = try await control.enter(port: port, keepSettings: true)
                identityBeforeDFU = knownIdentity
                keptSettings = kept
                op.succeed("Bootloader \(device.usbID) is ready. Back up or restore firmware now, or flash with other tools.")
            } catch {
                op.fail(FCError.wrap(error))
            }
        }
    }

    func exitDFU() {
        guard canExitDFU, case .bootloader(let device, _, _) = selectedBoard else { return }
        let op = makeOperation(kind: .exitDFU, steps: [.restartFirmware])
        operation = op
        let control = BootloaderControl(environment: environment, matrix: matrix, log: log.activityLog, events: op.eventHandler())
        op.task = Task {
            do {
                if let identity = try await control.exit(device: device) {
                    op.succeed("\(identity.variant.displayName) \(identity.version) is running.")
                } else {
                    op.succeed("The bootloader was told to start the firmware.")
                }
            } catch {
                op.fail(FCError.wrap(error))
            }
        }
    }

    private func makeOperation(kind: OperationModel.Kind, steps: [WorkflowStep], startImmediately: Bool = true) -> OperationModel {
        let op = OperationModel(kind: kind, steps: steps, startImmediately: startImmediately)
        op.onFinish = { [weak self, weak op] in
            guard let self, let op else { return }
            // Boards that (re)appeared while the workflow owned the port still need identifying.
            for board in self.boards where self.boardStatus[board.id] == nil || self.boardStatus[board.id] == .identifying {
                self.identify(board)
            }
            // Enter/Exit DFU: the card shows the new state itself, so no lingering message.
            // A failure opens as an error sheet instead.
            if op.kind.isCompact {
                if case .failed(let error, _, _) = op.phase { self.presentedError = error }
                if self.operation === op { self.dismissOperation() }
            }
        }
        return op
    }

    func dismissOperation() {
        if let op = operation, !op.isFinished { return }
        operation = nil
        // Refresh identities that were skipped while the operation owned the port.
        for board in boards where boardStatus[board.id] == nil || boardStatus[board.id] == .identifying {
            identify(board)
        }
    }
}
