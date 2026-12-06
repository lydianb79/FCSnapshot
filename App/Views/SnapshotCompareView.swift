import FCKit
import SwiftUI

/// One side of a comparison: a snapshot, or the settings read from the connected board.
struct CompareSide: Identifiable {
    let id = UUID()
    var title: String
    var rows: [(String, String)]
    var settingsFile: SettingsFileKind
    var loadText: @Sendable () async -> String

    init(snapshot s: Snapshot) {
        let c = s.sidecar
        title = c.label.isEmpty ? c.board : "\(c.board) · \(c.label)"
        rows = [
            ("Firmware", "\(c.variant.displayName) \(c.version)"),
            ("Board", c.board),
            ("MCU", c.displayMCU ?? "—"),
            ("Taken", c.createdAt.formatted(date: .abbreviated, time: .shortened)),
            ("Type", c.kind == .full ? "Firmware + Settings" : "Settings"),
            ("Folder", s.group ?? "Unfiled"),
            ("Label", c.label.isEmpty ? "—" : c.label),
        ]
        settingsFile = c.settingsFile ?? .diff
        let url = s.settingsURL
        loadText = { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        date = c.createdAt
    }

    init(board identity: FirmwareIdentity, diff: String, readAt: Date) {
        title = "Board now"
        rows = [
            ("Firmware", "\(identity.variant.displayName) \(identity.version)"),
            ("Board", identity.board),
            ("MCU", identity.mcuName ?? "—"),
            ("Taken", "Read " + readAt.formatted(date: .omitted, time: .shortened)),
            ("Type", "Live settings"),
            ("Folder", "—"),
            ("Label", "—"),
        ]
        settingsFile = .diff
        loadText = { diff }
        date = readAt
    }

    var date: Date
}

/// Side-by-side comparison of two snapshots (or a snapshot and the board): metadata, then the settings that differ.
struct SnapshotCompareView: View {
    @State private var a: CompareSide
    @State private var b: CompareSide
    @State private var mode: Mode = .settings
    @State private var search = ""
    @State private var changes: [SettingChange] = []
    @State private var textLines: [SettingsComparison.TextLine] = []
    @State private var loaded = false
    var onClose: (() -> Void)?

    enum Mode: String, CaseIterable, Identifiable {
        case settings = "Settings", text = "Text"
        var id: String { rawValue }
    }

    /// Two snapshots: the older one goes on the left.
    init(first: Snapshot, second: Snapshot) {
        let ordered = [first, second].sorted { $0.sidecar.createdAt < $1.sidecar.createdAt }
        _a = State(initialValue: CompareSide(snapshot: ordered[0]))
        _b = State(initialValue: CompareSide(snapshot: ordered[1]))
    }

    init(left: CompareSide, right: CompareSide, onClose: (() -> Void)? = nil) {
        _a = State(initialValue: left)
        _b = State(initialValue: right)
        self.onClose = onClose
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Label("Compare", systemImage: "arrow.left.arrow.right").font(.title2.weight(.semibold))
                    Spacer()
                    Button("Swap", systemImage: "arrow.left.arrow.right") { swap(&a, &b) }
                        .help("Swap left and right")
                    if let onClose {
                        Button("Done", action: onClose).keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                    }
                }
                header
                if a.settingsFile != b.settingsFile {
                    InlineBanner(systemImage: "info.circle", title: "A diff compared with a dump",
                                 message: "One side is a `diff all` (changed settings only), the other a full `dump all`. Settings missing from the diff are at their defaults, so they show up as “only in” one side.",
                                 tint: Color.themeAccent)
                }
                controls
                if !loaded {
                    ProgressView().frame(maxWidth: .infinity)
                } else if mode == .settings {
                    settingsList
                } else {
                    textList
                }
            }
            .padding(20)
            .frame(maxWidth: 1200, alignment: .leading)
        }
        .task(id: "\(a.id)|\(b.id)") { await load() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            card(a, other: b, tint: Color.neutralTint, title: "A · \(a.title)")
            Image(systemName: "arrow.right").font(.title2).foregroundStyle(Color.subtle).padding(.top, 40)
                .accessibilityHidden(true)
            card(b, other: a, tint: Color.themeAccent, title: "B · \(b.title)")
        }
    }

    private func card(_ side: CompareSide, other: CompareSide, tint: Color, title: String) -> some View {
        let otherRows = Dictionary(uniqueKeysWithValues: other.rows)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(tint).lineLimit(1)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                ForEach(side.rows, id: \.0) { row in
                    let differs = !["Taken", "Label", "Folder", "Type"].contains(row.0) && otherRows[row.0] != row.1
                    GridRow {
                        Text(row.0).foregroundStyle(Color.subtle)
                        Text(row.1)
                            .fontWeight(differs ? .semibold : .regular)
                            .foregroundStyle(differs ? Color.themeAccent : .primary)
                            .lineLimit(1)
                            .textSelection(.enabled)
                    }
                    .font(.callout)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(tint.opacity(0.06)), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("View", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 180)
            Text(summary).font(.callout).foregroundStyle(Color.subtle).lineLimit(1)
            Spacer()
            TextField("Search", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
        }
    }

    private var summary: String {
        guard loaded else { return "" }
        if changes.isEmpty { return "The settings are identical." }
        let changed = changes.filter { $0.kind == .changed }.count
        let onlyA = changes.filter { $0.kind == .onlyInA }.count
        let onlyB = changes.filter { $0.kind == .onlyInB }.count
        var parts = ["\(changes.count) difference\(changes.count == 1 ? "" : "s")"]
        if changed > 0 { parts.append("\(changed) changed") }
        if onlyA > 0 { parts.append("\(onlyA) only in A") }
        if onlyB > 0 { parts.append("\(onlyB) only in B") }
        return parts.joined(separator: " · ")
    }

    // MARK: Settings view

    private var filteredChanges: [SettingChange] {
        guard !search.isEmpty else { return changes }
        return changes.filter {
            "\($0.section) \($0.name) \($0.a ?? "") \($0.b ?? "")".localizedCaseInsensitiveContains(search)
        }
    }

    private var sections: [(String, [SettingChange])] {
        var order: [String] = []
        var grouped: [String: [SettingChange]] = [:]
        for change in filteredChanges {
            if grouped[change.section] == nil { order.append(change.section) }
            grouped[change.section, default: []].append(change)
        }
        return order.map { ($0, grouped[$0]!) }
    }

    @ViewBuilder
    private var settingsList: some View {
        if changes.isEmpty {
            ContentUnavailableView("No Differences", systemImage: "checkmark.seal",
                                   description: Text("Both sides have exactly the same settings."))
        } else if filteredChanges.isEmpty {
            ContentUnavailableView.search(text: search)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(sections, id: \.0) { section, items in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(section == "main" ? "Main" : section.capitalized)
                            .font(.headline)
                            .padding(.bottom, 6)
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 0) {
                            GridRow {
                                Text("Setting"); Text("A"); Text(""); Text("B")
                                Spacer().gridCellUnsizedAxes(.vertical)
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.subtle)
                            .padding(.vertical, 4)
                            ForEach(items) { change in
                                Divider().gridCellUnsizedAxes(.horizontal)
                                GridRow {
                                    Text(change.name)
                                        .font(.system(.callout, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(minWidth: 260, alignment: .leading)
                                    value(change.a, removed: change.kind == .onlyInA)
                                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(Color.faint)
                                    value(change.b, added: change.kind == .onlyInB, changed: change.kind == .changed)
                                }
                                .padding(.vertical, 5)
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 12))
                }
            }
        }
    }

    private func value(_ text: String?, removed: Bool = false, added: Bool = false, changed: Bool = false) -> some View {
        Group {
            if let text {
                Text(text.isEmpty ? "(set)" : text)
                    .foregroundStyle(removed ? Color.red : added ? Color.themeAccent : changed ? Color.themeAccent : .primary)
                    .fontWeight(changed || added || removed ? .semibold : .regular)
            } else {
                Text("—").foregroundStyle(Color.faint)
            }
        }
        .font(.system(.callout, design: .monospaced))
        .lineLimit(2)
        .textSelection(.enabled)
    }

    // MARK: Text view

    private var textList: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(textLines.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) }) { line in
                HStack(spacing: 8) {
                    Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ")
                        .frame(width: 12)
                        .foregroundStyle(line.kind == .added ? Color.themeAccent : line.kind == .removed ? .red : .secondary)
                    Text(line.text)
                        .foregroundStyle(line.kind == .same ? .secondary : .primary)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .font(.system(.callout, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 1)
                .background(line.kind == .added ? Color.themeAccent.opacity(0.14) : line.kind == .removed ? Color.red.opacity(0.14) : .clear)
            }
        }
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 12))
    }

    // MARK: Loading

    private func load() async {
        loaded = false
        let loadA = a.loadText, loadB = b.loadText
        let (textA, textB) = await Task.detached { (await loadA(), await loadB()) }.value
        changes = SettingsComparison.compare(textA, textB)
        textLines = SettingsComparison.textDiff(textA, textB)
        loaded = true
    }
}
