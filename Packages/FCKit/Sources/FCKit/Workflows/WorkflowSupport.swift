import Foundation

/// Hardware access used by workflows: real (IOKit + tools) or simulated.
public protocol HardwareEnvironment: Sendable {
    var devices: any DeviceSource { get }
    func openSerial(_ port: SerialPortInfo, log: ActivityLog) async throws -> any SerialTransport
    func backend(_ kind: BackendKind, log: ActivityLog) throws -> any FlashBackend
    /// Scales timeouts and settle delays (simulation runs faster in tests).
    var timeScale: Double { get }
}

extension HardwareEnvironment {
    public var timeScale: Double { 1 }
}

public struct RealHardwareEnvironment: HardwareEnvironment {
    public let devices: any DeviceSource
    public var tools: ToolLocator
    /// Use the built-in DfuSe implementation instead of dfu-util (experimental).
    public var useNativeDFU: Bool

    public init(devices: any DeviceSource, tools: ToolLocator, useNativeDFU: Bool = false) {
        self.devices = devices
        self.tools = tools
        self.useNativeDFU = useNativeDFU
    }

    public func openSerial(_ port: SerialPortInfo, log: ActivityLog) async throws -> any SerialTransport {
        try SerialPort.open(path: port.path, log: log)
    }

    public func backend(_ kind: BackendKind, log: ActivityLog) throws -> any FlashBackend {
        switch kind {
        case .dfuUtil: useNativeDFU ? NativeDfuBackend(log: log) : DfuUtilBackend(tool: try tools.require(.dfuUtil), log: log)
        case .picotool: PicotoolBackend(tool: try tools.require(.picotool), log: log)
        case .settingsOnly: SettingsOnlyBackend(reason: "This board's flash can't be read.")
        }
    }
}

public enum WorkflowStep: String, Sendable, CaseIterable, Identifiable, Hashable {
    case verifyImage, identify, captureSettings, enterBootloader, detectBootloader, readFlash
    case checkCompatibility, confirm, safetyBackup, writeFlash, verifyFlash, restartFirmware, applySettings, save

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .verifyImage: "Check snapshot file"
        case .identify: "Read board info"
        case .captureSettings: "Save settings (diff all, dump all)"
        case .enterBootloader: "Reboot into bootloader"
        case .detectBootloader: "Detect bootloader and flash layout"
        case .readFlash: "Read flash"
        case .checkCompatibility: "Safety check"
        case .confirm: "Confirm"
        case .writeFlash: "Write flash"
        case .verifyFlash: "Read back and verify"
        case .restartFirmware: "Restart firmware"
        case .applySettings: "Apply settings"
        case .save: "Save snapshot"
        case .safetyBackup: "Safety backup of the board"
        }
    }

    /// Firmware running: settings only.
    public static let settingsSnapshotSteps: [WorkflowStep] = [.identify, .captureSettings, .restartFirmware, .save]
    /// DFU mode: flash image (firmware + settings), then the firmware is started to also save diff/dump as text.
    public static let fullSnapshotSteps: [WorkflowStep] = [.detectBootloader, .readFlash, .restartFirmware, .identify, .captureSettings, .save]
    public static let restoreSteps: [WorkflowStep] = [.verifyImage, .identify, .enterBootloader, .detectBootloader, .checkCompatibility, .confirm, .writeFlash, .verifyFlash, .restartFirmware]
    /// Restore firmware + settings, starting in DFU mode.
    public static let firmwareRestoreSteps: [WorkflowStep] = [.verifyImage, .detectBootloader, .checkCompatibility, .confirm, .writeFlash, .verifyFlash, .restartFirmware]
    /// Restore the firmware only: write the image, then put the board's own settings back.
    public static let firmwareOnlyRestoreSteps: [WorkflowStep] = [.verifyImage, .detectBootloader, .checkCompatibility, .confirm, .writeFlash, .verifyFlash, .restartFirmware, .applySettings]
    public static let settingsRestoreSteps: [WorkflowStep] = [.identify, .checkCompatibility, .confirm, .applySettings, .restartFirmware]
}

/// Automatic backup of the board's current state right before a restore overwrites it.
public struct SafetyBackupOptions: Sendable {
    public static let folder = "Auto"
    public var store: SnapshotStore
    /// Firmware restores: also read the board's current flash (takes as long as a backup).
    public var readFlash: Bool
    public var appVersion: String?

    public init(store: SnapshotStore, readFlash: Bool = true, appVersion: String? = nil) {
        self.store = store
        self.readFlash = readFlash
        self.appVersion = appVersion
    }
}

/// Asked right after the user confirmed a restore: the safety backup to make, or nil for none.
public typealias SafetyBackupProvider = @Sendable () async -> SafetyBackupOptions?

public enum WorkflowEvent: Sendable {
    case started(WorkflowStep, String? = nil)
    case progress(WorkflowStep, Double)
    case finished(WorkflowStep, String? = nil)
    case skipped(WorkflowStep, String)
    case warning(String)
    /// Software entry didn't work: show the manual guide; detection keeps running.
    case waitingForManualBootloader(ManualEntryKind, familyName: String?)
    case bootloaderDetected(USBDeviceInfo)
    /// A write has started: cancelling from now on needs a warning.
    case writeStarted
    case writeFinished
}

/// What the user sees in the restore confirmation sheet.
public struct RestorePlan: Sendable {
    public var snapshot: SnapshotSidecar
    public var board: BoardState
    public var report: CompatibilityReport
    /// Firmware-only restore: the board's own settings are put back afterwards.
    public var keepsSettings: Bool = false
}

public enum WorkflowPrompt: Sendable {
    case confirmBootloaderReboot(board: String)
    case overrideWarnings([String])
    case confirmRestore(RestorePlan)
    case confirmApplySettings(diff: String, warnings: [String])
}

public typealias EventHandler = @Sendable (WorkflowEvent) -> Void
public typealias PromptHandler = @Sendable (WorkflowPrompt) async -> Bool

/// Shared helpers for the workflows.
struct WorkflowContext: Sendable {
    let environment: any HardwareEnvironment
    let matrix: SupportMatrix
    let log: ActivityLog
    let events: EventHandler

    func scaled(_ duration: Duration) -> Duration {
        duration * environment.timeScale
    }

    /// Bootloader devices plugged in right now, so a wait can skip ones that were already there.
    /// Only bootloader IDs count: USB device ids come from the port location, and the bootloader
    /// re-enumerates on the same port the firmware used, so it gets the firmware's id.
    func bootloadersPresent() -> Set<String> {
        let ids = Set(matrix.allBootloaderIDs)
        return Set(environment.devices.current().usbDevices.filter { ids.contains($0.usbID) }.map(\.id))
    }

    /// Waits for the bootloader; after the family's timeout, asks for manual entry and keeps watching.
    func waitForBootloader(usbIDs: Set<USBID>, before: Set<String>, family: MCUFamily?) async throws -> USBDeviceInfo {
        let timeout = scaled(.seconds(family?.bootloader.enterTimeoutSeconds ?? 15))
        log(.bootloader, "Waiting for bootloader (\(usbIDs.map(\.description).sorted().joined(separator: ", ")))…")
        do {
            let device = try await DeviceWaiter.waitForBootloader(source: environment.devices, usbIDs: usbIDs, excluding: before, timeout: timeout)
            events(.bootloaderDetected(device))
            return device
        } catch SerialError.timeout {
            log(.bootloader, "Bootloader didn't appear in time; asking for manual entry", level: .warning)
            events(.waitingForManualBootloader(family?.bootloader.manualEntry ?? .bootButton, familyName: family?.name))
            do {
                let device = try await DeviceWaiter.waitForBootloader(source: environment.devices, usbIDs: usbIDs, excluding: [], timeout: scaled(.seconds(300)))
                events(.bootloaderDetected(device))
                return device
            } catch SerialError.timeout {
                throw FCError(.bootloaderNotFound, title: "The bootloader didn't appear",
                              message: "No bootloader device showed up. If nothing appears at all, the USB cable may be charge-only.",
                              recovery: "Use a data cable, hold the BOOT button while plugging in, then retry.")
            }
        }
    }

    /// Waits for the firmware's serial port and identifies it.
    func waitForFirmware(family: MCUFamily?, previousPort: String? = nil, timeout: Duration = .seconds(20)) async throws -> FirmwareIdentity {
        let port = try await waitForFirmwarePort(family: family, previousPort: previousPort, timeout: timeout)
        let transport = try await openWithRetry(port)
        let session = FirmwareSession(transport: transport, matrix: matrix, log: log)
        defer { Task { await session.close() } }
        return try await session.identify()
    }

    /// Waits until the firmware's serial port is back and the firmware has had a moment to boot.
    func waitForFirmwarePort(family: MCUFamily?, previousPort: String? = nil, timeout: Duration = .seconds(20)) async throws -> SerialPortInfo {
        if let previousPort {
            // The firmware is rebooting: let the old port disappear first.
            _ = try? await DeviceWaiter.waitFor(source: environment.devices, timeout: scaled(.seconds(4))) { snapshot -> Bool? in
                snapshot.serialPorts.contains { $0.path == previousPort } ? nil : true
            }
        }
        let ids = Set(family?.normalUSBIDs ?? [])
        let port = try await DeviceWaiter.waitForSerialPort(source: environment.devices, usbIDs: ids, timeout: scaled(timeout))
        // Give the firmware a moment to finish booting before talking MSP.
        try await Task.sleep(for: scaled(.milliseconds(700)))
        return port
    }

    func openWithRetry(_ port: SerialPortInfo, attempts: Int = 5) async throws -> any SerialTransport {
        var lastError: (any Error)?
        for _ in 0..<attempts {
            do {
                return try await environment.openSerial(port, log: log)
            } catch let error as FCError where error.kind == .portBusy || error.kind == .portUnavailable {
                lastError = error
                try await Task.sleep(for: scaled(.milliseconds(400)))
            }
        }
        throw lastError ?? FCError.timeout("opening \(port.path)")
    }

    /// Detects the bootloader target and fills in the family if it was unknown.
    func detect(device: USBDeviceInfo, family: MCUFamily?) async throws -> (any FlashBackend, BootloaderTarget, MCUFamily?, String?) {
        var kind = matrix.backend(forBootloader: device.usbID)
        if let family { kind = family.backend }
        guard let kind, kind != .settingsOnly else {
            throw FCError(.unsupported, title: "Unsupported bootloader",
                          message: "FC Snapshot can't read flash through the \(device.usbID) bootloader.")
        }
        let backend = try environment.backend(kind, log: log)
        let target = try await backend.detect(device: device, family: family)
        if let family { return (backend, target, family, target.mcuHint) }
        let inferred = matrix.inferFamily(bootloader: device.usbID, region: target.region)
        return (backend, target, inferred?.family, target.mcuHint ?? inferred?.mcu)
    }

    /// Best-effort exit from the bootloader after an error, so the board isn't left in DFU.
    func tryExitBootloader(_ backend: (any FlashBackend)?, _ target: BootloaderTarget?) async {
        guard let backend, let target else { return }
        do {
            try await backend.exitBootloader(target)
        } catch {
            log(.bootloader, "Could not leave the bootloader: \(FCError.wrap(error).message)", level: .warning)
        }
    }

    func family(for identity: FirmwareIdentity, port: SerialPortInfo) -> MCUFamily? {
        if let family = matrix.family(for: identity) { return family }
        if let usb = port.usb {
            let candidates = matrix.families(forNormalMode: usb.usbID)
            if candidates.count == 1 { return candidates.first }
        }
        return nil
    }

    /// The command the user can run by hand if a restore fails.
    static func manualRestoreCommand(target: BootloaderTarget, image: URL) -> String {
        switch target.backend {
        case .dfuUtil: DfuUtilBackend.manualRestoreCommand(target: target, image: image)
        case .picotool: PicotoolBackend.manualRestoreCommand(image: image)
        case .settingsOnly: ""
        }
    }
}
