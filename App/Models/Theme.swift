import SwiftUI

/// The selectable app themes. All are dark; each changes colours, surfaces, corner shapes and type.
enum AppTheme: String, CaseIterable, Identifiable, Codable {
    case ember, abyss, carbon, synthwave, racing, moss

    var id: String { rawValue }

    enum CardStyle { case solid, glass, outline }
    enum TileStyle { case filled, soft, outlined }

    var name: String {
        switch self {
        case .ember: "Ember"
        case .abyss: "Abyss"
        case .carbon: "Carbon"
        case .synthwave: "Synthwave"
        case .racing: "Racing"
        case .moss: "Moss"
        }
    }

    var summary: String {
        switch self {
        case .ember: "Warm graphite with an orange accent — the classic look."
        case .abyss: "Deep-sea navy, ice-blue highlights, soft glass and rounded type."
        case .carbon: "Pure black, hairline outlines, sharp corners and monospaced type."
        case .synthwave: "Night-purple gradient with hot-pink glow and big round shapes."
        case .racing: "Near-black with racing red, tight corners and condensed type."
        case .moss: "Dark forest tones, sage accents and a calm serif."
        }
    }

    var accent: Color {
        switch self {
        case .ember: Color(red: 1.00, green: 0.56, blue: 0.18)
        case .abyss: Color(red: 0.30, green: 0.76, blue: 0.98)
        case .carbon: Color(red: 0.58, green: 0.63, blue: 0.70)
        case .synthwave: Color(red: 1.00, green: 0.27, blue: 0.62)
        case .racing: Color(red: 0.90, green: 0.14, blue: 0.18)
        case .moss: Color(red: 0.52, green: 0.72, blue: 0.48)
        }
    }

    /// Second, quieter tint used next to the accent (settings snapshots, neutral states).
    var neutral: Color {
        switch self {
        case .ember: Color(white: 0.62)
        case .abyss: Color(red: 0.48, green: 0.58, blue: 0.72)
        case .carbon: Color(white: 0.45)
        case .synthwave: Color(red: 0.60, green: 0.50, blue: 0.80)
        case .racing: Color(white: 0.55)
        case .moss: Color(red: 0.62, green: 0.60, blue: 0.50)
        }
    }

    /// Window background, top to bottom.
    var background: [Color] {
        switch self {
        case .ember: [Color(white: 0.13), Color(white: 0.09)]
        case .abyss: [Color(red: 0.04, green: 0.09, blue: 0.18), Color(red: 0.01, green: 0.03, blue: 0.08)]
        case .carbon: [.black, .black]
        case .synthwave: [Color(red: 0.17, green: 0.05, blue: 0.26), Color(red: 0.05, green: 0.02, blue: 0.11)]
        case .racing: [Color(red: 0.11, green: 0.05, blue: 0.05), Color(red: 0.04, green: 0.03, blue: 0.03)]
        case .moss: [Color(red: 0.08, green: 0.11, blue: 0.08), Color(red: 0.03, green: 0.05, blue: 0.04)]
        }
    }

    /// Fill of cards and panels.
    var surface: Color {
        switch self {
        case .ember: Color(white: 0.17)
        case .abyss: Color(red: 0.55, green: 0.75, blue: 1.0).opacity(0.07)
        case .carbon: .clear
        case .synthwave: Color(red: 0.22, green: 0.09, blue: 0.32)
        case .racing: Color(red: 0.15, green: 0.09, blue: 0.09)
        case .moss: Color(red: 0.12, green: 0.16, blue: 0.12)
        }
    }

    var cardStyle: CardStyle {
        switch self {
        case .ember, .synthwave, .racing, .moss: .solid
        case .abyss: .glass
        case .carbon: .outline
        }
    }

    var tileStyle: TileStyle {
        switch self {
        case .ember, .synthwave, .racing: .filled
        case .abyss, .moss: .soft
        case .carbon: .outlined
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .ember: 14
        case .abyss: 20
        case .carbon: 3
        case .synthwave: 22
        case .racing: 6
        case .moss: 12
        }
    }

    var fontDesign: Font.Design {
        switch self {
        case .ember, .racing: .default
        case .abyss, .synthwave: .rounded
        case .carbon: .monospaced
        case .moss: .serif
        }
    }

    var fontWidth: Font.Width {
        self == .racing ? .condensed : .standard
    }

    /// Accent glow around tiles and the active card edge.
    var glow: Bool { self == .synthwave || self == .abyss }

    /// Nearest macOS accent colour (AppleAccentColor code). macOS reads it at launch and uses it
    /// for the parts SwiftUI's tint can't reach, such as the sidebar selection.
    var systemAccentCode: Int {
        switch self {
        case .ember: 1      // orange
        case .abyss: 4      // blue
        case .carbon: -1    // graphite
        case .synthwave: 6  // pink
        case .racing: 0     // red
        case .moss: 3       // green
        }
    }

    var backgroundGradient: LinearGradient {
        LinearGradient(colors: background, startPoint: .top, endPoint: .bottom)
    }
}

/// Holds the chosen theme; views read it during `body`, so a change redraws them.
@MainActor @Observable
final class ThemeStore {
    static let shared = ThemeStore()

    var theme: AppTheme {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: "theme")
            Self.applySystemAccent(theme)
        }
    }

    /// True when the sidebar selection colour still shows the previous theme (it updates on relaunch).
    var systemAccentPending: Bool { theme != launchTheme }
    private let launchTheme: AppTheme

    private init() {
        let saved = UserDefaults.standard.string(forKey: "theme").flatMap(AppTheme.init(rawValue:)) ?? .abyss
        theme = saved
        launchTheme = saved
    }

    /// Writes the app's own accent preference. Call before NSApplication starts so it applies this launch.
    nonisolated static func applySystemAccent(_ theme: AppTheme? = nil) {
        let theme = theme ?? UserDefaults.standard.string(forKey: "theme").flatMap(AppTheme.init(rawValue:)) ?? .abyss
        UserDefaults.standard.set(theme.systemAccentCode, forKey: "AppleAccentColor")
    }
}

extension Color {
    /// Accent of the current theme. Use instead of `Color.accentColor`.
    @MainActor static var themeAccent: Color { ThemeStore.shared.theme.accent }
    /// Calm second tint of the current theme.
    @MainActor static var neutralTint: Color { ThemeStore.shared.theme.neutral }
}

/// Applies the current theme to a window's content: tint, type, dark appearance and background.
struct ThemedWindow: ViewModifier {
    var background = true

    func body(content: Content) -> some View {
        let theme = ThemeStore.shared.theme
        content
            .tint(theme.accent)
            .fontDesign(theme.fontDesign)
            .fontWidth(theme.fontWidth)
            .preferredColorScheme(.dark)
            .containerBackground(theme.backgroundGradient, for: .window)
            .animation(.smooth, value: theme)
    }
}

extension View {
    func themed() -> some View { modifier(ThemedWindow()) }
}
