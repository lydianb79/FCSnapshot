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
                    .navigationSplitViewColumnWidth(min: 300, ideal: 310, max: 420)
            } content: {
                SnapshotListView()
                    .navigationSplitViewColumnWidth(min: 400, ideal: 400, max: 900)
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
        .frame(minWidth: 1100, minHeight: 680)
        .background(MaximizeOnLaunch())
        .sheet(item: Binding(get: { model.operation.flatMap { $0.kind.isCompact ? nil : $0 } }, set: { _ in })) { op in
            OperationSheet(operation: op)
        }
        .sheet(isPresented: Binding(get: { model.libraryCheck != nil }, set: { if !$0 { model.libraryCheck = nil } })) {
            LibraryCheckSheet()
        }
        .sheet(item: $model.liveComparison) { comparison in
            SnapshotCompareView(left: comparison.left, right: comparison.right) { model.liveComparison = nil }
                .frame(minWidth: 900, idealWidth: 1100, minHeight: 600, idealHeight: 760)
        }
        .sheet(item: $model.pendingImport) { pending in
            ImportSettingsSheet(pending: pending)
        }
        .sheet(isPresented: $model.showToolsOnboarding) {
            ToolsOnboardingView()
        }
        .sheet(isPresented: $model.showGitHubImport) {
            GitHubImportSheet()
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
        } else if model.selectedSnapshots.count == 2 {
            SnapshotCompareView(first: model.selectedSnapshots[0], second: model.selectedSnapshots[1])
                .id(model.selection)
        } else if model.selection.count > 1 {
            ContentUnavailableView("\(model.selection.count) Snapshots Selected", systemImage: "square.stack.3d.up",
                                   description: Text("Select exactly two snapshots to compare them. You can also drag them to Finder or a folder, or press ⌫ to move them to the Trash."))
        } else {
            ContentUnavailableView("No Snapshot Selected", systemImage: "sidebar.squares.right",
                                   description: Text("Select a snapshot to see its details and settings. Select two (⌘-click) to compare them."))
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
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
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Label("Simulation", systemImage: "testtube.2")
                    .labelStyle(.titleAndIcon)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.themeAccent)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.themeAccent.opacity(0.15), in: .capsule)
                    .help("Simulation mode is on — real USB devices are hidden")
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}

struct IdentifiedError: Identifiable {
    let error: FCError
    var id: String { error.title + error.message }
}

/// Maximizes the main window to the screen's visible area (not full screen) when the app starts.
private struct MaximizeOnLaunch: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window, let screen = window.screen ?? NSScreen.main else { return }
            if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            window.setFrame(screen.visibleFrame, display: true, animate: false)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
