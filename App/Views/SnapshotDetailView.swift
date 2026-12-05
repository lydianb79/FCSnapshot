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
            VStack(alignment: .leading, spacing: 16) {
                header(s)
                if let original = s.editedFrom {
                    InlineBanner(systemImage: "pencil.circle.fill", title: "Edited copy",
                                 message: s.kind == .full
                                    ? "Settings edited from \(original). The firmware image still holds the original settings: after restoring the firmware, apply the edited settings (the app offers this)."
                                    : "Settings edited from \(original). The original is unchanged.",
                                 tint: Color.accentColor)
                }
                if let reason = s.settingsOnlyReason, s.kind == .settingsOnly {
                    InlineBanner(systemImage: "info.circle.fill", title: "Settings snapshot", message: reason, tint: Color.neutralTint)
                }
                metadata(s)
                notesEditor
                diffViewer
            }
            .padding(24)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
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
        HStack(alignment: .center, spacing: 16) {
            IconTile(systemImage: s.kind.symbol, tint: s.kind.tint, size: 64)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(s.board).font(.largeTitle.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
                    Button("Rename Label", systemImage: "pencil") { renaming = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Rename label")
                }
                HStack(spacing: 8) {
                    Text("\(s.variant.displayName) \(s.version)")
                        .font(.title3)
                        .foregroundStyle(Color.subtle)
                    if !s.label.isEmpty {
                        Text(s.label).font(.title3.weight(.medium))
                    }
                }
                HStack(spacing: 6) {
                    Pill(text: s.kind.title, systemImage: s.kind.symbol, tint: s.kind.tint)
                    Pill(text: s.variant.displayName, tint: s.variant.accent)
                    Pill(text: snapshot.group ?? "Unfiled", systemImage: "folder", tint: .secondary)
                    if s.editedFrom != nil { Pill(text: "Edited copy", systemImage: "pencil", tint: Color.accentColor) }
                }
            }
            Spacer(minLength: 12)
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
            .controlSize(.large)
            .disabled(!model.canCompareWithBoard)
            .help(model.selectedIdentity == nil
                  ? "Connect a board running its firmware to compare its current settings with this snapshot"
                  : "Read the board's current settings and compare them with this snapshot (the board restarts once)")
        }
        .padding(.bottom, 4)
    }

    @State private var showTechnical = false

    private func metadata(_ s: SnapshotSidecar) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            CardHeader(title: "Overview", systemImage: "info.circle")
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 12) {
                GridRow {
                    Fact(label: "Taken", value: s.createdAt.formatted(date: .long, time: .shortened))
                    Fact(label: "MCU", value: s.mcu ?? SupportMatrix.shared.family(id: s.mcuFamily)?.name ?? "Unknown")
                    Fact(label: "Size", value: snapshot.isFull ? snapshot.sizeText : "Settings only")
                }
                GridRow {
                    Fact(label: "Target", value: s.targetName)
                    Fact(label: "Git hash", value: s.gitHash, monospaced: true)
                    Fact(label: "Firmware built", value: s.buildDate)
                }
            }
            DisclosureGroup(isExpanded: $showTechnical) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    if let flash = s.flash {
                        row("Flash", "\(flash.regionName) @ \(hex(flash.startAddress)), \(ByteCountFormatter.string(fromByteCount: Int64(flash.size), countStyle: .binary))")
                    }
                    if let backend = s.backend { row("Backend", backend.rawValue) }
                    if let bootloader = s.bootloader {
                        row("Bootloader", bootloader.usbID.description)
                        row("Memory layout", bootloader.memoryLayout, mono: true)
                    }
                    if let family = SupportMatrix.shared.family(id: s.mcuFamily) { row("MCU family", family.name) }
                    if let sha = s.sha256 { row("SHA-256", sha, mono: true) }
                    if let imported = s.importedFrom { row("Imported from", imported) }
                    if let original = s.editedFrom { row("Edited from", original) }
                    row("Files", snapshot.folder.path, mono: true)
                }
                .padding(.top, 8)
                Button("Show in Finder", systemImage: "folder") { model.reveal([snapshot]) }
                    .buttonStyle(.link)
                    .padding(.top, 4)
            } label: {
                Text("Technical details").font(.callout.weight(.medium))
            }
        }
        .card()
    }

    private func row(_ title: String, _ value: String, mono: Bool = false) -> some View {
        GridRow {
            Text(title).foregroundStyle(Color.subtle).gridColumnAlignment(.trailing)
            Text(value.isEmpty ? "—" : value)
                .font(mono ? .callout.monospaced() : .callout)
                .textSelection(.enabled)
                .lineLimit(mono ? 3 : 2)
        }
        .font(.callout)
    }

    private var notesEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(title: "Notes", systemImage: "note.text")
            TextEditor(text: $notes)
                .font(.body)
                .frame(minHeight: 60, maxHeight: 140)
                .scrollContentBackground(.hidden)
                .overlay(alignment: .topLeading) {
                    if notes.isEmpty {
                        Text("What did you change? How did it fly?")
                            .foregroundStyle(Color.faint)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
                .onChange(of: notes) { _, new in
                    debounceSave(new)
                }
                .accessibilityLabel("Notes")
        }
        .card()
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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "terminal").foregroundStyle(Color.subtle)
                Text("Settings").font(.headline)
                Text(settingsTitle).font(.callout.monospaced()).foregroundStyle(Color.subtle)
                if isEditing {
                    Text("Editing").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: .capsule)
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
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.5)))
                Text("You're editing a copy. The original backup stays exactly as it is.")
                    .font(.caption).foregroundStyle(Color.subtle)
            } else {
                Text(CLIHighlighter.highlight(diff, search: diffSearch))
                    .font(.system(size: 13, design: .monospaced))
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: .rect(cornerRadius: 10))
                if !diffSearch.isEmpty {
                    Text("\(matchCount) matching line(s)").font(.caption).foregroundStyle(Color.subtle)
                }
            }
        }
        .card()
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
                attributed.backgroundColor = Color.accentColor.opacity(0.35)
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
                .font(.callout).foregroundStyle(Color.subtle)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Label", text: $label)
                TextField("Notes", text: $notes, prompt: Text("Optional, e.g. what you changed"), axis: .vertical)
                    .lineLimit(2...4)
                LabeledContent("Folder") { Text(snapshot.group ?? "Unfiled") }
                LabeledContent("File name") {
                    Text(SnapshotNaming.baseName(date: Date(), variant: snapshot.sidecar.variant, version: snapshot.sidecar.version,
                                                 board: snapshot.sidecar.board, label: label))
                        .font(.caption.monospaced()).foregroundStyle(Color.subtle)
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
