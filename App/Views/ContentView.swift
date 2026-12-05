import FCKit
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                SidebarView()
                    .navigationSplitViewColumnWidth(min: 260, ideal: 290, max: 360)
            } content: {
                SnapshotListView()
                    .navigationSplitViewColumnWidth(min: 380, ideal: 460)
            } detail: {
                detail
            }
            .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search snapshots")
            .searchFocused($searchFocused)
            .onChange(of: model.searchFocusRequest) { searchFocused = true }
            .toolbar { toolbar }

            if model.showLog {
                Divider()
                LogPanel()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: model.showLog)
        .frame(minWidth: 1000, minHeight: 620)
        .sheet(item: Binding(get: { model.operation.flatMap { $0.kind.isCompact ? nil : $0 } }, set: { _ in })) { op in
            OperationSheet(operation: op)
        }
        .sheet(isPresented: $model.showToolsOnboarding) {
            ToolsOnboardingView()
        }
        .sheet(item: Binding(get: { model.presentedError.map(IdentifiedError.init) }, set: { if $0 == nil { model.presentedError = nil } })) { item in
            VStack(alignment: .leading, spacing: 16) {
                ErrorDetailView(error: item.error)
                HStack {
                    Spacer()
                    Button("OK") { model.presentedError = nil }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 480)
        }
        .onAppear {
            if !model.simulationEnabled && !model.missingTools.isEmpty && !UserDefaults.standard.bool(forKey: "toolsOnboardingShown") {
                UserDefaults.standard.set(true, forKey: "toolsOnboardingShown")
                model.showToolsOnboarding = true
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let snapshot = model.selectedSnapshot {
            SnapshotDetailView(snapshot: snapshot)
                .id(snapshot.id)
        } else if model.selection.count > 1 {
            ContentUnavailableView("\(model.selection.count) Snapshots Selected", systemImage: "square.stack.3d.up",
                                   description: Text("Drag them to Finder, show them in Finder, or press ⌫ to move them to the Trash."))
        } else {
            ContentUnavailableView("No Snapshot Selected", systemImage: "sidebar.squares.right",
                                   description: Text("Select a snapshot to see its details and settings."))
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.beginSnapshot()
            } label: {
                Label("Take Snapshot", systemImage: "camera.aperture")
            }
            .help("Take a snapshot of the connected board (⌘N)")
            .disabled(!model.canTakeSnapshot)

            Button {
                model.beginRestore()
            } label: {
                Label("Restore", systemImage: "arrow.down.doc")
            }
            .help("Restore the selected snapshot to the connected board (⌘R)")
            .disabled(!model.canRestore)

            if model.selectedBoard?.isBootloader == true {
                Button {
                    model.exitDFU()
                } label: {
                    Label("Exit DFU", systemImage: "arrow.uturn.backward.circle")
                }
                .help("Start the firmware (⌘D)")
                .disabled(!model.canExitDFU)
            } else {
                Button {
                    model.enterDFU()
                } label: {
                    Label("Enter DFU", systemImage: "arrow.down.to.line.circle")
                }
                .help("Reboot the board into its bootloader (⌘D)")
                .disabled(!model.canEnterDFU)
            }
        }
        ToolbarItemGroup(placement: .secondaryAction) {
            Button {
                model.chooseLibraryFolder()
            } label: {
                Label("Library Folder", systemImage: "folder")
            }
            .help("Choose the snapshot library folder")

            Button {
                model.showLog.toggle()
            } label: {
                Label("Log", systemImage: "terminal")
            }
            .help("Show or hide the log (⇧⌘L)")
        }
        if model.simulationEnabled {
            ToolbarItem(placement: .status) {
                Label("Simulation", systemImage: "testtube.2")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.orange)
                    .help("Simulation mode is on — real USB devices are hidden")
            }
        }
    }
}

struct IdentifiedError: Identifiable {
    let error: FCError
    var id: String { error.title + error.message }
}
