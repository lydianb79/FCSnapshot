import AppKit
import SwiftUI

/// Custom About window: app info plus the "Created by Rock FPV" credit.
struct AboutView: View {
    static let youtubeURL = URL(string: "https://www.youtube.com/rockfpv")!

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)
                Text("FC Snapshot")
                    .font(.title.weight(.bold))
                Text(version)
                    .font(.callout)
                    .foregroundStyle(Color.subtle)
                Text("Back up and restore Betaflight and INAV flight controllers.")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Color.subtle)
            }

            Divider()

            Link(destination: Self.youtubeURL) {
                HStack(spacing: 14) {
                    Image("RockFPVLogo")
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Created by Rock FPV")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        Label("youtube.com/rockfpv", systemImage: "play.rectangle.fill")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.red)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                        .foregroundStyle(Color.subtle)
                }
                .padding(12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 16))
            .help("Open the Rock FPV YouTube channel")
            .pointerStyle(.link)

            Text("© 2026 Rock FPV")
                .font(.caption)
                .foregroundStyle(Color.faint)
        }
        .padding(28)
        .frame(width: 380)
    }
}
