import Foundation

public enum SnapshotKind: String, Codable, Sendable, Hashable {
    case full
    case settingsOnly = "settings-only"
}

/// Flash details of a full snapshot.
public struct FlashRecord: Codable, Sendable, Hashable {
    public var regionName: String
    public var startAddress: UInt32
    public var size: Int

    public init(regionName: String, startAddress: UInt32, size: Int) {
        self.regionName = regionName
        self.startAddress = startAddress
        self.size = size
    }

    enum CodingKeys: String, CodingKey { case regionName, startAddress, size }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        regionName = try c.decode(String.self, forKey: .regionName)
        size = try c.decode(Int.self, forKey: .size)
        let text = try c.decode(String.self, forKey: .startAddress)
        guard let address = DfuMemoryLayout.parseAddress(text) else {
            throw DecodingError.dataCorruptedError(forKey: .startAddress, in: c, debugDescription: "Invalid address \(text)")
        }
        startAddress = address
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(regionName, forKey: .regionName)
        try c.encode(String(format: "0x%08X", startAddress), forKey: .startAddress)
        try c.encode(size, forKey: .size)
    }
}

public struct BootloaderRecord: Codable, Sendable, Hashable {
    public var usbID: USBID
    public var memoryLayout: String
    public var altSetting: Int?

    public init(usbID: USBID, memoryLayout: String, altSetting: Int?) {
        self.usbID = usbID
        self.memoryLayout = memoryLayout
        self.altSetting = altSetting
    }
}

/// The `.json` file stored next to every snapshot.
public struct SnapshotSidecar: Codable, Sendable, Hashable {
    public var formatVersion: Int = 1
    public var kind: SnapshotKind
    public var createdAt: Date
    public var variant: FirmwareVariant
    public var version: String
    public var gitHash: String
    public var buildDate: String
    /// Board name used in the file name (Betaflight board name, or the INAV target).
    public var board: String
    public var targetName: String
    public var boardIdentifier: String
    public var mcu: String?
    public var mcuFamily: String?
    public var backend: BackendKind?
    public var flash: FlashRecord?
    public var bootloader: BootloaderRecord?
    public var sha256: String?
    public var label: String
    public var notes: String
    /// Why this is a settings-only snapshot, in plain language.
    public var settingsOnlyReason: String?
    public var appVersion: String?
    /// Original file name when the snapshot was imported from an existing diff/dump.
    public var importedFrom: String?
    /// Which file holds the settings to restore. Nil means the `diff all` file.
    public var settingsFile: SettingsFileKind?
    /// Base name of the snapshot this one was edited from. The original is never changed.
    public var editedFrom: String?
    /// Permanent identity: kept when the snapshot is renamed, new for duplicates and edited copies.
    /// Nil in snapshots saved before it existed (see `SnapshotStore.ensureID`).
    public var snapshotID: String?

    public init(kind: SnapshotKind, createdAt: Date, identity: FirmwareIdentity, mcu: String?, mcuFamily: String?,
                backend: BackendKind?, flash: FlashRecord?, bootloader: BootloaderRecord?, sha256: String?,
                label: String = "", notes: String = "", settingsOnlyReason: String? = nil, appVersion: String? = nil) {
        self.kind = kind
        self.createdAt = createdAt
        self.variant = identity.variant
        self.version = identity.version
        self.gitHash = identity.gitHash
        self.buildDate = identity.buildDateTime
        self.board = identity.board
        self.targetName = identity.targetName
        self.boardIdentifier = identity.boardIdentifier
        self.mcu = mcu
        self.mcuFamily = mcuFamily
        self.backend = backend
        self.flash = flash
        self.bootloader = bootloader
        self.sha256 = sha256
        self.label = label
        self.notes = notes
        self.settingsOnlyReason = settingsOnlyReason
        self.appVersion = appVersion
        self.snapshotID = UUID().uuidString
    }

    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public func encoded() throws -> Data { try Self.encoder.encode(self) }
    public static func decode(_ data: Data) throws -> SnapshotSidecar { try decoder.decode(SnapshotSidecar.self, from: data) }
}

extension SnapshotSidecar {
    /// The MCU to show: the recorded one, else what the saved bootloader layout identifies
    /// (snapshots taken before a layout was known), else the family name.
    public var displayMCU: String? {
        if let mcu { return mcu }
        let matrix = SupportMatrix.shared
        if let bootloader, let regions = try? DfuMemoryLayout.parse(bootloader.memoryLayout),
           let region = DfuMemoryLayout.selectFirmwareRegion(regions, preferredName: nil),
           let inferred = matrix.inferFamily(bootloader: bootloader.usbID, region: region) {
            return inferred.mcu ?? inferred.family.name
        }
        return matrix.family(id: mcuFamily)?.name
    }
}
