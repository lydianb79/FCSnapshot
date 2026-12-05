import Foundation

public struct USBID: Hashable, Sendable, Codable, CustomStringConvertible {
    public var vendor: UInt16
    public var product: UInt16

    public init(_ vendor: UInt16, _ product: UInt16) {
        self.vendor = vendor
        self.product = product
    }

    public init?(string: String) {
        let parts = string.split(separator: ":")
        guard parts.count == 2, let v = UInt16(parts[0], radix: 16), let p = UInt16(parts[1], radix: 16) else { return nil }
        self.init(v, p)
    }

    public var description: String { String(format: "%04x:%04x", vendor, product) }

    public init(from decoder: any Decoder) throws {
        let string = try decoder.singleValueContainer().decode(String.self)
        guard let id = USBID(string: string) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid USB ID \(string)"))
        }
        self = id
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

public enum BackendKind: String, Codable, Sendable, Hashable, CaseIterable {
    case dfuUtil = "dfu-util"
    case picotool = "picotool"
    case settingsOnly = "settings-only"

    public var tool: ExternalTool? {
        switch self {
        case .dfuUtil: .dfuUtil
        case .picotool: .picotool
        case .settingsOnly: nil
        }
    }
}

public enum Readback: String, Codable, Sendable {
    case yes, likely, unknown, no
}

public enum FlashLocation: String, Codable, Sendable {
    case `internal`, external
}

public enum ManualEntryKind: String, Codable, Sendable {
    /// Hold the BOOT button (or bridge the boot pads) while plugging in USB.
    case bootButton
    /// RP2350: hold BOOTSEL while plugging in USB.
    case bootsel
}

public struct BootloaderSpec: Codable, Sendable, Hashable {
    public var name: String
    public var usbIDs: [USBID]
    public var softwareEntry: Bool
    public var enterTimeoutSeconds: Int
    public var manualEntry: ManualEntryKind
}

public struct MCUFamily: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var vendor: String
    public var mcuPatterns: [String]
    public var firmwareSupport: [String: String]
    public var boardCount: String
    public var bootloader: BootloaderSpec
    public var normalUSBIDs: [USBID]
    public var flashLocation: FlashLocation
    public var dfuRegion: String?
    public var readback: Readback
    public var backend: BackendKind
    public var layoutSignatures: [String: String]
    public var notes: String

    /// Whether a full (flash image) snapshot can be attempted at all.
    public var supportsFullSnapshot: Bool { backend != .settingsOnly && readback != .no }

    /// Why a full snapshot isn't possible, in plain language.
    public var settingsOnlyReason: String? {
        guard !supportsFullSnapshot else { return nil }
        return notes.isEmpty ? "\(name) flash can't be read in this version of FC Snapshot." : notes
    }
}

public struct FirmwareRebootSpec: Codable, Sendable, Hashable {
    public var variant: FirmwareVariant
    public var cliBootloaderCommand: String
    public var cliFlashBootloaderCommand: String?
    public var cliRomBootloaderCommand: String?
    public var mspRebootRom: UInt8
    public var mspRebootFlashBootloader: UInt8?
    public var mspRebootMinimumMajorVersion: Int
    public var notes: String
}

/// The hardware support matrix: data, loaded from `SupportMatrix.json`, with typed lookups.
public struct SupportMatrix: Codable, Sendable {
    public var sources: String
    public var firmware: [FirmwareRebootSpec]
    public var families: [MCUFamily]

    public static let shared: SupportMatrix = {
        guard let url = Bundle.module.url(forResource: "SupportMatrix", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let matrix = try? JSONDecoder().decode(SupportMatrix.self, from: data) else {
            fatalError("SupportMatrix.json is missing or invalid")
        }
        return matrix
    }()

    public func family(id: String?) -> MCUFamily? {
        guard let id else { return nil }
        return families.first { $0.id == id }
    }

    public func reboot(for variant: FirmwareVariant) -> FirmwareRebootSpec? {
        firmware.first { $0.variant == variant }
    }

    /// Finds the family for an MCU name such as `STM32F405`, `STM32F7X2`, `AT32F435M` or `RP2350B`.
    /// Longer (more specific) patterns win.
    public func family(forMCU mcu: String?) -> MCUFamily? {
        guard let mcu = mcu?.uppercased(), !mcu.isEmpty else { return nil }
        var best: (MCUFamily, Int)?
        for family in families {
            for pattern in family.mcuPatterns where mcu.hasPrefix(pattern.uppercased()) {
                if pattern.count > (best?.1 ?? 0) { best = (family, pattern.count) }
            }
        }
        return best?.0
    }

    /// Family for a running firmware: EXST boards are recognised by their flash bootloader flag.
    public func family(for identity: FirmwareIdentity) -> MCUFamily? {
        if identity.hasFlashBootloader, let exst = family(id: "stm32h7-exst") { return exst }
        if let found = family(forMCU: identity.mcuName) { return found }
        // Betaflight 4.4+ uses the MCU as target name.
        if identity.variant == .betaflight, let found = family(forMCU: identity.targetName) { return found }
        return nil
    }

    /// All families whose bootloader enumerates with this USB ID.
    public func families(forBootloader usbID: USBID) -> [MCUFamily] {
        families.filter { $0.bootloader.usbIDs.contains(usbID) }
    }

    public func families(forNormalMode usbID: USBID) -> [MCUFamily] {
        families.filter { $0.normalUSBIDs.contains(usbID) }
    }

    public var allBootloaderIDs: Set<USBID> { Set(families.flatMap(\.bootloader.usbIDs)) }
    public var allNormalIDs: Set<USBID> { Set(families.flatMap(\.normalUSBIDs)) }

    /// Backend to use for a bootloader device. Families sharing a USB ID always share the backend tool.
    public func backend(forBootloader usbID: USBID) -> BackendKind? {
        let kinds = Set(families(forBootloader: usbID).map(\.backend).filter { $0 != .settingsOnly })
        if kinds.count == 1 { return kinds.first }
        return families(forBootloader: usbID).first?.backend
    }

    /// Infers the family (and an MCU guess) from what the bootloader reports, for boards whose firmware
    /// doesn't report its MCU (INAV) or that are already in bootloader mode.
    public func inferFamily(bootloader usbID: USBID, region: DfuMemoryRegion?) -> (family: MCUFamily, mcu: String?)? {
        let candidates = families(forBootloader: usbID)
        if let region {
            let runs = region.runsDescription
            for family in candidates {
                if let mcu = family.layoutSignatures[runs] { return (family, mcu) }
            }
            if region.name.localizedCaseInsensitiveContains("External"),
               let exst = candidates.first(where: { $0.flashLocation == .external && $0.backend == .dfuUtil }) {
                return (exst, nil)
            }
        }
        if candidates.count == 1, let only = candidates.first { return (only, nil) }
        return nil
    }
}
