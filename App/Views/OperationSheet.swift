import FCKit
import SwiftUI

/// Snapshot / restore / apply-settings progress, shown as a sheet with a live step list.
struct OperationSheet: View {
    @Environment(AppModel.self) private var model
    @Bindable var operation: OperationModel
    @State private var confirmCancelWrite = false
    @State private var showLog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if case .configuring = operation.phase {
                snapshotOptions
            } else {
                stepList
                if !operation.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(operation.warnings, id: \.self) {
                            Label($0, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Color.themeAccent)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                result
            }
            if showLog {
                LogEntriesView()
                    .frame(height: 180)
                    .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 8))
                    .clipShape(.rect(cornerRadius: 8))
                    .transition(.opacity)
            }
            footer
        }
        .padding(24)
        .frame(width: 560)
        .interactiveDismissDisabled(!operation.isFinished)
        .sheet(item: Binding(get: { operation.pendingPrompt }, set: { _ in })) { pending in
            PromptView(pending: pending, operation: operation)
        }
        .sheet(item: Binding(get: { operation.manualGuide.map { ManualGuideItem(kind: $0) } }, set: { _ in })) { item in
            ManualBootloaderSheet(kind: item.kind, familyName: operation.manualGuideFamily, watching: true) { requestCancel() }
        }
        .alert("Stop writing the flash?", isPresented: $confirmCancelWrite) {
            Button("Keep Writing", role: .cancel) {}
            Button("Stop Anyway", role: .destructive) { operation.cancel() }
        } message: {
            Text("The board would be left without working firmware. It stays in bootloader mode, so you can retry the restore afterwards.")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title)
                .foregroundStyle(iconColor)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(title).font(.title2.weight(.semibold))
                if let snapshot = operation.snapshot {
                    Text(snapshot.baseName).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                } else if let identity = model.selectedBoardStatus?.identity {
                    Text("\(identity.variant.displayName) \(identity.version) · \(identity.board)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var title: String {
        switch operation.kind {
        case .snapshot: operation.isFullSnapshot ? "Back Up Firmware + Settings" : "Back Up Settings"
        case .restore: operation.keepsSettings ? "Restore Firmware Only" : "Restore Firmware + Settings"
        case .applySettings: "Restore Settings"
        default: operation.kind.title
        }
    }

    private var icon: String {
        switch operation.phase {
        case .succeeded: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .cancelled: "xmark.circle"
        default: operation.kind == .snapshot ? "camera.aperture" : "arrow.down.doc.fill"
        }
    }

    private var iconColor: Color {
        switch operation.phase {
        case .succeeded: Color.themeAccent
        case .failed: .red
        case .cancelled: .secondary
        default: Color.themeAccent
        }
    }

    private var snapshotOptions: some View {
        Form {
            Section {
                if operation.isFullSnapshot {
                    Label("Back up firmware + settings", systemImage: "memorychip.fill")
                        .font(.headline)
                        .foregroundStyle(Color.themeAccent)
                    Text("The board is in DFU mode, so the whole flash is read: the firmware and its settings, bit-exact. Afterwards the firmware is started to also save diff all and dump all as text.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let tool = model.missingToolForSelectedBoard {
                        InlineBanner(systemImage: "wrench.and.screwdriver", title: "\(tool.rawValue) is not installed",
                                     message: "Reading the flash needs it. Install it with: \(tool.installCommand)",
                                     actionTitle: "Check Again") { model.refreshTools() }
                    }
                } else {
                    Label("Back up settings", systemImage: "slider.horizontal.3")
                        .font(.headline)
                        .foregroundStyle(Color.neutralTint)
                    Text("Saves diff all, dump all and board info while the firmware runs. Firmware + settings are backed up in DFU mode.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if model.selectedBoardStatus?.family?.supportsFullSnapshot != false {
                        Button("Enter DFU Mode to Back Up Firmware + Settings") { model.switchToDFUForFirmwareBackup() }
                            .controlSize(.small)
                    }
                }
            }
            Picker("Folder", selection: $operation.group) {
                Text("Unfiled").tag(String?.none)
                ForEach(model.groups, id: \.self) { Text($0).tag(Optional($0)) }
            }
            TextField("Label", text: $operation.label, prompt: Text("e.g. before-filter-test"))
            TextField("Notes", text: $operation.notes, prompt: Text("Optional"), axis: .vertical)
                .lineLimit(3...6)
            LabeledContent("File name") {
                Group {
                    if let identity = model.selectedBoardStatus?.identity {
                        Text(SnapshotNaming.baseName(date: Date(), variant: identity.variant, version: identity.version,
                                                     board: identity.board, label: operation.label))
                    } else {
                        Text("Named after the firmware once it has been read")
                    }
                }
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(height: operation.isFullSnapshot && model.missingToolForSelectedBoard != nil ? 440 : 370)
    }

    private var stepList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(operation.steps) { state in
                StepRow(state: state)
            }
        }
        .animation(.snappy, value: operation.steps)
    }

    @ViewBuilder
    private var result: some View {
        switch operation.phase {
        case .succeeded(let message):
            InlineBanner(systemImage: "checkmark.seal.fill", title: "Done", message: message, tint: Color.themeAccent)
            if !operation.rejectedSettings.isEmpty {
                DisclosureGroup("Rejected lines (\(operation.rejectedSettings.count))") {
                    Text(operation.rejectedSettings.joined(separator: "\n"))
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .failed(let error, _, let command):
            ErrorDetailView(error: error, manualCommand: command)
                .padding(12)
                .glassEffect(.regular.tint(.red.opacity(0.08)), in: .rect(cornerRadius: 14))
        case .cancelled:
            Text("Cancelled. The board was left as it was.").foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    private var footer: some View {
        HStack {
            Button(showLog ? "Hide Log" : "Show Log") { withAnimation(.snappy) { showLog.toggle() } }
                .buttonStyle(.link)
            Spacer()
            switch operation.phase {
            case .configuring:
                Button("Cancel", role: .cancel) { model.operation = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Back Up") { model.startSnapshot(operation) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(operation.isFullSnapshot && model.missingToolForSelectedBoard != nil)
            case .running:
                Button("Cancel", role: .cancel) { requestCancel() }
                    .keyboardShortcut(.cancelAction)
            case .failed(_, let retry, _):
                if retry && operation.kind == .restore {
                    Button("Retry") { model.retryRestore(operation) }
                }
                Button("Close") { model.dismissOperation() }
                    .keyboardShortcut(.defaultAction)
            case .succeeded, .cancelled:
                if let snapshot = operation.resultSnapshot {
                    Button("Show in Finder") { model.reveal([snapshot]) }
                }
                if offersEditedSettings {
                    Button("Later") { model.dismissOperation() }
                    Button("Apply Edited Settings") { model.applyEditedSettings(after: operation) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.glassProminent)
                        .disabled(!model.canRestoreSettings)
                        .help(model.canRestoreSettings ? "Restore this backup's edited settings onto the board"
                                                       : "Waiting for the board to start…")
                } else {
                    Button("Done") { model.dismissOperation() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.glassProminent)
                }
            }
        }
    }

    /// A firmware restore of an edited copy finished: its edited settings still need applying.
    private var offersEditedSettings: Bool {
        guard operation.kind == .restore, case .succeeded = operation.phase, let snapshot = operation.snapshot else { return false }
        return snapshot.sidecar.editedFrom != nil && !operation.keepsSettings
    }

    private func requestCancel() {
        if operation.writeInProgress {
            confirmCancelWrite = true
        } else {
            operation.cancel()
        }
    }
}

struct StepRow: View {
    let state: OperationModel.StepState

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                switch state.status {
                case .pending: Image(systemName: "circle").foregroundStyle(.tertiary)
                case .running: ProgressView().controlSize(.small)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.themeAccent)
                case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
            }
            .frame(width: 18, height: 18)
            .transition(.scale.combined(with: .opacity))

            VStack(alignment: .leading, spacing: 4) {
                Text(state.step.title)
                    .font(.body.weight(state.status == .running ? .semibold : .regular))
                    .foregroundStyle(state.status == .pending ? .secondary : .primary)
                if let progress = state.progress {
                    ProgressView(value: progress) {
                        EmptyView()
                    } currentValueLabel: {
                        Text(progress, format: .percent.precision(.fractionLength(0))).font(.caption.monospacedDigit())
                    }
                    .animation(.linear(duration: 0.2), value: progress)
                }
                if let detail = state.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityStatus)
    }

    private var accessibilityStatus: String {
        switch state.status {
        case .pending: "Pending"
        case .running: state.progress.map { "In progress, \(Int($0 * 100)) percent" } ?? "In progress"
        case .done: "Done"
        case .skipped: "Skipped"
        case .failed: "Failed"
        }
    }
}
