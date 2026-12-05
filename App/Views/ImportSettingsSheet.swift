import FCKit
import SwiftUI
import UniformTypeIdentifiers

/// A settings file chosen for import, with what could be read from it.
struct PendingImport: Identifiable {
    let id = UUID()
    let fileName: String
    let fileDate: Date
    let parsed: ParsedSettingsFile
}

/// Turns an existing `diff all` / `dump all` file into a settings snapshot.
struct ImportSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let pending: PendingImport

    @State private var variant: FirmwareVariant
    @State private var version: String
    @State private var board: String
    @State private var mcu: String
    @State private var date: Date
    @State private var label = ""
    @State private var notes = ""
    @State private var group: String?

    init(pending: PendingImport) {
        self.pending = pending
        let p = pending.parsed
        _variant = State(initialValue: p.variant ?? .betaflight)
        _version = State(initialValue: p.version ?? "")
        _board = State(initialValue: p.board ?? "")
        _mcu = State(initialValue: p.mcu ?? "")
        _date = State(initialValue: pending.fileDate)
    }

    private var connected: FirmwareIdentity? { model.selectedBoardStatus?.identity }
    private var isValid: Bool { !board.trimmingCharacters(in: .whitespaces).isEmpty && !version.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Import Settings File", systemImage: "doc.badge.plus")
                .font(.title2.weight(.semibold))
            Text("Saves **\(pending.fileName)** as a settings snapshot in your library. It can then be viewed and restored like any other settings backup.")
                .fixedSize(horizontal: false, vertical: true)

            if pending.parsed.version == nil {
                missingVersionBanner
            }

            form

            Text("Restore Settings only works on a board with this exact board name and firmware type.")
                .font(.caption)
                .foregroundStyle(.secondary)

            preview

            buttons
        }
        .padding(24)
        .frame(width: 600)
    }

    @ViewBuilder
    private var missingVersionBanner: some View {
        let message = "The file has no “# version” header, so firmware, version and board have to be filled in by hand."
        if connected != nil {
            InlineBanner(systemImage: "questionmark.circle", title: "No version line found", message: message,
                         tint: Color.themeAccent, actionTitle: "Use Connected Board", action: { useConnectedBoard() })
        } else {
            InlineBanner(systemImage: "questionmark.circle", title: "No version line found", message: message, tint: Color.themeAccent)
        }
    }

    private var form: some View {
            Form {
                LabeledContent("Contents") {
                    Text(pending.parsed.kind == .diff ? "diff (changed settings)" : "dump (all settings)")
                }
                Picker("Firmware", selection: $variant) {
                    Text("Betaflight").tag(FirmwareVariant.betaflight)
                    Text("INAV").tag(FirmwareVariant.inav)
                }
                TextField("Version", text: $version, prompt: Text("e.g. 4.5.1"))
                TextField("Board name", text: $board, prompt: Text("e.g. SPEEDYBEEF405V4"))
                TextField("MCU", text: $mcu, prompt: Text("Optional, e.g. STM32F405"))
                Picker("Folder", selection: $group) {
                    Text("Unfiled").tag(String?.none)
                    ForEach(model.groups, id: \.self) { Text($0).tag(Optional($0)) }
                }
                DatePicker("Taken", selection: $date)
                TextField("Label", text: $label, prompt: Text("Optional"))
                TextField("Notes", text: $notes, prompt: Text("Optional"), axis: .vertical)
                    .lineLimit(2...4)
            }
            .formStyle(.grouped)
            .frame(height: 420)
            .onAppear { group = model.defaultGroupForNew }
    }

    private var previewText: String {
        pending.parsed.text.split(separator: "\n", omittingEmptySubsequences: false).prefix(60).joined(separator: "\n")
    }

    private var preview: some View {
            DisclosureGroup("Preview") {
                ScrollView {
                    Text(previewText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 140)
                .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 8))
            }
    }

    private var buttons: some View {
            HStack {
                if connected != nil && pending.parsed.version != nil {
                    Button("Use Connected Board") { useConnectedBoard() }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Import") {
                    model.importSettings(pending, variant: variant, version: version, board: board, mcu: mcu,
                                         date: date, label: label, notes: notes, group: group)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(!isValid)
            }
    }

    private func useConnectedBoard() {
        guard let identity = connected else { return }
        variant = identity.variant
        version = identity.version
        board = identity.board
        mcu = identity.mcuName ?? ""
    }
}
