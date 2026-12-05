import FCKit
import SwiftUI

extension FirmwareVariant {
    /// Accent colour per firmware: Betaflight amber, INAV blue.
    var accent: Color {
        switch self {
        case .betaflight: Color(red: 1.0, green: 0.68, blue: 0.0)
        case .inav: Color(red: 0.16, green: 0.56, blue: 0.95)
        case .unknown: .gray
        }
    }

    var symbol: String {
        switch self {
        case .betaflight: "bolt.fill"
        case .inav: "location.north.line.fill"
        case .unknown: "questionmark.circle"
        }
    }
}

struct VariantBadge: View {
    let variant: FirmwareVariant
    var compact = false

    var body: some View {
        Text(compact ? variant.rawValue : variant.displayName)
            .font(.caption.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(variant.accent)
            .background(variant.accent.opacity(0.16), in: .capsule)
            .accessibilityLabel(variant.displayName)
    }
}

struct KindBadge: View {
    let kind: SnapshotKind

    var body: some View {
        Label(kind == .full ? "Firmware + Settings" : "Settings", systemImage: kind == .full ? "memorychip.fill" : "slider.horizontal.3")
            .font(.caption2.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(kind == .full ? Color.green : Color.purple)
            .background((kind == .full ? Color.green : Color.purple).opacity(0.14), in: .capsule)
            .help(kind == .full ? "Bit-exact image of the whole flash (firmware + settings), plus diff all / dump all"
                                : "Settings only (diff all / dump all), no firmware image")
            .accessibilityLabel(kind == .full ? "Firmware and settings snapshot" : "Settings snapshot")
    }
}

struct ModeBadge: View {
    enum Mode { case firmware, bootloader, notResponding, busy, identifying }
    let mode: Mode

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
                .shadow(color: color.opacity(0.7), radius: 3)
            Text(title).font(.caption.weight(.medium))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Mode: \(title)")
    }

    var title: String {
        switch mode {
        case .firmware: "Firmware running"
        case .bootloader: "Bootloader (DFU)"
        case .notResponding: "Not responding"
        case .busy: "Port busy"
        case .identifying: "Connecting…"
        }
    }

    var color: Color {
        switch mode {
        case .firmware: .green
        case .bootloader: .orange
        case .notResponding: .red
        case .busy: .yellow
        case .identifying: .secondary
        }
    }
}

/// A plain-language error with recovery text and the raw details behind a disclosure.
struct ErrorDetailView: View {
    let error: FCError
    var manualCommand: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(error.title, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.red)
            Text(error.message).fixedSize(horizontal: false, vertical: true)
            if let recovery = error.recovery {
                Text(recovery).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let manualCommand, !manualCommand.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Manual recovery command").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    HStack(alignment: .top) {
                        Text(manualCommand)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Copy", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(manualCommand, forType: .string)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Copy command")
                    }
                    .padding(8)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                }
            }
            if let details = error.details, !details.isEmpty {
                DisclosureGroup("Details") {
                    ScrollView {
                        Text(details)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                }
                .font(.callout)
            }
        }
    }
}

/// Inline banner for non-modal problems.
struct InlineBanner: View {
    let systemImage: String
    let title: String
    let message: String
    var tint: Color = .orange
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage).foregroundStyle(tint).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let actionTitle, let action {
                Button(actionTitle, action: action).controlSize(.small)
            }
        }
        .padding(10)
        .glassEffect(.regular.tint(tint.opacity(0.12)), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

extension Snapshot {
    var sizeText: String {
        guard let imageSize else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(imageSize), countStyle: .binary)
    }
}

func hex(_ value: UInt32) -> String { String(format: "0x%08X", value) }
