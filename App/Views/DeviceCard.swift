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

            if let board = model.selectedBoard {
                content(for: board, status: model.boardStatus[board.id])
                    .transition(.blurReplace)
            } else {
                emptyState.transition(.blurReplace)
                if let op = model.operation, op.kind.isCompact {
                    DFUStatusView(operation: op)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(tint.opacity(0.10)), in: .rect(cornerRadius: 18))
        .animation(.snappy, value: model.selectedBoardID)
        .animation(.snappy, value: model.selectedBoardStatus)
    }

    private var tint: Color {
        model.selectedBoardStatus?.identity?.variant.accent ?? (model.selectedBoard?.isBootloader == true ? .orange : .clear)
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
        VStack(alignment: .leading, spacing: 6) {
            Label("No flight controller", systemImage: "cable.connector.slash")
                .font(.headline)
            Text("Plug in a Betaflight or INAV board over USB. If nothing shows up, try another cable — many USB cables only charge.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            if model.simulationEnabled {
                Text("Simulation mode is on: use Device ▸ Connect Simulated Board.")
                    .font(.caption)
                    .foregroundStyle(.orange)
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
                         tint: .yellow, actionTitle: "Retry") { model.identify(board) }
        case (.firmware(let port, _), .notResponding(let reason)):
            header(mode: .notResponding, title: (port.path as NSString).lastPathComponent)
            Text(reason).font(.callout).foregroundStyle(.secondary).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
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

        if let op = model.operation, op.kind.isCompact {
            DFUStatusView(operation: op)
        }
    }

    @State private var showManualGuide = false

    private func header(mode: ModeBadge.Mode, title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
            ModeBadge(mode: mode)
        }
        .sheet(isPresented: $showManualGuide) {
            ManualBootloaderSheet(kind: .bootButton, familyName: nil, watching: false) { showManualGuide = false }
        }
    }

    private func ready(identity: FirmwareIdentity, family: MCUFamily?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: identity.variant.symbol)
                    .foregroundStyle(identity.variant.accent)
                    .font(.title2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(identity.board).font(.title3.weight(.semibold)).lineLimit(1)
                    HStack(spacing: 6) {
                        VariantBadge(variant: identity.variant)
                        Text(identity.version).font(.callout.monospacedDigit())
                    }
                }
            }
            ModeBadge(mode: .firmware)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                row("Target", identity.targetName)
                row("MCU", identity.mcuName ?? family?.name ?? "Detected in bootloader")
                row("Git", identity.gitHash)
                row("Built", identity.buildDateTime)
            }
            .font(.caption)

            actionSection(title: "Settings", systemImage: "slider.horizontal.3", tint: .purple,
                          backUp: model.backUpSettings, canBackUp: model.canBackUpSettings,
                          backUpHelp: "Back up this board's settings: diff all, dump all and board info (⌘N)",
                          restore: model.restoreSettings, canRestore: model.canRestoreSettings,
                          restoreProblem: model.settingsRestoreProblem,
                          restoreHelp: "Restore the selected snapshot's settings onto this board (⌘R)")

            Divider().padding(.vertical, 2)

            if let family, !family.supportsFullSnapshot {
                Label("Firmware backups aren't possible on \(family.name): its flash can't be read.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            } else {
                Label("Firmware + settings are backed up and restored in DFU mode:", systemImage: "memorychip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }

            Button {
                model.enterDFU()
            } label: {
                Label("Enter DFU Mode", systemImage: "arrow.down.to.line.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .tint(.orange)
            .controlSize(.large)
            .disabled(!model.canEnterDFU)
            .help("Reboot the flight controller into its bootloader (⌘D)")
        }
    }

    private func bootloader(device: USBDeviceInfo, backend: BackendKind?, families: [MCUFamily]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "memorychip").font(.title2).foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(families.count == 1 ? families[0].name : (families.first?.bootloader.name ?? "Bootloader"))
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    Text(device.usbID.description).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            ModeBadge(mode: .bootloader)
            if let product = device.productName {
                Text(product).font(.caption).foregroundStyle(.secondary)
            }
            if backend == nil || backend == .settingsOnly {
                Text("FC Snapshot can't talk to this bootloader. Unplug and replug the board to start the firmware.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            actionSection(title: "Firmware + Settings", systemImage: "memorychip.fill", tint: .green,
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
                Label("Exit DFU / Reboot to Firmware", systemImage: "arrow.uturn.backward.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .tint(.green)
            .controlSize(.large)
            .disabled(!model.canExitDFU)
            .help("Start the firmware from bootloader mode (⌘D)")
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
            .buttonStyle(.glass)
            .disabled(!model.canRestoreFirmwareOnly)
            .help(model.firmwareOnlyRestoreProblem
                  ?? "Write the selected snapshot's firmware, then put this board's current settings back")
            // The pair above already explains snapshot-level problems; only add the settings-specific reason.
            if model.selectedSnapshot != nil, model.firmwareRestoreProblem == nil, let problem = model.firmwareOnlyRestoreProblem {
                Label(problem, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Keeps this board's current settings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// A titled pair of Back Up / Restore buttons. Explains why Restore is unavailable for the selected snapshot.
    private func actionSection(title: String, systemImage: String, tint: Color,
                               backUp: @escaping () -> Void, canBackUp: Bool, backUpHelp: String,
                               restore: @escaping () -> Void, canRestore: Bool, restoreProblem: String?,
                               restoreHelp: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title.uppercased(), systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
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
                .disabled(!canRestore)
                .help(restoreProblem ?? restoreHelp)
                .accessibilityLabel("Restore \(title.lowercased())")
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)

            if model.selectedSnapshot == nil {
                Text("Select a snapshot in the list to restore it.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let restoreProblem, !model.isBusy {
                Label(restoreProblem, systemImage: "nosign")
                    .font(.caption).foregroundStyle(.orange)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value.isEmpty ? "—" : value).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// Live status of Enter/Exit DFU (rebooting → waiting for bootloader → detected).
struct DFUStatusView: View {
    @Environment(AppModel.self) private var model
    let operation: OperationModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch operation.phase {
            case .running, .configuring:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(statusText).font(.callout)
                }
            case .succeeded(let message):
                Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            case .failed(let error, _, _):
                Label(error.message, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.callout)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            case .cancelled:
                Label("Cancelled", systemImage: "xmark.circle").foregroundStyle(.secondary).font(.callout)
            }
            if operation.isFinished {
                Button("Dismiss") { model.dismissOperation() }.controlSize(.small)
            }
        }
        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        .padding(.top, 4)
        .sheet(item: Binding(get: { operation.manualGuide.map { ManualGuideItem(kind: $0) } }, set: { _ in })) { item in
            ManualBootloaderSheet(kind: item.kind, familyName: operation.manualGuideFamily, watching: true) { operation.cancel() }
        }
        .sheet(item: Binding(get: { operation.pendingPrompt }, set: { _ in })) { pending in
            PromptView(pending: pending, operation: operation)
        }
    }

    private var statusText: String {
        switch operation.currentStep?.step {
        case .enterBootloader: "Rebooting…"
        case .detectBootloader: "Waiting for bootloader…"
        case .restartFirmware: "Starting firmware…"
        default: "Working…"
        }
    }
}

struct ManualGuideItem: Identifiable {
    let kind: ManualEntryKind
    var id: String { kind.rawValue }
}
