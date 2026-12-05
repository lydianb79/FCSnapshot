import FCKit
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var naming: FolderNaming?
    @State private var deleting: String?
    @State private var dropTarget: GroupFilter?

    var body: some View {
        @Bindable var model = model
        List {
            Section("Connected") {
                DeviceCard()
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                    .listRowSeparator(.hidden)
            }

            Section("Library") {
                filterRow("All Snapshots", systemImage: "tray.full", count: model.snapshots.count, isOn: !model.filter.isActive) {
                    model.filter = LibraryFilter()
                }
                filterRow("Firmware + Settings", systemImage: "memorychip", count: model.snapshots.filter(\.isFull).count,
                          isOn: model.filter.kind == .full) { toggle(\.kind, .full) }
                filterRow("Settings", systemImage: "slider.horizontal.3", count: model.snapshots.filter { !$0.isFull }.count,
                          isOn: model.filter.kind == .settingsOnly) { toggle(\.kind, .settingsOnly) }
            }

            Section {
                folderRow("Unfiled", systemImage: "tray", filter: .unfiled,
                          count: model.snapshots.filter { $0.group == nil }.count, destination: nil)
                ForEach(model.groups, id: \.self) { name in
                    folderRow(name, systemImage: "folder", filter: .named(name),
                              count: model.snapshots.filter { $0.group == name }.count, destination: name)
                        .contextMenu {
                            Button("Rename Folder…", systemImage: "pencil") { naming = .rename(name) }
                            Button("Delete Folder…", systemImage: "trash", role: .destructive) { deleting = name }
                        }
                }
                Button {
                    naming = .new
                } label: {
                    Label("New Folder…", systemImage: "folder.badge.plus")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(model.libraryURL == nil)
            } header: {
                Text("Folders")
            }

            Section("Firmware") {
                ForEach(FirmwareVariant.allCases.filter { $0 != .unknown || model.snapshots.contains { s in s.sidecar.variant == .unknown } }, id: \.self) { variant in
                    filterRow(variant.displayName, systemImage: variant.symbol, tint: variant.accent,
                              count: model.snapshots.filter { $0.sidecar.variant == variant }.count,
                              isOn: model.filter.variant == variant) { toggle(\.variant, variant) }
                }
            }

            facet("Board", values: model.distinct(\.board), keyPath: \.board, systemImage: "cpu")
            facet("MCU", values: model.distinct { $0.mcu ?? "Unknown" }, keyPath: \.mcu, systemImage: "memorychip")
            facet("Version", values: model.distinct(\.version), keyPath: \.version, systemImage: "number")
        }
        .listStyle(.sidebar)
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

    /// A folder row: filters the list when clicked, accepts snapshots dragged from the list.
    private func folderRow(_ title: String, systemImage: String, filter: GroupFilter, count: Int, destination: String?) -> some View {
        filterRow(title, systemImage: systemImage, count: count, isOn: model.filter.group == filter) {
            withAnimation(.snappy) {
                model.filter.group = model.filter.group == filter ? nil : filter
            }
        }
        .padding(.vertical, 1)
        .background(dropTarget == filter ? Color.accentColor.opacity(0.25) : .clear, in: .rect(cornerRadius: 6))
        .dropDestination(for: URL.self) { urls, _ in
            let items = model.snapshots(for: urls)
            guard !items.isEmpty else { return false }
            model.move(items, to: destination)
            return true
        } isTargeted: { targeted in
            dropTarget = targeted ? filter : (dropTarget == filter ? nil : dropTarget)
        }
        .help(destination == nil ? "Snapshots not in any folder. Drop snapshots here to take them out of a folder."
                                 : "Drop snapshots here to move them into “\(title)”.")
    }

    private func toggle<T: Equatable>(_ keyPath: WritableKeyPath<LibraryFilter, T?>, _ value: T) {
        withAnimation(.snappy) {
            model.filter[keyPath: keyPath] = model.filter[keyPath: keyPath] == value ? nil : value
        }
    }

    @ViewBuilder
    private func facet(_ title: String, values: [String], keyPath: WritableKeyPath<LibraryFilter, String?>, systemImage: String) -> some View {
        if values.count > 1 {
            Section(title) {
                ForEach(values, id: \.self) { value in
                    filterRow(value, systemImage: systemImage, count: nil, isOn: model.filter[keyPath: keyPath] == value) {
                        toggle(keyPath, value)
                    }
                }
            }
        }
    }

    private func filterRow(_ title: String, systemImage: String, tint: Color? = nil, count: Int?, isOn: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label {
                    Text(title).lineLimit(1)
                } icon: {
                    Image(systemName: systemImage).foregroundStyle(tint ?? .secondary)
                }
                Spacer()
                if let count {
                    Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if isOn {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.tint)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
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
                .font(.caption).foregroundStyle(.secondary)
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
