import Foundation

public enum SettingsFileKind: String, Codable, Sendable, Hashable {
    case diff, dump
}

/// What could be read from an existing `diff all` / `dump all` text file.
public struct ParsedSettingsFile: Sendable, Equatable {
    public var kind: SettingsFileKind
    public var variant: FirmwareVariant?
    public var version: String?
    public var targetName: String?
    public var boardName: String?
    public var boardIdentifier: String?
    public var gitHash: String?
    public var buildDate: String?
    public var text: String

    /// The board name the app would show for a board running this firmware.
    public var board: String? { boardName ?? targetName }
    /// Betaflight 4.4+ uses the MCU as target name.
    public var mcu: String? {
        guard variant == .betaflight, let targetName, SupportMatrix.shared.family(forMCU: targetName) != nil else { return nil }
        return targetName
    }
}

/// Reads settings files saved from the Betaflight / INAV CLI before FC Snapshot existed.
public enum SettingsFileParser {
    public static func parse(_ raw: String) -> ParsedSettingsFile {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var result = ParsedSettingsFile(kind: kind(of: text), text: text)

        // Betaflight: "# Betaflight / STM32F405 (S405) 4.5.1 Oct  1 2024 / 12:34:56 (77d01ba) MSP API: 1.46"
        if let m = text.firstMatch(of: /#\s*Betaflight\s*\/\s*(\S+)\s*\((\w+)\)\s+(\S+)\s+(.+?)\s*\/\s*(\S+)\s*\((\w+)\)/) {
            result.variant = .betaflight
            result.targetName = String(m.1)
            result.boardIdentifier = String(m.2)
            result.version = String(m.3)
            result.buildDate = "\(m.4) \(m.5)"
            result.gitHash = String(m.6)
        // INAV: "# INAV/MATEKF405 7.1.2 Jun  1 2024 / 12:00:00 (abc12345)"
        } else if let m = text.firstMatch(of: /#\s*INAV\s*\/\s*(\S+)\s+(\S+)\s+(.+?)\s*\/\s*(\S+)\s*\((\w+)\)/) {
            result.variant = .inav
            result.targetName = String(m.1)
            result.version = String(m.2)
            result.buildDate = "\(m.3) \(m.4)"
            result.gitHash = String(m.5)
        } else if text.localizedCaseInsensitiveContains("betaflight") {
            result.variant = .betaflight
        } else if text.contains("INAV") {
            result.variant = .inav
        }

        // Betaflight board name: "board_name SPEEDYBEEF405V4" or "# board: manufacturer_id: SPBE, board_name: SPEEDYBEEF405V4"
        if let m = text.firstMatch(of: /(?m)^\s*board_name\s+(\S+)/) {
            result.boardName = String(m.1)
        } else if let m = text.firstMatch(of: /board_name:\s*(\S+)/) {
            result.boardName = String(m.1).trimmingCharacters(in: CharacterSet(charactersIn: ","))
        }
        return result
    }

    static func kind(of text: String) -> SettingsFileKind {
        if text.range(of: #"(?m)^#\s*dump"#, options: .regularExpression) != nil { return .dump }
        if text.range(of: #"(?m)^#\s*diff"#, options: .regularExpression) != nil { return .diff }
        // No header: a dump lists every setting, a diff only the changed ones.
        let setLines = text.split(separator: "\n").filter { $0.hasPrefix("set ") }.count
        return setLines > 400 ? .dump : .diff
    }
}

extension SnapshotStore {
    /// Saves an existing settings file as a settings snapshot. The file goes into the matching
    /// `.diff.txt` or `.dump.txt`; the other one gets a short note.
    public func importSettings(text: String, kind: SettingsFileKind, sidecar: SnapshotSidecar, group: String? = nil) throws -> Snapshot {
        var sidecar = sidecar
        sidecar.settingsFile = kind
        let source = sidecar.importedFrom ?? "an imported file"
        let missing = "# Not available: this snapshot was imported from \(source), which is a `\(kind == .diff ? "diff" : "dump")`.\n"
        return try save(SnapshotDraft(sidecar: sidecar, imageFile: nil,
                                      diff: kind == .diff ? text : missing,
                                      dump: kind == .dump ? text : missing), group: group)
    }
}
