import FCKit
import SwiftUI

/// Receives files opened from Finder (double-clicked `.fcsnap` files).
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel? {
        didSet { flush() }
    }
    private var pending: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        pending += urls
        flush()
    }

    private func flush() {
        guard let model, !pending.isEmpty else { return }
        let urls = pending
        pending = []
        MainActor.assumeIsolated { model.importFiles(urls) }
    }
}

@main
struct FCSnapshotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    init() {
        ThemeStore.applySystemAccent()
    }

    var body: some Scene {
        Window("FC Snapshot", id: "main") {
            ContentView()
                .environment(model)
                .themed()
                .onAppear { appDelegate.model = model }
        }
        .defaultSize(width: 1240, height: 780)
        .commands { AppCommands(model: model) }

        Window("About FC Snapshot", id: "about") {
            AboutView()
                .themed()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView()
                .environment(model)
                .themed()
        }

        MenuBarExtra(isInserted: Binding(get: { model.showMenuBarExtra }, set: { model.showMenuBarExtra = $0 })) {
            MenuBarContent()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
        }
        .menuBarExtraStyle(.menu)
    }
}

struct AppCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About FC Snapshot") { openWindow(id: "about") }
        }

        CommandGroup(replacing: .newItem) {
            Button("Back Up Settings") { model.backUpSettings() }
                .keyboardShortcut("n")
                .disabled(!model.canBackUpSettings)
            Button("Restore Settings") { model.restoreSettings() }
                .keyboardShortcut("r")
                .disabled(!model.canRestoreSettings)
            Divider()
            Button("Back Up Firmware + Settings") { model.backUpFirmware() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!model.canBackUpFirmware)
            Button("Restore Firmware + Settings") { model.restoreFirmware() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!model.canRestoreFirmware)
            Button("Restore Firmware Only (Keep Settings)") { model.restoreFirmwareOnly() }
                .keyboardShortcut("r", modifiers: [.command, .option, .shift])
                .disabled(!model.canRestoreFirmwareOnly)
            Divider()
            Button("Import…") { model.chooseSettingsFileToImport() }
                .keyboardShortcut("i")
                .disabled(model.libraryURL == nil)
            Button("Export Snapshot…") { if let s = model.selectedSnapshot { model.exportSnapshot(s) } }
                .keyboardShortcut("e")
                .disabled(model.selectedSnapshot == nil)
            Button("Check Library…") { model.checkLibrary() }
                .disabled(model.libraryURL == nil)
            Divider()
            Button("Upload to GitHub") { model.uploadToGitHub(model.selectedSnapshots) }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(!model.canUploadToGitHub || model.selectedSnapshots.isEmpty)
            Button("Import from GitHub…") { model.showGitHubImport = true }
                .disabled(model.libraryURL == nil || !model.gitHubIsConfigured)
            Button("Choose Library Folder…") { model.chooseLibraryFolder() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
        }

        CommandMenu("Device") {
            if model.selectedBoard?.isBootloader == true {
                Button("Exit DFU / Reboot to Firmware") { model.exitDFU() }
                    .keyboardShortcut("d")
                    .disabled(!model.canExitDFU)
            } else {
                Button("Enter DFU Mode") { model.enterDFU() }
                    .keyboardShortcut("d")
                    .disabled(!model.canEnterDFU)
            }
            Divider()
            if !model.missingTools.isEmpty && !model.simulationEnabled {
                Button("Install Flash Tools…") { model.showToolsOnboarding = true }
                Divider()
            }
            if model.simulationEnabled {
                Menu("Connect Simulated Board") {
                    ForEach(SimulatedBoardProfile.all) { profile in
                        Button(profile.displayName) { model.connectSimulatedBoard(profile) }
                    }
                    Divider()
                    ForEach(SimulatedBoardProfile.all) { profile in
                        Button("\(profile.displayName) — in bootloader") { model.connectSimulatedBoard(profile, inBootloader: true) }
                    }
                }
                Button("Disconnect Simulated Board") { model.disconnectSimulatedBoard() }
                    .disabled(model.boards.isEmpty)
            }
            Toggle("Simulation Mode", isOn: Binding(get: { model.simulationEnabled }, set: { model.simulationEnabled = $0 }))
        }

        CommandGroup(after: .textEditing) {
            Button("Find Snapshots") { model.searchFocusRequest += 1 }
                .keyboardShortcut("f")
        }

        CommandGroup(after: .sidebar) {
            Button(model.showLog ? "Hide Log" : "Show Log") { model.showLog.toggle() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Divider()
            Picker("Theme", selection: Binding(get: { ThemeStore.shared.theme }, set: { ThemeStore.shared.theme = $0 })) {
                ForEach(AppTheme.allCases) { theme in
                    Text(theme.name).tag(theme)
                }
            }
            if ThemeStore.shared.systemAccentPending {
                Button("Relaunch to Update Sidebar Colour") { relaunchApp() }
            }
        }
    }
}
