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
                    Text((model.selectedBoard == nil
                          ? "Connect a flight controller, then click Back Up on the device card."
                          : "Click Back Up on the device card. Settings are backed up while the firmware runs; firmware + settings in DFU mode.")
                         + "\n\nAlready have a .fcsnap, diff or dump file? Drop it here or choose File ▸ Import… (⌘I).")
                }
            } else if model.filteredSnapshots.isEmpty, model.searchText.isEmpty, case .named(let name)? = model.filter.group {
                ContentUnavailableView {
                    Label("“\(name)” is empty", systemImage: "folder")
                } description: {
                    Text("Drag snapshots onto the folder in the sidebar, or choose it as the folder when you back up or import.")
                }
            } else if model.filteredSnapshots.isEmpty, model.searchText.isEmpty {
                ContentUnavailableView("No Matching Snapshots", systemImage: "line.3.horizontal.decrease.circle",
                                       description: Text("No snapshot matches the selected filters. Click All Snapshots to see everything."))
            } else if model.filteredSnapshots.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            } else {
                list
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            // Snapshots dragged within the list are moves, not imports.
            let files = urls.filter { url in !model.snapshots.contains { $0.folder.standardizedFileURL == url.standardizedFileURL } }
            guard !files.isEmpty, model.libraryURL != nil else { return false }
            model.importFiles(files)
            return true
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

    /// Snapshots grouped by day when sorted by date; one flat group otherwise.
    private var groups: [(title: String, items: [Snapshot])] {
        let items = model.filteredSnapshots
        guard model.sort == .date else { return [("", items)] }
        let calendar = Calendar.current
        var order: [String] = []
        var grouped: [String: [Snapshot]] = [:]
        for snapshot in items {
            let date = snapshot.sidecar.createdAt
            let title = calendar.isDateInToday(date) ? "Today"
                : calendar.isDateInYesterday(date) ? "Yesterday"
                : date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
            if grouped[title] == nil { order.append(title) }
            grouped[title, default: []].append(snapshot)
        }
        return order.map { ($0, grouped[$0]!) }
    }

    private var list: some View {
        @Bindable var model = model
        return List(selection: $model.selection) {
            ForEach(groups, id: \.title) { group in
                Section {
                    ForEach(group.items) { snapshot in
                        SnapshotRow(snapshot: snapshot, match: model.match(for: snapshot))
                            .tag(snapshot.id)
                            .draggable(snapshot.folder)
                            .contextMenu { contextMenu(for: snapshot) }
                    }
                } header: {
                    if !group.title.isEmpty {
                        Text(group.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.subtle)
                    }
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 10, for: .scrollContent)
        .safeAreaInset(edge: .top, spacing: 0) { filterChips }
        .onDeleteCommand { confirmTrash = model.selectedSnapshots }
        .contextMenu(forSelectionType: URL.self) { _ in } primaryAction: { ids in
            if ids.count == 1 { model.reveal(model.snapshots.filter { ids.contains($0.id) }) }
        }
        .toolbar {
            ToolbarItem {
                Menu {
                    filterMenu
                } label: {
                    Label("Filter", systemImage: hasFacetFilter ? "line.3.horizontal.decrease.circle.fill"
                                                                : "line.3.horizontal.decrease.circle")
                }
                .menuIndicator(.hidden)
                .help("Filter by firmware, board, MCU or version")
            }
            ToolbarItem {
                Menu {
                    Picker("Sort By", selection: $model.sort) {
                        ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .menuIndicator(.hidden)
                .help("Sort snapshots (by \(model.sort.rawValue.lowercased()))")
            }
        }
        .animation(.snappy, value: model.filteredSnapshots.map(\.id))
    }

    // MARK: Filters

    private var hasFacetFilter: Bool {
        model.filter.variant != nil || model.filter.board != nil || model.filter.mcu != nil || model.filter.version != nil
    }

    @ViewBuilder
    private var filterMenu: some View {
        @Bindable var model = model
        Picker("Firmware", selection: $model.filter.variant) {
            Text("Any firmware").tag(FirmwareVariant?.none)
            ForEach(FirmwareVariant.allCases.filter { v in model.snapshots.contains { $0.sidecar.variant == v } }, id: \.self) {
                Text($0.displayName).tag(Optional($0))
            }
        }
        facetPicker("Board", values: model.distinct(\.board), selection: $model.filter.board)
        facetPicker("MCU", values: model.distinct { $0.displayMCU ?? "Unknown" }, selection: $model.filter.mcu)
        facetPicker("Version", values: model.distinct(\.version), selection: $model.filter.version)
        if hasFacetFilter {
            Divider()
            Button("Clear Filters") { clearFacets() }
        }
    }

    private func facetPicker(_ title: String, values: [String], selection: Binding<String?>) -> some View {
        Picker(title, selection: selection) {
            Text("Any \(title.lowercased())").tag(String?.none)
            ForEach(values, id: \.self) { Text($0).tag(Optional($0)) }
        }
    }

    private func clearFacets() {
        withAnimation(.snappy) {
            model.filter.variant = nil
            model.filter.board = nil
            model.filter.mcu = nil
            model.filter.version = nil
        }
    }

    /// Active filters as removable chips above the list.
    @ViewBuilder
    private var filterChips: some View {
        if hasFacetFilter {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let v = model.filter.variant { chip(v.displayName) { model.filter.variant = nil } }
                    if let b = model.filter.board { chip(b) { model.filter.board = nil } }
                    if let m = model.filter.mcu { chip(m) { model.filter.mcu = nil } }
                    if let v = model.filter.version { chip(v) { model.filter.version = nil } }
                    Button("Clear", action: clearFacets).buttonStyle(.link).font(.callout)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .background(.bar)
        }
    }

    private func chip(_ text: String, remove: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.snappy) { remove() }
        } label: {
            HStack(spacing: 4) {
                Text(text).font(.callout.weight(.medium))
                Image(systemName: "xmark.circle.fill").foregroundStyle(Color.subtle)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.themeAccent.opacity(0.15), in: .capsule)
        }
        .buttonStyle(.plain)
        .help("Remove filter")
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
            Button("Restore Firmware Only (Keep Settings)…", systemImage: "cpu") {
                model.selection = [snapshot.id]
                model.restoreFirmwareOnly()
            }
            .disabled(!restorable || model.keptSettings == nil)
            Divider()
        case nil:
            EmptyView()
        }
        if targets.count == 1, case .firmware? = model.selectedBoard {
            Button("Compare with Board", systemImage: "cpu") {
                model.selection = [snapshot.id]
                model.compareWithBoard()
            }
            .disabled(model.isBusy || model.selectedIdentity == nil)
        }
        if targets.count == 2 {
            Button("Compare", systemImage: "arrow.left.arrow.right") { model.selection = Set(targets.map(\.id)) }
        } else {
            Button("Compare With…", systemImage: "arrow.left.arrow.right") {}
                .disabled(true)
                .help("Select two snapshots (⌘-click) to compare them")
        }
        Divider()
        Menu("Move to Folder", systemImage: "folder") {
            Button("Unfiled") { model.move(targets, to: nil) }
                .disabled(targets.allSatisfy { $0.group == nil })
            if !model.groups.isEmpty { Divider() }
            ForEach(model.groups, id: \.self) { name in
                Button(name) { model.move(targets, to: name) }
                    .disabled(targets.allSatisfy { $0.group == name })
            }
        }
        Button("Rename Label…", systemImage: "pencil") { renaming = snapshot }
        Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate(snapshot) }
        Button("Export as .fcsnap…", systemImage: "square.and.arrow.up.on.square") { model.exportSnapshot(snapshot) }
        if model.gitHubIsConfigured {
            Button(targets.count > 1 ? "Upload \(targets.count) to GitHub" : "Upload to GitHub", systemImage: "icloud.and.arrow.up") {
                model.uploadToGitHub(targets)
            }
            .disabled(!model.canUploadToGitHub)
            if targets.count == 1, model.isOnGitHub(snapshot) {
                Button("Open on GitHub", systemImage: "safari") { model.openOnGitHub(snapshot) }
            }
        }
        Button("Export diff all…", systemImage: "square.and.arrow.up") { model.exportDiff(snapshot) }
        Button("Show in Finder", systemImage: "folder") { model.reveal(targets) }
        Divider()
        Button("Move to Trash", systemImage: "trash", role: .destructive) { confirmTrash = targets }
    }
}

struct SnapshotRow: View {
    @Environment(AppModel.self) private var model
    let snapshot: Snapshot
    let match: BoardMatch

    var body: some View {
        let s = snapshot.sidecar
        HStack(spacing: 12) {
            IconTile(systemImage: s.kind.symbol, tint: s.kind.tint, size: 34)
                .overlay(alignment: .bottomTrailing) {
                    if s.editedFrom != nil {
                        Image(systemName: "pencil.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white, Color.themeAccent)
                            .offset(x: 4, y: 4)
                            .help("Edited copy of \(s.editedFrom ?? "")")
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                // Board and label side by side, or the label on its own line when they don't fit — never cut.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Text(s.board).font(.headline).lineLimit(1)
                        if !s.label.isEmpty {
                            Text(s.label).font(.callout).foregroundStyle(Color.subtle).lineLimit(1)
                        }
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.board).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
                        if !s.label.isEmpty {
                            Text(s.label).font(.callout).foregroundStyle(Color.subtle).lineLimit(1).minimumScaleFactor(0.75)
                        }
                    }
                }
                HStack(spacing: 6) {
                    Circle().fill(s.variant.accent).frame(width: 7, height: 7)
                    Text("\(s.variant.displayName) \(s.version)")
                    Text("·")
                    Text(s.displayMCU ?? "MCU unknown")
                    if let group = snapshot.group {
                        Text("·")
                        Label(group, systemImage: "folder").labelStyle(.titleAndIcon)
                    }
                }
                .font(.subheadline)
                .foregroundStyle(Color.subtle)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 6) {
                    if model.gitHubUploads[snapshot.id] == .uploading {
                        ProgressView().controlSize(.mini).help("Uploading to GitHub…")
                    } else if model.isOnGitHub(snapshot) {
                        Image(systemName: "checkmark.icloud").foregroundStyle(Color.subtle).help("On GitHub")
                    }
                    matchIcon
                    Text(s.createdAt, format: .dateTime.hour().minute())
                        .font(.callout.monospacedDigit())
                }
                Text(snapshot.isFull ? snapshot.sizeText : "Settings")
                    .font(.caption)
                    .foregroundStyle(Color.subtle)
            }
        }
        .padding(.vertical, 5)
        .opacity(isIncompatible ? 0.45 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(s.board), \(s.variant.displayName) \(s.version), \(s.kind.title)\(s.label.isEmpty ? "" : ", \(s.label)")")
    }

    @ViewBuilder
    private var matchIcon: some View {
        switch match {
        case .sameBoard:
            Image(systemName: "checkmark.seal.fill").foregroundStyle(snapshot.sidecar.variant.accent)
                .help("Fits the connected board").accessibilityLabel("Fits the connected board")
        case .incompatible(let reason):
            Image(systemName: "nosign").foregroundStyle(Color.subtle).help(reason)
                .accessibilityLabel("Doesn't fit: \(reason)")
        default:
            EmptyView()
        }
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
                .foregroundStyle(Color.subtle)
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
