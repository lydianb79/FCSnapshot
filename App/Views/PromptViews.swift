import FCKit
import SwiftUI

/// Questions a workflow asks while it runs.
struct PromptView: View {
    let pending: OperationModel.PendingPrompt
    let operation: OperationModel
    @State private var overrideAccepted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch pending.prompt {
            case .confirmBootloaderReboot(let board):
                Label("Reboot into bootloader?", systemImage: "arrow.down.to.line.circle").font(.title2.weight(.semibold))
                Text("\(board) will restart into its bootloader (DFU) mode so its flash can be accessed. It returns to normal firmware afterwards.")
                    .fixedSize(horizontal: false, vertical: true)
                buttons(confirm: "Reboot", role: nil)

            case .overrideWarnings(let warnings):
                Label("Check before writing", systemImage: "exclamationmark.triangle.fill")
                    .font(.title2.weight(.semibold)).foregroundStyle(Color.accentColor)
                ForEach(warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.circle").fixedSize(horizontal: false, vertical: true)
                }
                Toggle("I understand and want to write this snapshot anyway", isOn: $overrideAccepted)
                buttons(confirm: "Continue", role: .destructive, enabled: overrideAccepted)

            case .confirmRestore(let plan):
                RestoreComparisonView(plan: plan)
                safetyToggle(firmware: true)
                buttons(confirm: plan.keepsSettings ? "Write Firmware" : "Write Firmware + Settings", role: .destructive)

            case .confirmApplySettings(let diff, let warnings):
                Label("Restore these settings?", systemImage: "slider.horizontal.3").font(.title2.weight(.semibold))
                Text("Each line is sent to the CLI, then `save` stores them and reboots the board.")
                    .foregroundStyle(.secondary)
                ForEach(warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(Color.accentColor).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    Text(diff)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(minHeight: 200, maxHeight: 320)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
                safetyToggle(firmware: false)
                buttons(confirm: "Restore & Save", role: .destructive)
            }
        }
        .padding(24)
        .frame(width: 620)
        .interactiveDismissDisabled()
    }

    /// Optional safety backup, prefilled from Settings.
    private func safetyToggle(firmware: Bool) -> some View {
        @Bindable var operation = operation
        return VStack(alignment: .leading, spacing: 2) {
            Toggle("Back up the board first", isOn: $operation.wantsSafetyBackup)
            Text(firmware
                 ? "Saves the board's current flash (and settings, if known) into the “Auto” folder before writing, so this restore can be undone. Takes as long as a backup."
                 : "Saves the board's current settings into the “Auto” folder before applying, so this restore can be undone.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func buttons(confirm: String, role: ButtonRole?, enabled: Bool = true) -> some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { operation.answer(false) }
                .keyboardShortcut(.cancelAction)
            Button(confirm, role: role) { operation.answer(true) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(!enabled)
        }
    }
}

/// Current board state → snapshot to be written, side by side.
struct RestoreComparisonView: View {
    let plan: RestorePlan

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(plan.keepsSettings ? "Restore firmware only?" : "Restore firmware + settings?", systemImage: "memorychip")
                .font(.title2.weight(.semibold))
            Text(plan.keepsSettings
                 ? "The snapshot's firmware is written, then the board's current settings (saved when it entered DFU) are put back."
                 : "The whole flash will be replaced. Everything on the board now — firmware and settings — is overwritten.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 12) {
                column(title: "Board now", systemImage: "cpu", rows: boardRows, tint: .secondary)
                Image(systemName: "arrow.right").font(.title2).foregroundStyle(.secondary).padding(.top, 40)
                    .accessibilityHidden(true)
                column(title: "Snapshot", systemImage: "externaldrive.fill", rows: snapshotRows, tint: plan.snapshot.variant.accent)
            }
            if !plan.report.warnings.isEmpty {
                ForEach(plan.report.warnings, id: \.self) {
                    Label($0, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(Color.accentColor)
                }
            }
        }
    }

    private var boardRows: [(String, String)] {
        let identity = plan.board.identity
        let target = plan.board.target
        return [
            ("Firmware", identity.map { "\($0.variant.displayName) \($0.version)" } ?? "Unknown (in bootloader)"),
            ("Board", identity?.board ?? "Unknown"),
            ("MCU", plan.board.family?.name ?? "Unknown"),
            ("Bootloader", target.map { "\($0.backend.rawValue) · \($0.usbID)" } ?? "—"),
            ("Flash", target.map { "\($0.regionName) @ \(hex($0.startAddress)), \(ByteCountFormatter.string(fromByteCount: Int64($0.size), countStyle: .binary))" } ?? "—"),
            ("Git", identity?.gitHash ?? "—"),
        ]
    }

    private var snapshotRows: [(String, String)] {
        let s = plan.snapshot
        return [
            ("Firmware", "\(s.variant.displayName) \(s.version)"),
            ("Board", s.board),
            ("MCU", s.mcu ?? SupportMatrix.shared.family(id: s.mcuFamily)?.name ?? "Unknown"),
            ("Bootloader", "\(s.backend?.rawValue ?? "—") · \(s.bootloader?.usbID.description ?? "—")"),
            ("Flash", s.flash.map { "\($0.regionName) @ \(hex($0.startAddress)), \(ByteCountFormatter.string(fromByteCount: Int64($0.size), countStyle: .binary))" } ?? "—"),
            ("Git", s.gitHash),
        ]
    }

    private func column(title: String, systemImage: String, rows: [(String, String)], tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage).font(.headline).foregroundStyle(tint)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                ForEach(rows, id: \.0) { row in
                    GridRow {
                        Text(row.0).foregroundStyle(.secondary)
                        Text(row.1).lineLimit(2).textSelection(.enabled)
                    }
                    .font(.callout)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(tint.opacity(0.08)), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

/// Illustrated guide for entering the bootloader by hand. Keeps watching for the device.
struct ManualBootloaderSheet: View {
    let kind: ManualEntryKind
    let familyName: String?
    let watching: Bool
    let onCancel: () -> Void
    @State private var pulse = false

    private var buttonName: String { kind == .bootsel ? "BOOTSEL" : "BOOT" }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Enter bootloader mode by hand", systemImage: "hand.point.up.left.fill")
                .font(.title2.weight(.semibold))
            Text(watching
                 ? "The board didn't switch to its bootloader by itself\(familyName.map { " (\($0))" } ?? ""). This is normal for some boards or broken firmware."
                 : "Use this if the firmware doesn't respond or is broken.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .center, spacing: 24) {
                illustration
                VStack(alignment: .leading, spacing: 10) {
                    step(1, "Unplug the USB cable.")
                    step(2, "Press and hold the \(buttonName) button\(kind == .bootButton ? " (or bridge the two BOOT pads)" : "").")
                    step(3, "Plug the USB cable back in while holding it.")
                    step(4, "Release the button after a second.")
                }
            }

            if watching {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Watching for the bootloader to appear…").foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button(watching ? "Cancel" : "Done", action: onCancel).keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 600)
        .onAppear { pulse = true }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(number)")
                .font(.callout.weight(.bold))
                .frame(width: 22, height: 22)
                .background(.tint.opacity(0.2), in: .circle)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// A stylised flight controller with the boot button highlighted and a USB plug.
    private var illustration: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14)
                .fill(LinearGradient(colors: [Color(red: 0.1, green: 0.35, blue: 0.2), Color(red: 0.05, green: 0.22, blue: 0.12)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 150, height: 150)
            ForEach(0..<4) { corner in
                Circle().strokeBorder(.white.opacity(0.5), lineWidth: 2).frame(width: 14, height: 14)
                    .offset(x: corner % 2 == 0 ? -58 : 58, y: corner < 2 ? -58 : 58)
            }
            RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.85)).frame(width: 46, height: 46)
                .overlay(Text("MCU").font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.7)))
            VStack(spacing: 2) {
                Circle().fill(Color.accentColor).frame(width: 18, height: 18)
                    .overlay(Circle().stroke(Color.accentColor.opacity(0.6), lineWidth: 6).scaleEffect(pulse ? 1.9 : 1).opacity(pulse ? 0 : 1))
                    .animation(.easeOut(duration: 1.2).repeatForever(autoreverses: false), value: pulse)
                Text(buttonName).font(.system(size: 9, weight: .bold)).foregroundStyle(Color.accentColor)
            }
            .offset(x: 38, y: 30)
            RoundedRectangle(cornerRadius: 2).fill(.gray).frame(width: 26, height: 12).offset(y: 75)
            Image(systemName: "cable.connector")
                .font(.system(size: 24))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(180))
                .offset(y: 102)
        }
        .frame(width: 170, height: 210)
        .accessibilityLabel("Illustration: flight controller with the \(buttonName) button highlighted next to the USB connector")
    }
}
