import FCKit
import SwiftUI

/// "Connected device" card in the sidebar.
struct DeviceCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.boards.count > 1 {
                Picker("Board", selection: Binding(get: { model.selectedBoardID }, set: { model.selectedBoardID = $0 })) {
                    ForEach(model.boards) { board in
                        Text(title(for: board)).tag(Optional(board.id))
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }

            if (switching && model.selectedBoard == nil) || selectedIsConnecting, let board = lastBoard {
                // The board re-enumerates while switching modes or is still being identified:
                // keep showing the last complete view so the card doesn't jump.
                content(for: board, status: lastStatus)
            } else if let board = model.selectedBoard {
                content(for: board, status: model.boardStatus[board.id])
                    .transition(.opacity)
            } else {
                emptyState.transition(.opacity)
            }
        }
        .card(padding: 14)
        .background {
            if let op = model.operation, op.kind.isCompact {
                CompactOperationSheets(operation: op)
            }
        }
        .onChange(of: model.selectedBoardID, initial: true) { _, _ in rememberBoard() }
        .onChange(of: model.selectedBoardStatus) { _, _ in rememberBoard() }
        .overlay(alignment: .top) {
            // Thin accent line in the firmware's (or DFU) colour.
            UnevenRoundedRectangle(topLeadingRadius: ThemeStore.shared.theme.cornerRadius, topTrailingRadius: ThemeStore.shared.theme.cornerRadius, style: .continuous)
                .fill(tint)
                .frame(height: 3)
                .padding(.horizontal, 0.5)
                .opacity(tint == .clear ? 0 : 1)
        }
        .animation(.snappy, value: model.selectedBoardID)
        .animation(.snappy, value: model.selectedBoardStatus)
    }

    private var tint: Color {
        model.selectedBoardStatus?.identity?.variant.accent ?? (model.selectedBoard?.isBootloader == true ? Color.themeAccent : .clear)
    }

    private func title(for board: ConnectedBoard) -> String {
        switch model.boardStatus[board.id] {
        case .ready(let identity, _): "\(identity.variant.rawValue) · \(identity.board)"
        default:
            switch board {
            case .firmware(let port, _): (port.path as NSString).lastPathComponent
            case .bootloader(let device, _, _): "Bootloader \(device.usbID)"
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                IconTile(systemImage: "cable.connector.slash", tint: .gray, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("No flight controller").font(.headline)
                    Text("Waiting for USB…").font(.callout).foregroundStyle(Color.subtle)
                }
            }
            Text("Plug in a Betaflight or INAV board over USB. If nothing shows up, try another cable — many USB cables only charge.")
                .font(.callout)
                .foregroundStyle(Color.subtle)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            if model.simulationEnabled {
                Text("Simulation mode is on: use Device ▸ Connect Simulated Board.")
                    .font(.caption)
                    .foregroundStyle(Color.themeAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func content(for board: ConnectedBoard, status: BoardStatus?) -> some View {
        switch (board, status) {
        case (.firmware, .ready(let identity, let family)):
            ready(identity: identity, family: family)
        case (.firmware(let port, _), .busy(let error)):
            header(mode: .busy, title: (port.path as NSString).lastPathComponent)
            InlineBanner(systemImage: "lock.fill", title: error.title, message: error.message + " " + (error.recovery ?? ""),
                         tint: Color.themeAccent, actionTitle: "Retry") { model.identify(board) }
        case (.firmware(let port, _), .notResponding(let reason)):
            header(mode: .notResponding, title: (port.path as NSString).lastPathComponent)
            Text(reason).font(.callout).foregroundStyle(Color.subtle).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Retry") { model.identify(board) }
                Button("Enter DFU Manually…") { showManualGuide = true }
            }
            .controlSize(.small)
        case (.firmware(let port, _), _):
            header(mode: .identifying, title: (port.path as NSString).lastPathComponent)
            ProgressView().controlSize(.small)
        case (.bootloader(let device, let backend, _), let status):
            bootloader(device: device, backend: backend, families: status.flatMap { if case .bootloader(_, let f) = $0 { f } else { nil } } ?? [])
        }

    }

    @State private var lastBoard: ConnectedBoard?
    @State private var lastStatus: BoardStatus?

    private func rememberBoard() {
        guard let board = model.selectedBoard else { return }
        switch model.boardStatus[board.id] {
        case .ready?, .bootloader?:
            lastBoard = board
            lastStatus = model.boardStatus[board.id]
        default:
            break  // keep the last complete view while connecting
        }
    }

    /// A firmware board that appeared but hasn't been identified yet.
    private var selectedIsConnecting: Bool {
        guard case .firmware? = model.selectedBoard else { return false }
        switch model.selectedBoardStatus {
        case nil, .identifying?: return true
        default: return false
        }
    }

    /// Enter / Exit DFU is running.
    private var switching: Bool {
        guard let op = model.operation, op.kind.isCompact else { return false }
        return !op.isFinished
    }

    /// The mode pill, replaced by live progress while switching modes.
    @ViewBuilder
    private func modePill(_ pill: Pill) -> some View {
        if switching || selectedIsConnecting {
            let text = model.operation.map { switching ? Self.switchingText($0) : "Connecting…" } ?? "Connecting…"
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(text).font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(Color.subtle)
            .background(.secondary.opacity(0.14), in: .capsule)
            .fixedSize()
            .accessibilityLabel(text)
        } else {
            pill
        }
    }

    static func switchingText(_ op: OperationModel) -> String {
        if op.manualGuide != nil { return "Waiting for manual DFU entry…" }
        switch op.currentStep?.step {
        case .enterBootloader: return "Rebooting into DFU…"
        case .detectBootloader: return "Waiting for bootloader…"
        case .restartFirmware: return "Starting firmware…"
        default: return "Working…"
        }
    }

    @State private var showManualGuide = false

    private func header(mode: ModeBadge.Mode, title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
            ModeBadge(mode: mode)
        }
        .sheet(isPresented: $showManualGuide) {
            ManualBootloaderSheet(kind: .bootButton, familyName: nil, watching: false) { showManualGuide = false }
        }
    }

    private func ready(identity: FirmwareIdentity, family: MCUFamily?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                IconTile(systemImage: identity.variant.symbol, tint: identity.variant.accent, size: 40)
                VStack(alignment: .leading, spacing: 5) {
                    Text(identity.board).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    FirmwareBadge(variant: identity.variant, version: identity.version)
                }
                Spacer(minLength: 0)
            }
            modePill(Pill(text: "Firmware running", systemImage: "circle.fill", tint: Color.neutralTint))
                .accessibilityLabel("Mode: firmware running")
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                // Target names can be long (e.g. BETAFPVMATRIX_3IN1): give them the full width.
                GridRow {
                    Fact(label: "Target", value: identity.targetName).gridCellColumns(2)
                }
                GridRow {
                    Fact(label: "MCU", value: identity.mcuName ?? model.libraryMCU(for: identity) ?? family?.name ?? "Detected in DFU")
                    Fact(label: "Git", value: identity.gitHash, monospaced: true)
                }
                GridRow {
                    Fact(label: "Built", value: identity.buildDate).gridCellColumns(2)
                }
            }

            actionSection(title: "Settings", systemImage: "slider.horizontal.3", tint: Color.neutralTint,
                          backUp: model.backUpSettings, canBackUp: model.canBackUpSettings,
                          backUpHelp: "Back up this board's settings: diff all, dump all and board info (⌘N)",
                          restore: model.restoreSettings, canRestore: model.canRestoreSettings,
                          restoreProblem: model.settingsRestoreProblem,
                          restoreHelp: "Restore the selected snapshot's settings onto this board (⌘R)")

            Divider().padding(.vertical, 2)

            if let family, !family.supportsFullSnapshot {
                Label("Firmware backups aren't possible on \(family.name): its flash can't be read.", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(Color.subtle)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            } else {
                Label("Firmware + settings are backed up and restored in DFU mode:", systemImage: "memorychip")
                    .font(.callout)
                    .foregroundStyle(Color.subtle)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }

            Button {
                model.enterDFU()
            } label: {
                Label("Enter DFU Mode", systemImage: "arrow.down.to.line.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass).tint(nil)
            .controlSize(.large)
            .disabled(!model.canEnterDFU)
            .help("Reboot the flight controller into its bootloader (⌘D)")
        }
    }

    private func bootloader(device: USBDeviceInfo, backend: BackendKind?, families: [MCUFamily]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                IconTile(systemImage: "memorychip.fill", tint: Color.themeAccent, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.identityBeforeDFU?.board
                         ?? (families.count == 1 ? families[0].name : (families.first?.bootloader.name ?? "Bootloader")))
                        .font(.title3.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    if let installed = model.identityBeforeDFU {
                        FirmwareBadge(variant: installed.variant, version: installed.version)
                            .help("Firmware installed on the board (it starts again when you leave DFU mode)")
                    } else {
                        Text(families.first?.bootloader.name ?? device.usbID.description)
                            .font(.callout).foregroundStyle(Color.subtle).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            modePill(Pill(text: "DFU mode · \(device.usbID)", systemImage: "circle.fill", tint: Color.themeAccent))
                .accessibilityLabel("Mode: bootloader")
            if backend == nil || backend == .settingsOnly {
                Text("FC Snapshot can't talk to this bootloader. Unplug and replug the board to start the firmware.")
                    .font(.callout).foregroundStyle(Color.subtle)
            }
            actionSection(title: "Firmware + Settings", systemImage: "memorychip.fill", tint: Color.themeAccent,
                          backUp: model.backUpFirmware, canBackUp: model.canBackUpFirmware,
                          backUpHelp: "Back up the whole flash: firmware and settings, bit-exact (⇧⌘N)",
                          restore: model.restoreFirmware, canRestore: model.canRestoreFirmware,
                          restoreProblem: model.firmwareRestoreProblem,
                          restoreHelp: "Write the selected snapshot's firmware + settings to this board (⇧⌘R)")

            firmwareOnlyButton

            Divider().padding(.vertical, 2)

            Button {
                model.exitDFU()
            } label: {
                Label("Exit DFU Mode", systemImage: "arrow.uturn.backward.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass).tint(nil)
            .controlSize(.large)
            .disabled(!model.canExitDFU)
            .help("Leave DFU mode and start the firmware again (⌘D)")
        }
    }

    /// "Restore Firmware Only": writes the firmware, keeps the board's own settings.
    @ViewBuilder
    private var firmwareOnlyButton: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                model.restoreFirmwareOnly()
            } label: {
                Label("Restore Firmware Only", systemImage: "cpu")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass).tint(nil)
            .disabled(!model.canRestoreFirmwareOnly)
            .help(model.firmwareOnlyRestoreProblem
                  ?? "Write the selected snapshot's firmware, then put this board's current settings back")
            // The pair above already explains snapshot-level problems; only add the settings-specific reason.
            if model.selectedSnapshot != nil, model.firmwareRestoreProblem == nil, let problem = model.firmwareOnlyRestoreProblem {
                Label(problem, systemImage: "info.circle")
                    .font(.callout).foregroundStyle(Color.subtle)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Keeps this board's current settings.")
                    .font(.callout).foregroundStyle(Color.subtle)
            }
        }
    }

    /// A titled pair of Back Up / Restore buttons. Explains why Restore is unavailable for the selected snapshot.
    private func actionSection(title: String, systemImage: String, tint: Color,
                               backUp: @escaping () -> Void, canBackUp: Bool, backUpHelp: String,
                               restore: @escaping () -> Void, canRestore: Bool, restoreProblem: String?,
                               restoreHelp: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(title).font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: systemImage).foregroundStyle(tint)
            }
            HStack(spacing: 8) {
                Button(action: backUp) {
                    Label("Back Up", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .disabled(!canBackUp)
                .help(backUpHelp)
                .accessibilityLabel("Back up \(title.lowercased())")

                Button(action: restore) {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass).tint(nil)
                .disabled(!canRestore)
                .help(restoreProblem ?? restoreHelp)
                .accessibilityLabel("Restore \(title.lowercased())")
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)

            if model.selectedSnapshot == nil {
                Text("Select a snapshot in the list to restore it.")
                    .font(.callout).foregroundStyle(Color.subtle)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            } else if let restoreProblem, !model.isBusy {
                Label(restoreProblem, systemImage: "nosign")
                    .font(.callout).foregroundStyle(Color.themeAccent)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(Color.subtle)
            Text(value.isEmpty ? "—" : value).textSelection(.enabled).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

/// Sheets that Enter/Exit DFU may need (manual DFU guide, confirmation); takes no space in the card.
struct CompactOperationSheets: View {
    let operation: OperationModel

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .sheet(item: Binding(get: { operation.manualGuide.map { ManualGuideItem(kind: $0) } }, set: { _ in })) { item in
                ManualBootloaderSheet(kind: item.kind, familyName: operation.manualGuideFamily, watching: true) { operation.cancel() }
            }
            .sheet(item: Binding(get: { operation.pendingPrompt }, set: { _ in })) { pending in
                PromptView(pending: pending, operation: operation)
            }
    }
}

struct ManualGuideItem: Identifiable {
    let kind: ManualEntryKind
    var id: String { kind.rawValue }
}
