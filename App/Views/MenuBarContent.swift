import FCKit
import SwiftUI

/// The menu bar helper: connected board, one-click DFU and backups, open the window.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(statusLine)
        if model.simulationEnabled {
            Text("Simulation mode")
        }
        Divider()
        if model.selectedBoard?.isBootloader == true {
            Button("Back Up Firmware + Settings…") { inWindow { model.backUpFirmware() } }
                .disabled(!model.canBackUpFirmware)
            Button("Exit DFU / Reboot to Firmware") { model.exitDFU() }
                .disabled(!model.canExitDFU)
        } else {
            Button("Back Up Settings…") { inWindow { model.backUpSettings() } }
                .disabled(!model.canBackUpSettings)
            Button("Enter DFU Mode") { model.enterDFU() }
                .disabled(!model.canEnterDFU)
        }
        Divider()
        Button("Open FC Snapshot") { inWindow {} }
        Button("Quit FC Snapshot") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var statusLine: String {
        guard let board = model.selectedBoard else { return "No flight controller connected" }
        switch model.boardStatus[board.id] {
        case .ready(let identity, _)?: return "\(identity.board) · \(identity.variant.rawValue) \(identity.version) — firmware running"
        case .bootloader?: return "Board in DFU mode (\(board.usbID?.description ?? "bootloader"))"
        case .busy?: return "Board busy — close the Configurator"
        case .notResponding?: return "Board not responding"
        default: return "Connecting…"
        }
    }

    /// Brings the main window forward, then runs the action (sheets need the window).
    private func inWindow(_ action: @escaping () -> Void) {
        openWindow(id: "main")
        NSApp.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: action)
    }
}

/// Menu bar icon reflecting the board's state.
struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Image(systemName: symbol)
            .accessibilityLabel("FC Snapshot")
    }

    private var symbol: String {
        guard let board = model.selectedBoard else { return "cpu" }
        if board.isBootloader { return "arrow.down.circle.fill" }
        if model.isBusy { return "arrow.triangle.2.circlepath" }
        return "cpu.fill"
    }
}
