import FCKit
import SwiftUI

struct SnapshotDetailView: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    @State private var notes = ""
    @State private var diff = ""
    @State private var diffSearch = ""
    @State private var renaming = false

    var body: some View {
        let s = snapshot.sidecar
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(s)
                if let reason = s.settingsOnlyReason, s.kind == .settingsOnly {
                    InlineBanner(systemImage: "info.circle.fill", title: "Settings-only snapshot", message: reason, tint: .purple)
                }
                metadata(s)
                notesEditor
                diffViewer
            }
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .task(id: snapshot.id) {
            notes = snapshot.sidecar.notes
            diff = await Task.detached { [url = snapshot.diffURL] in
                (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            }.value
        }
        .onDisappear { model.updateNotes(snapshot, notes: notes) }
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
                model.beginRestore()
            } label: {
                Label(s.kind == .full ? "Restore…" : "Apply Settings…", systemImage: "arrow.down.doc.fill")
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!model.canRestore)
            .help(model.selectedBoard == nil ? "Connect a board to restore" : "Write this snapshot to the connected board (⌘R)")
        }
    }

    private func metadata(_ s: SnapshotSidecar) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            row("Taken", s.createdAt.formatted(date: .long, time: .shortened))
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

    private var diffViewer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("diff all").font(.headline.monospaced())
                Spacer()
                TextField("Search diff", text: $diffSearch)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(diff, forType: .string)
                }
                .help("Copy diff all")
                Button("Export…", systemImage: "square.and.arrow.up") { model.exportDiff(snapshot) }
                    .help("Export diff all as text")
            }
            .labelStyle(.iconOnly)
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
