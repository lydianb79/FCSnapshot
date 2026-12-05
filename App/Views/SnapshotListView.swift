import FCKit
import SwiftUI

struct SnapshotListView: View {
    @Environment(AppModel.self) private var model
    @State private var renaming: Snapshot?
    @State private var confirmTrash: [Snapshot] = []

    var body: some View {
        @Bindable var model = model
        Group {
            if model.libraryURL == nil {
                ContentUnavailableView {
                    Label("Choose a Library Folder", systemImage: "folder.badge.plus")
                } description: {
                    Text("Snapshots are stored as plain files in a folder you choose — sync it with iCloud Drive or Dropbox, or copy it to another Mac.")
                } actions: {
                    Button("Choose Folder…") { model.chooseLibraryFolder() }
                        .buttonStyle(.glassProminent)
                }
            } else if let error = model.libraryError {
                ContentUnavailableView {
                    Label(error.title, systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text(error.message + "\n" + (error.recovery ?? ""))
                } actions: {
                    Button("Try Again") { model.reloadLibrary() }
                    Button("Choose Another Folder…") { model.chooseLibraryFolder() }
                }
            } else if model.snapshots.isEmpty {
                ContentUnavailableView {
                    Label("No Snapshots Yet", systemImage: "camera.aperture")
                } description: {
                    Text(model.selectedBoard == nil
                         ? "Connect a flight controller, then click Back Up on the device card."
                         : "Click Back Up on the device card. Settings are backed up while the firmware runs; firmware + settings in DFU mode.")
                }
            } else if model.filteredSnapshots.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            } else {
                list
            }
        }
        .navigationTitle("Snapshots")
        .navigationSubtitle(model.libraryURL?.lastPathComponent ?? "")
        .sheet(item: $renaming) { snapshot in
            RenameSheet(snapshot: snapshot) { label in
                model.rename(snapshot, label: label)
                renaming = nil
            }
        }
        .confirmationDialog(confirmTrash.count == 1 ? "Move this snapshot to the Trash?" : "Move \(confirmTrash.count) snapshots to the Trash?",
                            isPresented: Binding(get: { !confirmTrash.isEmpty }, set: { if !$0 { confirmTrash = [] } })) {
            Button("Move to Trash", role: .destructive) {
                model.trash(confirmTrash)
                confirmTrash = []
            }
        } message: {
            Text("All of its files (.bin, .diff.txt, .dump.txt, .json) are moved to the Trash. You can put them back from there.")
        }
    }

    private var list: some View {
        @Bindable var model = model
        return List(selection: $model.selection) {
            ForEach(model.filteredSnapshots) { snapshot in
                SnapshotRow(snapshot: snapshot, match: model.match(for: snapshot))
                    .tag(snapshot.id)
                    .draggable(snapshot.folder)
                    .contextMenu { contextMenu(for: snapshot) }
            }
        }
        .listStyle(.inset)
        .alternatingRowBackgrounds()
        .onDeleteCommand { confirmTrash = model.selectedSnapshots }
        .contextMenu(forSelectionType: URL.self) { _ in } primaryAction: { ids in
            if ids.count == 1 { model.reveal(model.snapshots.filter { ids.contains($0.id) }) }
        }
        .toolbar {
            ToolbarItem {
                Picker("Sort", selection: $model.sort) {
                    ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .help("Sort snapshots")
            }
        }
        .animation(.snappy, value: model.filteredSnapshots.map(\.id))
    }

    @ViewBuilder
    private func contextMenu(for snapshot: Snapshot) -> some View {
        let targets = model.selection.contains(snapshot.id) ? model.selectedSnapshots : [snapshot]
        let restorable: Bool = {
            if case .incompatible = model.match(for: snapshot) { return false }
            return !model.isBusy
        }()
        switch model.selectedBoard {
        case .firmware?:
            Button("Restore Settings to Board…", systemImage: "slider.horizontal.3") {
                model.selection = [snapshot.id]
                model.restoreSettings()
            }
            .disabled(!restorable)
            Divider()
        case .bootloader?:
            Button("Restore Firmware + Settings to Board…", systemImage: "memorychip") {
                model.selection = [snapshot.id]
                model.restoreFirmware()
            }
            .disabled(!restorable)
            Divider()
        case nil:
            EmptyView()
        }
        Button("Rename Label…", systemImage: "pencil") { renaming = snapshot }
        Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate(snapshot) }
        Button("Export diff all…", systemImage: "square.and.arrow.up") { model.exportDiff(snapshot) }
        Button("Show in Finder", systemImage: "folder") { model.reveal(targets) }
        Divider()
        Button("Move to Trash", systemImage: "trash", role: .destructive) { confirmTrash = targets }
    }
}

struct SnapshotRow: View {
    let snapshot: Snapshot
    let match: BoardMatch

    var body: some View {
        let s = snapshot.sidecar
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(match == .sameBoard ? s.variant.accent : .clear)
                .frame(width: 4)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    VariantBadge(variant: s.variant, compact: true).fixedSize()
                    Text(s.version).font(.body.weight(.semibold).monospacedDigit()).fixedSize()
                    Text(s.board).font(.body).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                }
                if !s.label.isEmpty {
                    Text(s.label).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 8) {
                    Text(s.createdAt, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                    Text(s.mcu ?? "MCU unknown")
                    Text(snapshot.sizeText)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            if case .incompatible(let reason) = match {
                Image(systemName: "nosign").foregroundStyle(.secondary).help(reason)
                    .accessibilityLabel("Not compatible: \(reason)")
            } else if match == .sameBoard {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(s.variant.accent).help("Matches the connected board")
                    .accessibilityLabel("Matches the connected board")
            }
            KindBadge(kind: s.kind).fixedSize()
        }
        .padding(.vertical, 3)
        .opacity(isIncompatible ? 0.45 : 1)
        .accessibilityElement(children: .combine)
    }

    private var isIncompatible: Bool {
        if case .incompatible = match { return true }
        return false
    }
}

struct RenameSheet: View {
    let snapshot: Snapshot
    let onSave: (String) -> Void
    @State private var label: String
    @Environment(\.dismiss) private var dismiss

    init(snapshot: Snapshot, onSave: @escaping (String) -> Void) {
        self.snapshot = snapshot
        self.onSave = onSave
        _label = State(initialValue: snapshot.sidecar.label)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Label").font(.title3.weight(.semibold))
            TextField("Label", text: $label)
                .textFieldStyle(.roundedBorder)
                .onSubmit { onSave(label) }
            Text("All files: " + SnapshotNaming.baseName(date: snapshot.sidecar.createdAt, variant: snapshot.sidecar.variant,
                                                        version: snapshot.sidecar.version, board: snapshot.sidecar.board, label: label) + ".*")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") { onSave(label) }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}
