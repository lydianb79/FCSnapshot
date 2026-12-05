import FCKit
import SwiftUI

struct SnapshotDetailView: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    @State private var notes = ""
    @State private var diff = ""
    @State private var diffSearch = ""
    @State private var renaming = false
    @State private var isEditing = false
    @State private var editedText = ""
    @State private var savingEdit = false
    @State private var confirmDiscard = false

    var body: some View {
        let s = snapshot.sidecar
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(s)
                if let original = s.editedFrom {
                    InlineBanner(systemImage: "pencil.circle.fill", title: "Edited copy",
                                 message: s.kind == .full
                                    ? "Settings edited from \(original). The firmware image still holds the original settings: after restoring the firmware, apply the edited settings (the app offers this)."
                                    : "Settings edited from \(original). The original is unchanged.",
                                 tint: .blue)
                }
                if let reason = s.settingsOnlyReason, s.kind == .settingsOnly {
                    InlineBanner(systemImage: "info.circle.fill", title: "Settings snapshot", message: reason, tint: .purple)
                }
                metadata(s)
                notesEditor
                diffViewer
            }
            .padding(20)
            .frame(maxWidth: 1200, alignment: .leading)
        }
        .task(id: snapshot.id) {
            notes = snapshot.sidecar.notes
            diff = await Task.detached { [url = snapshot.settingsURL] in
                (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            }.value
        }
        .onDisappear { model.updateNotes(snapshot, notes: notes) }
        .sheet(isPresented: $savingEdit) {
            SaveEditedCopySheet(snapshot: snapshot) { label, notes in
                model.saveEditedCopy(of: snapshot, settingsText: editedText, label: label, notes: notes)
                isEditing = false
                savingEdit = false
            }
        }
        .confirmationDialog("Discard your changes?", isPresented: $confirmDiscard) {
            Button("Discard Changes", role: .destructive) { isEditing = false }
        } message: {
            Text("The edited settings haven't been saved. The original stays as it is either way.")
        }
        .sheet(isPresented: $renaming) {
            RenameSheet(snapshot: snapshot) { label in
                model.rename(snapshot, label: label)
                renaming = false
            }
        }
    }

    private func header(_ s: SnapshotSidecar) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    VariantBadge(variant: s.variant)
                    KindBadge(kind: s.kind)
                }
                Text("\(s.board)").font(.largeTitle.weight(.semibold))
                HStack(spacing: 6) {
                    Text("\(s.variant.displayName) \(s.version)").font(.title3)
                    if !s.label.isEmpty {
                        Text("· \(s.label)").font(.title3).foregroundStyle(.secondary)
                    }
                    Button("Rename", systemImage: "pencil") { renaming = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Rename label")
                }
            }
            Spacer()
            Button {
                model.compareWithBoard()
            } label: {
                if model.isReadingBoard {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Compare with Board", systemImage: "arrow.left.arrow.right")
                }
            }
            .buttonStyle(.glass)
            .disabled(!model.canCompareWithBoard)
            .help(model.selectedIdentity == nil
                  ? "Connect a board running its firmware to compare its current settings with this snapshot"
                  : "Read the board's current settings and compare them with this snapshot (the board restarts once)")
        }
    }

    private func metadata(_ s: SnapshotSidecar) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            row("Taken", s.createdAt.formatted(date: .long, time: .shortened))
            row("Folder", snapshot.group ?? "Unfiled")
            row("Target", s.targetName)
            row("MCU", [s.mcu, SupportMatrix.shared.family(id: s.mcuFamily)?.name].compactMap { $0 }.joined(separator: " · "))
            row("Git hash", s.gitHash)
            row("Build date", s.buildDate)
            if let flash = s.flash {
                row("Flash", "\(flash.regionName) @ \(hex(flash.startAddress)), \(ByteCountFormatter.string(fromByteCount: Int64(flash.size), countStyle: .binary))")
            }
            if let backend = s.backend { row("Backend", backend.rawValue) }
            if let bootloader = s.bootloader {
                row("Bootloader", bootloader.usbID.description)
                row("Memory layout", bootloader.memoryLayout, mono: true)
            }
            if let sha = s.sha256 { row("SHA-256", sha, mono: true) }
            row("Files", snapshot.folder.path, mono: true)
        }
        .font(.callout)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    private func row(_ title: String, _ value: String, mono: Bool = false) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value.isEmpty ? "—" : value)
                .font(mono ? .callout.monospaced() : .callout)
                .textSelection(.enabled)
                .lineLimit(mono ? 3 : 2)
        }
    }

    private var notesEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Notes").font(.headline)
            TextEditor(text: $notes)
                .font(.body)
                .frame(minHeight: 70, maxHeight: 140)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 10))
                .onChange(of: notes) { _, new in
                    debounceSave(new)
                }
                .accessibilityLabel("Notes")
        }
    }

    @State private var saveTask: Task<Void, Never>?

    private func debounceSave(_ text: String) {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            model.updateNotes(snapshot, notes: text)
        }
    }

    private var settingsTitle: String { snapshot.sidecar.settingsFile == .dump ? "dump all" : "diff all" }

    private var diffViewer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(settingsTitle).font(.headline.monospaced())
                if isEditing {
                    Text("Editing").font(.caption.weight(.semibold)).foregroundStyle(.blue)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.blue.opacity(0.15), in: .capsule)
                }
                Spacer()
                if isEditing {
                    Button("Cancel") {
                        if editedText != diff { confirmDiscard = true } else { isEditing = false }
                    }
                    Button("Save as New Backup…") { savingEdit = true }
                        .buttonStyle(.glassProminent)
                        .disabled(editedText == diff)
                        .help("Saves the edited settings as a new backup. The original stays unchanged.")
                } else {
                    TextField("Search \(settingsTitle)", text: $diffSearch)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                    Group {
                        Button("Edit", systemImage: "pencil") {
                            editedText = diff
                            isEditing = true
                        }
                        .help("Edit the settings. Saving creates a new backup; this one stays unchanged.")
                        Button("Copy", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(diff, forType: .string)
                        }
                        .help("Copy \(settingsTitle)")
                        Button("Export…", systemImage: "square.and.arrow.up") { model.exportDiff(snapshot) }
                            .help("Export \(settingsTitle) as text")
                    }
                    .labelStyle(.iconOnly)
                }
            }
            if isEditing {
                TextEditor(text: $editedText)
                    .font(.system(.callout, design: .monospaced))
                    .autocorrectionDisabled()
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 420)
                    .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.blue.opacity(0.5)))
                Text("You're editing a copy. The original backup stays exactly as it is.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(highlightedDiff)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 10))
                if !diffSearch.isEmpty {
                    Text("\(matchCount) matching line(s)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var matchCount: Int {
        diff.split(separator: "\n").filter { $0.localizedCaseInsensitiveContains(diffSearch) }.count
    }

    /// Comments dimmed, search matches highlighted.
    private var highlightedDiff: AttributedString {
        var result = AttributedString()
        for line in diff.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            var attributed = AttributedString(String(line) + "\n")
            if line.hasPrefix("#") { attributed.foregroundColor = .secondary }
            if !diffSearch.isEmpty, line.localizedCaseInsensitiveContains(diffSearch) {
                attributed.backgroundColor = .yellow.opacity(0.35)
            }
            result += attributed
        }
        return result
    }
}

/// Name the new backup made from edited settings.
struct SaveEditedCopySheet: View {
    let snapshot: Snapshot
    let onSave: (String, String) -> Void
    @State private var label: String
    @State private var notes = ""
    @Environment(\.dismiss) private var dismiss

    init(snapshot: Snapshot, onSave: @escaping (String, String) -> Void) {
        self.snapshot = snapshot
        self.onSave = onSave
        let base = snapshot.sidecar.label
        _label = State(initialValue: base.isEmpty ? "edited" : "\(base) edited")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save as New Backup").font(.title3.weight(.semibold))
            Text(snapshot.isFull
                 ? "A new Firmware + Settings backup is created with the same firmware image and your edited settings. The original stays unchanged."
                 : "A new Settings backup is created with your edited settings. The original stays unchanged.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Label", text: $label)
                TextField("Notes", text: $notes, prompt: Text("Optional, e.g. what you changed"), axis: .vertical)
                    .lineLimit(2...4)
                LabeledContent("Folder") { Text(snapshot.group ?? "Unfiled") }
                LabeledContent("File name") {
                    Text(SnapshotNaming.baseName(date: Date(), variant: snapshot.sidecar.variant, version: snapshot.sidecar.version,
                                                 board: snapshot.sidecar.board, label: label))
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(height: 220)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { onSave(label, notes) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(20)
        .frame(width: 540)
    }
}
