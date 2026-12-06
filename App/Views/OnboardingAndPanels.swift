import FCKit
import SwiftUI

/// Shown when dfu-util or picotool is missing.
struct ToolsOnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    static let homebrewInstallCommand =
        #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#

    private var missing: [ExternalTool] { model.missingTools }
    private var installed: [ExternalTool] { ExternalTool.allCases.filter { model.toolPaths[$0] != nil } }
    private var needsHomebrew: Bool { model.homebrewURL == nil && !missing.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Install the flash tools", systemImage: "wrench.and.screwdriver.fill")
                .font(.title2.weight(.semibold))
            Text("Some boards need a small open-source command-line tool to read and write the flash. It's installed once with Homebrew, the standard package manager for macOS. Settings backups and restores never need it.")
                .fixedSize(horizontal: false, vertical: true)

            if needsHomebrew {
                homebrewCard
            }

            if missing.isEmpty {
                Label("All flash tools are installed.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.themeAccent)
            } else {
                toolsCard
            }

            if !installed.isEmpty && !missing.isEmpty {
                Text("Already installed: " + installed.map(\.rawValue).joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("Installed the tools somewhere else? Point FC Snapshot to the folder that contains them. This is not your snapshot library.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Locate dfu-util / picotool Manually…") { chooseFolder() }
                    .help("Only needed if the tools are not in /opt/homebrew/bin, /usr/local/bin or your PATH")
                Spacer()
                Button("Check Again") {
                    model.refreshTools()
                    if model.missingTools.isEmpty { dismiss() }
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(24)
        .frame(width: 600)
        .onAppear { model.refreshTools() }
    }

    private var homebrewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                stepNumber(1)
                Text("Install Homebrew").font(.headline)
                Spacer()
                Link("brew.sh", destination: URL(string: "https://brew.sh")!)
                    .font(.callout)
            }
            Text("Homebrew isn't installed on this Mac. Open Terminal, paste this command and press Return:")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            CommandLine(text: Self.homebrewInstallCommand)
            Text("It asks for your Mac password and may install Apple's Command Line Tools first. When it finishes, run the commands it prints under “Next steps” (they add brew to your PATH), then continue below.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(Color.themeAccent.opacity(0.08)), in: .rect(cornerRadius: 14))
    }

    private var toolsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if needsHomebrew { stepNumber(2) }
                Text(needsHomebrew ? "Install the tools" : "Install with Homebrew").font(.headline)
            }
            ForEach(missing, id: \.self) { tool in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "circle.dashed").foregroundStyle(Color.themeAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tool.rawValue).font(.callout.weight(.semibold).monospaced())
                        Text(tool.purpose).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(tool.neededWhen).font(.caption.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("In Terminal, run:").font(.callout)
            CommandLine(text: "brew install " + missing.map(\.rawValue).joined(separator: " "))
            Text("Don't have such a board? Skip this — you can install the tools later from Device ▸ Install Flash Tools…")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
    }

    private func stepNumber(_ n: Int) -> some View {
        Text("\(n)")
            .font(.callout.weight(.bold))
            .frame(width: 22, height: 22)
            .background(.tint.opacity(0.2), in: .circle)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Use Folder"
        panel.message = "Choose the folder that contains dfu-util and/or picotool."
        if panel.runModal() == .OK, let url = panel.url { model.toolDirectory = url }
    }
}

struct CommandLine: View {
    let text: String

    var body: some View {
        HStack {
            Text(text).font(.callout.monospaced()).textSelection(.enabled)
            Spacer()
            Button("Copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Copy command")
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }
}

/// Collapsible console: MSP, CLI, bootloader and tool activity.
struct LogPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var log = model.log
        VStack(spacing: 0) {
            HStack {
                Label("Log", systemImage: "terminal").font(.headline)
                Spacer()
                Toggle("Debug", isOn: $log.showDebug).toggleStyle(.checkbox).controlSize(.small)
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.log.exportText, forType: .string)
                }
                Button("Clear", systemImage: "trash") { model.log.clear() }
                Button("Hide", systemImage: "chevron.down") { withAnimation(.snappy) { model.showLog = false } }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            LogEntriesView()
        }
        .frame(height: 200)
        .background(Color.black.opacity(0.3))
    }

}

/// The scrolling list of log entries, shared by the log panel and the operation sheets.
struct LogEntriesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let log = model.log
        ScrollViewReader { proxy in
            List(log.visibleEntries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.date, format: .dateTime.hour().minute().second())
                        .foregroundStyle(.tertiary)
                    Text(entry.category.rawValue)
                        .foregroundStyle(color(entry.category))
                        .frame(width: 72, alignment: .leading)
                    Text(entry.message)
                        .foregroundStyle(entry.level >= .warning ? (entry.level == .error ? .red : Color.themeAccent) : .primary)
                        .textSelection(.enabled)
                }
                .font(.system(.caption, design: .monospaced))
                .listRowSeparator(.hidden)
                .id(entry.id)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 16)
            .onAppear { if let id = log.visibleEntries.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
            .onChange(of: log.visibleEntries.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private func color(_ category: LogCategory) -> Color {
        switch category {
        case .bootloader: Color.themeAccent
        case .msp, .cli, .tool, .device: Color.neutralTint
        case .app: .secondary
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Library") {
                LabeledContent("Folder") {
                    HStack {
                        Text(model.libraryURL?.path ?? "Not chosen").lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Change…") { model.chooseLibraryFolder() }
                    }
                }
            }
            GitHubSettingsSection()
            Section("General") {
                Toggle("Show FC Snapshot in the menu bar", isOn: $model.showMenuBarExtra)
            }
            Section("Bootloader") {
                Toggle("Ask before rebooting the FC into DFU", isOn: $model.askBeforeDFU)
            }
            Section {
                Toggle("Tick “Back up the board first” by default", isOn: $model.safetyBackup)
                Toggle("Include the firmware in firmware restores (reads the flash first)", isOn: $model.safetyBackupReadsFlash)
            } header: {
                Text("Safety")
            } footer: {
                Text("Every restore confirmation has a “Back up the board first” option. It saves the board's current settings — and for firmware restores its flash — into the “Auto” folder before anything is overwritten, so the restore can be undone.")
            }
            Section("Tools") {
                ForEach(ExternalTool.allCases, id: \.self) { tool in
                    let missing = model.missingTools.contains(tool)
                    LabeledContent(tool.rawValue) {
                        Text(model.toolPaths[tool]?.path
                             ?? (missing ? "Not found — \(tool.installCommand)" : "Not needed — built-in DFU is on"))
                            .foregroundStyle(missing ? Color.themeAccent : .secondary)
                            .textSelection(.enabled)
                    }
                }
                Toggle(isOn: $model.useNativeDFU) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use built-in DFU instead of dfu-util")
                        Text("Talks to STM32/AT32/APM32-style bootloaders directly over USB, so dfu-util isn't needed. If a board misbehaves, switch it off to use dfu-util instead. RP2350 boards still use picotool.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                LabeledContent("Tool location") {
                    HStack {
                        Text(model.toolDirectory?.path ?? "Automatic (/opt/homebrew/bin, /usr/local/bin, PATH)")
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Button("Locate Manually…") {
                            let panel = NSOpenPanel()
                            panel.message = "Choose the folder that contains dfu-util and/or picotool."
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            if panel.runModal() == .OK { model.toolDirectory = panel.url }
                        }
                        if model.toolDirectory != nil {
                            Button("Clear") { model.toolDirectory = nil }
                        }
                    }
                }
            }
            Section {
                Toggle("Simulation mode", isOn: $model.simulationEnabled)
            } header: {
                Text("Testing")
            } footer: {
                Text("Replaces real USB devices with simulated flight controllers (one per bootloader family) so every flow can be tried without hardware.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(width: 560, height: 720)
    }
}

/// Starts a new copy of the app, then quits this one.
@MainActor func relaunchApp() {
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}

private extension ExternalTool {
    /// When the tool is actually required, for the install sheet.
    var neededWhen: String {
        switch self {
        case .dfuUtil: "Only needed for Firmware + Settings backups and restores while the built-in DFU is switched off (Settings ▸ Tools)."
        case .picotool: "Only needed for Firmware + Settings backups and restores of RP2350 boards. Every other board works without it."
        }
    }
}
