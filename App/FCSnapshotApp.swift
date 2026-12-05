import FCKit
import SwiftUI

@main
struct FCSnapshotApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("FC Snapshot", id: "main") {
            ContentView()
                .environment(model)
        }
        .defaultSize(width: 1240, height: 780)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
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
            Button("Import Settings File…") { model.chooseSettingsFileToImport() }
                .keyboardShortcut("i")
                .disabled(model.libraryURL == nil)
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
        }
    }
}
