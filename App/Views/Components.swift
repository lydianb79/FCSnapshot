import FCKit
import SwiftUI

extension FirmwareVariant {
    /// Accent colour per firmware: Betaflight uses the theme accent, INAV the theme's neutral tint.
    @MainActor var accent: Color {
        switch self {
        case .betaflight: Color.themeAccent
        case .inav: Color.neutralTint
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
            .foregroundStyle(kind == .full ? Color.themeAccent : Color.neutralTint)
            .background((kind == .full ? Color.themeAccent : Color.neutralTint).opacity(0.14), in: .capsule)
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
        case .firmware: Color.neutralTint
        case .bootloader: Color.themeAccent
        case .notResponding: .red
        case .busy: Color.themeAccent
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
                Text(recovery).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
            }
            if let manualCommand, !manualCommand.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Manual recovery command").font(.caption.weight(.semibold)).foregroundStyle(Color.subtle)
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
    var tint: Color = Color.themeAccent
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage).foregroundStyle(tint).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(message).font(.callout).foregroundStyle(Color.subtle).fixedSize(horizontal: false, vertical: true)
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

// MARK: - Design system

extension SnapshotKind {
    @MainActor var tint: Color { self == .full ? Color.themeAccent : Color.neutralTint }
    var symbol: String { self == .full ? "memorychip.fill" : "slider.horizontal.3" }
    var title: String { self == .full ? "Firmware + Settings" : "Settings" }
}

/// A rounded square with a symbol — the app's visual "noun". Its look follows the theme.
struct IconTile: View {
    let systemImage: String
    let tint: Color
    var size: CGFloat = 36

    var body: some View {
        let theme = ThemeStore.shared.theme
        let radius = min(size * 0.26, theme.cornerRadius * size / 40 + 2)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            switch theme.tileStyle {
            case .filled:
                shape.fill(LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.72)], startPoint: .top, endPoint: .bottom))
                shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            case .soft:
                shape.fill(tint.opacity(0.18))
                shape.strokeBorder(tint.opacity(0.35), lineWidth: 0.75)
            case .outlined:
                shape.strokeBorder(tint, lineWidth: 1.25)
            }
            Image(systemName: systemImage)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(theme.tileStyle == .filled ? Color.white : tint)
        }
        .frame(width: size, height: size)
        .shadow(color: tint.opacity(theme.glow ? 0.55 : (theme.tileStyle == .filled ? 0.25 : 0)),
                radius: theme.glow ? size * 0.22 : size * 0.08, y: theme.glow ? 0 : size * 0.04)
        .accessibilityHidden(true)
    }
}

/// Small coloured capsule for states and categories.
struct Pill: View {
    let text: String
    var systemImage: String?
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).font(.caption2.weight(.bold)) }
            Text(text).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(tint)
        .background(tint.opacity(0.14), in: .capsule)
        .fixedSize()
    }
}

/// A readable content surface. Fill, border and corners follow the theme.
struct CardModifier: ViewModifier {
    var padding: CGFloat = 16

    func body(content: Content) -> some View {
        let theme = ThemeStore.shared.theme
        let shape = RoundedRectangle(cornerRadius: theme.cornerRadius, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                switch theme.cardStyle {
                case .solid: shape.fill(theme.surface)
                case .glass: shape.fill(theme.surface).background(.ultraThinMaterial, in: shape)
                case .outline: shape.fill(Color.white.opacity(0.02))
                }
            }
            .overlay(shape.strokeBorder(theme.cardStyle == .outline ? Color.white.opacity(0.22) : Color.white.opacity(0.08),
                                        lineWidth: theme.cardStyle == .outline ? 1 : 0.5))
            .shadow(color: .black.opacity(theme.cardStyle == .outline ? 0 : 0.25), radius: 8, y: 3)
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View { modifier(CardModifier(padding: padding)) }
}

/// Section title inside cards and panels.
struct CardHeader<Trailing: View>: View {
    let title: String
    var systemImage: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage { Image(systemName: systemImage).foregroundStyle(Color.subtle) }
            Text(title).font(.headline)
            Spacer()
            trailing()
        }
    }
}

extension CardHeader where Trailing == EmptyView {
    init(title: String, systemImage: String? = nil) {
        self.init(title: title, systemImage: systemImage) { EmptyView() }
    }
}

/// Label above value — easier to scan than a two-column grid in narrow places.
struct Fact: View {
    let label: String
    let value: String
    var monospaced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(Color.subtle)
            Text(value.isEmpty ? "—" : value)
                .font(monospaced ? .callout.monospaced() : .callout)
                .lineLimit(1)
                .minimumScaleFactor(0.7)   // shrink rather than cut long names (e.g. targets, MCUs)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Syntax colouring for Betaflight / INAV CLI text.
@MainActor enum CLIHighlighter {
    static func highlight(_ text: String, search: String = "") -> AttributedString {
        var result = AttributedString()
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            var attributed = highlight(line: String(line))
            if !search.isEmpty, line.localizedCaseInsensitiveContains(search) {
                attributed.backgroundColor = Color.themeAccent.opacity(0.3)
            }
            result += attributed + AttributedString("\n")
        }
        return result
    }

    static func highlight(line: String) -> AttributedString {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("#") {
            var a = AttributedString(line)
            a.foregroundColor = .secondary
            return a
        }
        let words = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
        guard let command = words.first else { return AttributedString(line) }
        let rest = words.count > 1 ? words[1] : ""

        func piece(_ s: String, _ color: Color, bold: Bool = false) -> AttributedString {
            var a = AttributedString(s)
            a.foregroundColor = color
            if bold { a.font = .system(.body, design: .monospaced).weight(.semibold) }
            return a
        }

        switch command {
        case "set":
            let parts = rest.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            var a = piece("set ", .secondary) + piece(parts.first ?? "", .primary)
            if parts.count > 1 { a += piece(" = ", .secondary) + piece(parts[1], Color.themeAccent) }
            return a
        case "feature":
            return piece("feature ", .secondary) + piece(rest, rest.hasPrefix("-") ? .red : Color.themeAccent)
        case "profile", "rateprofile", "battery_profile", "mixer_profile", "batch":
            return piece(trimmed, .primary, bold: true)
        default:
            return piece(command, Color.subtle) + piece(rest.isEmpty ? "" : " " + rest, .primary)
        }
    }
}

// MARK: - Readable secondary text

extension Color {
    /// Secondary text with enough contrast on cards in light and dark mode (the system .secondary is too faint there).
    static let subtle = Color.primary.opacity(0.72)
    /// For placeholders and decorations only, never for information.
    static let faint = Color.primary.opacity(0.45)
}

/// The installed firmware, prominently: "INAV 7.1.2" in the firmware's colour.
struct FirmwareBadge: View {
    let variant: FirmwareVariant
    let version: String
    var prefix: String?

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: variant.symbol).font(.caption.weight(.bold))
            if let prefix { Text(prefix).fontWeight(.regular) }
            Text("\(variant.displayName) \(version)")
        }
        .font(.callout.weight(.semibold))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .foregroundStyle(variant.accent)
        .lineLimit(1)
        .minimumScaleFactor(0.75)   // shrinks a little instead of overflowing a narrow card
        .background(variant.accent.opacity(0.16), in: .capsule)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(prefix.map { $0 + " " } ?? "")\(variant.displayName) \(version)")
    }
}
