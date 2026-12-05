import Foundation

/// `YYYY-MM-DD_HHMM_<VARIANT>_<VERSION>_<TARGET>[_<label>]`
public enum SnapshotNaming {
    public enum FileType: String, CaseIterable, Sendable {
        case image = "bin"
        case diff = "diff.txt"
        case dump = "dump.txt"
        case sidecar = "json"
    }

    public static func baseName(date: Date, variant: FirmwareVariant, version: String, board: String,
                                label: String, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let stamp = String(format: "%04d-%02d-%02d_%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
        var parts = [stamp, variant.rawValue, sanitize(version, fallback: "unknown"), sanitize(board, fallback: "UNKNOWN").uppercased()]
        let cleanLabel = sanitize(label, fallback: "")
        if !cleanLabel.isEmpty { parts.append(cleanLabel) }
        return parts.joined(separator: "_")
    }

    public static func baseName(for sidecar: SnapshotSidecar, timeZone: TimeZone = .current) -> String {
        baseName(date: sidecar.createdAt, variant: sidecar.variant, version: sidecar.version,
                 board: sidecar.board, label: sidecar.label, timeZone: timeZone)
    }

    /// Whether a folder name follows the snapshot naming pattern (`YYYY-MM-DD_HHMM_…`).
    public static func looksLikeSnapshotName(_ name: String) -> Bool {
        name.wholeMatch(of: /\d{4}-\d{2}-\d{2}_\d{4}_.+/) != nil
    }

    public static func fileName(_ base: String, _ type: FileType) -> String { "\(base).\(type.rawValue)" }

    /// Keeps letters, digits, `.` and `-`; spaces and other separators become `-`; no leading/trailing dashes.
    /// Underscores are reserved as field separators.
    public static func sanitize(_ text: String, fallback: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: .init(identifier: "en_US_POSIX"))
        var out = ""
        var lastWasDash = false
        for scalar in folded.unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) || scalar == "." {
                out.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash && !out.isEmpty {
                out.append("-")
                lastWasDash = true
            }
        }
        while out.contains("..") { out = out.replacingOccurrences(of: "..", with: ".") }
        while let first = out.first, first == "-" || first == "." { out.removeFirst() }
        while let last = out.last, last == "-" || last == "." { out.removeLast() }
        if out.count > 60 { out = String(out.prefix(60)) }
        return out.isEmpty ? fallback : out
    }
}
