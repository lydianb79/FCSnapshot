import Foundation

public enum FirmwareVariant: String, Codable, Sendable, CaseIterable, Hashable {
    case betaflight = "BTFL"
    case inav = "INAV"
    /// A flash-only snapshot whose firmware never started, so it couldn't be identified.
    case unknown = "UNKNOWN"

    public var displayName: String {
        switch self {
        case .betaflight: "Betaflight"
        case .inav: "INAV"
        case .unknown: "Unknown firmware"
        }
    }
}

/// Everything the app learns about the running firmware over MSP (and the CLI `version` line).
public struct FirmwareIdentity: Codable, Sendable, Equatable, Hashable {
    public var variant: FirmwareVariant
    public var version: String
    public var apiVersion: String
    public var boardIdentifier: String
    /// Firmware target name. On Betaflight 4.4+ this is the MCU target (e.g. `STM32F405`); on INAV it is the board.
    public var targetName: String
    /// Betaflight board name (e.g. `SPEEDYBEEF405V4`), empty when the firmware doesn't report one.
    public var boardName: String
    public var manufacturerId: String
    public var buildDate: String
    public var buildTime: String
    public var gitHash: String
    /// MCU name if the firmware reports it (Betaflight `MSP2_MCU_INFO` or CLI `version`).
    public var mcuName: String?
    /// Betaflight target has a flash-resident bootloader (EXST boards).
    public var hasFlashBootloader: Bool

    public init(variant: FirmwareVariant, version: String, apiVersion: String = "", boardIdentifier: String = "",
                targetName: String, boardName: String = "", manufacturerId: String = "", buildDate: String = "",
                buildTime: String = "", gitHash: String = "", mcuName: String? = nil, hasFlashBootloader: Bool = false) {
        self.variant = variant
        self.version = version
        self.apiVersion = apiVersion
        self.boardIdentifier = boardIdentifier
        self.targetName = targetName
        self.boardName = boardName
        self.manufacturerId = manufacturerId
        self.buildDate = buildDate
        self.buildTime = buildTime
        self.gitHash = gitHash
        self.mcuName = mcuName
        self.hasFlashBootloader = hasFlashBootloader
    }

    /// The name used for the snapshot file name and the device card: the board if known, otherwise the target.
    public var board: String {
        boardName.isEmpty ? targetName : boardName
    }

    public var buildDateTime: String {
        [buildDate, buildTime].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Placeholder for a board whose firmware couldn't be read.
    public static let unknown = FirmwareIdentity(variant: .unknown, version: "unknown", targetName: "UNKNOWN")

    /// Major version number for capability checks (Betaflight calendar versions return the year, e.g. 2026).
    public var majorVersion: Int {
        Int(version.split(separator: ".").first ?? "") ?? 0
    }
}

/// Decoders for MSP reply payloads. Every field after the fixed header is optional,
/// because older firmware sends shorter replies.
public enum MSPPayload {
    struct Reader {
        let data: [UInt8]
        var offset = 0
        init(_ data: Data) { self.data = [UInt8](data) }
        var remaining: Int { data.count - offset }
        mutating func u8() -> UInt8? {
            guard remaining >= 1 else { return nil }
            defer { offset += 1 }
            return data[offset]
        }
        mutating func u16() -> UInt16? {
            guard remaining >= 2 else { return nil }
            defer { offset += 2 }
            return UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
        }
        mutating func string(_ length: Int) -> String? {
            guard remaining >= length else { return nil }
            defer { offset += length }
            return String(decoding: data[offset..<offset + length], as: UTF8.self)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespaces))
        }
        mutating func pstring() -> String? {
            guard let length = u8() else { return nil }
            return string(Int(length))
        }
        mutating func skip(_ n: Int) { offset = min(data.count, offset + n) }
    }

    public static func apiVersion(_ data: Data) -> String? {
        var r = Reader(data)
        guard r.u8() != nil, let major = r.u8(), let minor = r.u8() else { return nil }
        return "\(major).\(minor)"
    }

    public static func variant(_ data: Data) -> String? {
        var r = Reader(data)
        return r.string(4)
    }

    /// Betaflight 2025.12+ reports `year-2000, month, patch` plus a version string; 4.x and INAV report `major, minor, patch`.
    public static func version(_ data: Data) -> String? {
        var r = Reader(data)
        guard let a = r.u8(), let b = r.u8(), let c = r.u8() else { return nil }
        if let text = r.pstring(), !text.isEmpty { return text }
        if a >= 25 && a < 100 { return "\(2000 + Int(a)).\(b).\(c)" }
        return "\(a).\(b).\(c)"
    }

    public struct BoardInfo: Sendable, Equatable {
        public var boardIdentifier: String
        public var targetName: String
        public var boardName: String
        public var manufacturerId: String
        public var hasFlashBootloader: Bool
    }

    /// `MSP_BOARD_INFO`. Betaflight: id, hwRev, osd, capabilities, pstring target, pstring board, pstring manufacturer, …
    /// INAV: id, hwRev, osd, capabilities, pstring target.
    public static func boardInfo(_ data: Data) -> BoardInfo? {
        var r = Reader(data)
        guard let identifier = r.string(4) else { return nil }
        _ = r.u16()
        _ = r.u8()
        let capabilities = r.u8() ?? 0
        let target = r.pstring() ?? ""
        let board = r.pstring() ?? ""
        let manufacturer = r.pstring() ?? ""
        return BoardInfo(boardIdentifier: identifier, targetName: target, boardName: board,
                         manufacturerId: manufacturer, hasFlashBootloader: capabilities & (1 << 3) != 0)
    }

    public struct BuildInfo: Sendable, Equatable {
        public var date: String
        public var time: String
        public var gitHash: String
    }

    /// `MSP_BUILD_INFO`: date[11] time[8] git[7 on Betaflight, 8 on INAV], then optional Betaflight build flags.
    public static func buildInfo(_ data: Data, variant: FirmwareVariant) -> BuildInfo? {
        var r = Reader(data)
        guard let date = r.string(11), let time = r.string(8) else { return nil }
        let gitLength = variant == .inav ? 8 : 7
        let git = r.string(min(gitLength, r.remaining)) ?? ""
        return BuildInfo(date: date, time: time, gitHash: git)
    }

    /// `MSP2_MCU_INFO` (Betaflight): type id, pstring name.
    public static func mcuInfo(_ data: Data) -> String? {
        var r = Reader(data)
        guard r.u8() != nil, let name = r.pstring(), !name.isEmpty else { return nil }
        return name
    }

    /// Parses the CLI `version` line of Betaflight: `# Betaflight / STM32F405 (S405) 4.5.1 Oct  1 2024 / …`.
    /// Returns the target, which on Betaflight 4.4+ is the MCU.
    public static func betaflightCLITarget(_ versionOutput: String) -> String? {
        guard let match = versionOutput.firstMatch(of: /#\s*Betaflight\s*\/\s*(\S+)\s*\(/) else { return nil }
        return String(match.1)
    }
}
