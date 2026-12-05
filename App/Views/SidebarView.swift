import FCKit
import SwiftUI

/// What the sidebar selects: a library view or a folder.
enum SidebarItem: Hashable {
    case all, firmware, settings, unfiled, folder(String)
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var naming: FolderNaming?
    @State private var deleting: String?
    @State private var dropTarget: SidebarItem?

    /// Native list selection mapped onto the library filter (other filters are kept).
    private var selection: Binding<SidebarItem?> {
        Binding(
            get: {
                switch model.filter.group {
                case .unfiled?: return .unfiled
                case .named(let name)?: return .folder(name)
                case nil:
                    switch model.filter.kind {
                    case .full?: return .firmware
                    case .settingsOnly?: return .settings
                    case nil: return .all
                    }
                }
            },
            set: { item in
                withAnimation(.snappy) {
                    switch item ?? .all {
                    case .all: model.filter.kind = nil; model.filter.group = nil
                    case .firmware: model.filter.kind = .full; model.filter.group = nil
                    case .settings: model.filter.kind = .settingsOnly; model.filter.group = nil
                    case .unfiled: model.filter.kind = nil; model.filter.group = .unfiled
                    case .folder(let name): model.filter.kind = nil; model.filter.group = .named(name)
                    }
                }
            })
    }

    var body: some View {
        List(selection: selection) {
            Section {
                DeviceCard()
                    .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 10, trailing: 2))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } header: {
                Text("Board")
            }

            Section("Library") {
                Label("All Snapshots", systemImage: "tray.full")
                    .badge(model.snapshots.count)
                    .tag(SidebarItem.all)
                Label("Firmware + Settings", systemImage: SnapshotKind.full.symbol)
                    .badge(model.snapshots.filter(\.isFull).count)
                    .tag(SidebarItem.firmware)
                Label("Settings", systemImage: SnapshotKind.settingsOnly.symbol)
                    .badge(model.snapshots.filter { !$0.isFull }.count)
                    .tag(SidebarItem.settings)
            }

            Section {
                folderRow("Unfiled", systemImage: "tray", item: .unfiled,
                          count: model.snapshots.filter { $0.group == nil }.count, destination: nil)
                ForEach(model.groups, id: \.self) { name in
                    folderRow(name, systemImage: "folder", item: .folder(name),
                              count: model.snapshots.filter { $0.group == name }.count, destination: name)
                        .contextMenu {
                            Button("Rename Folder…", systemImage: "pencil") { naming = .rename(name) }
                            Button("Delete Folder…", systemImage: "trash", role: .destructive) { deleting = name }
                        }
                }
            } header: {
                HStack {
                    Text("Folders")
                    Spacer()
                    Button("New Folder", systemImage: "plus") { naming = .new }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(model.libraryURL == nil)
                        .help("New folder")
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .listItemTint(Color.themeAccent)
        .sheet(item: $naming) { naming in
            FolderNameSheet(naming: naming) { name in
                switch naming {
                case .new: model.createGroup(name)
                case .rename(let old): model.renameGroup(old, to: name)
                }
            }
        }
        .confirmationDialog("Delete the folder “\(deleting ?? "")”?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Folder", role: .destructive) {
                if let deleting { model.deleteGroup(deleting) }
                deleting = nil
            }
        } message: {
            Text("Only the folder is removed. Its snapshots are kept and move to Unfiled.")
        }
    }

    /// A folder row: selectable, and accepts snapshots dragged from the list.
    private func folderRow(_ title: String, systemImage: String, item: SidebarItem, count: Int, destination: String?) -> some View {
        Label(title, systemImage: systemImage)
            .badge(count)
            .tag(item)
            .listRowBackground(dropTarget == item ? RoundedRectangle(cornerRadius: 6).fill(Color.themeAccent.opacity(0.3)) : nil)
            .dropDestination(for: URL.self) { urls, _ in
                let items = model.snapshots(for: urls)
                guard !items.isEmpty else { return false }
                model.move(items, to: destination)
                return true
            } isTargeted: { targeted in
                dropTarget = targeted ? item : (dropTarget == item ? nil : dropTarget)
            }
            .help(destination == nil ? "Snapshots not in any folder. Drop snapshots here to take them out of a folder."
                                     : "Drop snapshots here to move them into “\(title)”.")
    }
}

enum FolderNaming: Identifiable {
    case new
    case rename(String)
    var id: String {
        switch self {
        case .new: "new"
        case .rename(let name): "rename:\(name)"
        }
    }
}

/// Name entry for a new folder or a folder rename.
struct FolderNameSheet: View {
    let naming: FolderNaming
    let onSave: (String) -> Void
    @State private var name: String
    @Environment(\.dismiss) private var dismiss

    init(naming: FolderNaming, onSave: @escaping (String) -> Void) {
        self.naming = naming
        self.onSave = onSave
        if case .rename(let old) = naming { _name = State(initialValue: old) } else { _name = State(initialValue: "") }
    }

    private var isNew: Bool { if case .new = naming { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "New Folder" : "Rename Folder").font(.title3.weight(.semibold))
            TextField("Folder name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Text("Folders are real folders inside your library, so they show up in Finder too.")
                .font(.caption).foregroundStyle(Color.subtle)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Rename", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func save() {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        onSave(name)
        dismiss()
    }
}
