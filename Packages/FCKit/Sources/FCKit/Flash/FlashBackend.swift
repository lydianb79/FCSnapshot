import Foundation
import CryptoKit

/// What a backend found when it talked to a board in bootloader mode.
public struct BootloaderTarget: Sendable, Equatable, Codable {
    public var backend: BackendKind
    public var usbID: USBID
    public var deviceSerial: String?
    /// Region name (e.g. "Internal Flash"), the raw descriptor string and the DFU alt setting.
    public var regionName: String
    public var memoryLayout: String
    public var altSetting: Int?
    public var startAddress: UInt32
    public var size: Int
    /// Extra info the bootloader reported (e.g. RP2350 package), used to refine the MCU name.
    public var mcuHint: String?

    public init(backend: BackendKind, usbID: USBID, deviceSerial: String? = nil, regionName: String, memoryLayout: String,
                altSetting: Int? = nil, startAddress: UInt32, size: Int, mcuHint: String? = nil) {
        self.backend = backend
        self.usbID = usbID
        self.deviceSerial = deviceSerial
        self.regionName = regionName
        self.memoryLayout = memoryLayout
        self.altSetting = altSetting
        self.startAddress = startAddress
        self.size = size
        self.mcuHint = mcuHint
    }

    public var region: DfuMemoryRegion? {
        (try? DfuMemoryLayout.parse(memoryLayout))?.first { $0.startAddress == startAddress }
    }
}

public typealias ProgressHandler = @Sendable (Double) -> Void

/// Flash access for one bootloader family. Implementations: `DfuUtilBackend`, `PicotoolBackend`,
/// `SettingsOnlyBackend`, and `SimulatedFlashBackend`. Native IOKit implementations can replace
/// the tool-based ones later without touching workflows or UI.
public protocol FlashBackend: Sendable {
    var kind: BackendKind { get }

    /// Talks to the bootloader device and determines the flash region from the device itself.
    func detect(device: USBDeviceInfo, family: MCUFamily?) async throws -> BootloaderTarget

    /// Reboots running firmware into this backend's bootloader.
    func enterBootloader(session: FirmwareSession, family: MCUFamily?) async throws

    func readFlash(_ target: BootloaderTarget, to url: URL, progress: @escaping ProgressHandler) async throws
    func writeFlash(_ target: BootloaderTarget, from url: URL, progress: @escaping ProgressHandler) async throws
    /// Reads the flash back and compares it with the expected SHA-256.
    func verify(_ target: BootloaderTarget, expectedSHA256: String, progress: @escaping ProgressHandler) async throws -> Bool
    /// Leaves the bootloader and starts the firmware.
    func exitBootloader(_ target: BootloaderTarget) async throws
}

extension FlashBackend {
    public func enterBootloader(session: FirmwareSession, family: MCUFamily?) async throws {
        try await session.rebootToBootloader(family: family)
    }

    public func verify(_ target: BootloaderTarget, expectedSHA256: String, progress: @escaping ProgressHandler) async throws -> Bool {
        let url = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-verify-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        try await readFlash(target, to: url, progress: progress)
        return try FlashImage.sha256(of: url) == expectedSHA256
    }
}

/// Settings-only "backend" for boards whose flash can't be read.
public struct SettingsOnlyBackend: FlashBackend {
    public var reason: String
    public init(reason: String) { self.reason = reason }
    public var kind: BackendKind { .settingsOnly }

    private var error: FCError {
        FCError(.unsupported, title: "Full snapshot not possible", message: reason)
    }

    public func detect(device: USBDeviceInfo, family: MCUFamily?) async throws -> BootloaderTarget { throw error }
    public func readFlash(_ target: BootloaderTarget, to url: URL, progress: @escaping ProgressHandler) async throws { throw error }
    public func writeFlash(_ target: BootloaderTarget, from url: URL, progress: @escaping ProgressHandler) async throws { throw error }
    public func exitBootloader(_ target: BootloaderTarget) async throws { throw error }
}

/// Checks on a flash image file.
public enum FlashImage {
    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Sanity check after a read: right size, and not uniformly 0x00 or 0xFF (which is what
    /// read-out-protected chips or failed reads return).
    public static func validate(_ url: URL, expectedSize: Int) throws {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? -1
        guard size == expectedSize else {
            throw FCError(.verificationFailed, title: "Incomplete flash read",
                          message: "Expected \(expectedSize) bytes but got \(max(size, 0)).")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sawNonFF = false
        var sawNonZero = false
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            for byte in chunk {
                if byte != 0xFF { sawNonFF = true }
                if byte != 0x00 { sawNonZero = true }
                if sawNonFF && sawNonZero { return }
            }
        }
        throw FCError(.readoutProtected, title: "Flash could not be read",
                      message: "The bootloader returned only \(sawNonZero ? "0xFF" : "0x00") bytes. Read-out protection is probably enabled on this board.",
                      recovery: "FC Snapshot will save a settings-only snapshot instead.")
    }
}
