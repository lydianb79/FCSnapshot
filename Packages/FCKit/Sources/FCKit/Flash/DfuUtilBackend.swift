import Foundation
import Synchronization

/// STM32 / AT32 / APM32 / GD32 / UM32 / X32 ROM DFU (and the SP Racing EXST bootloader) via `dfu-util`.
public struct DfuUtilBackend: FlashBackend {
    public let tool: URL
    public let log: ActivityLog

    public init(tool: URL, log: ActivityLog = .silent) {
        self.tool = tool
        self.log = log
    }

    public var kind: BackendKind { .dfuUtil }

    /// One alternate setting from `dfu-util -l`.
    public struct Interface: Sendable, Equatable {
        public var usbID: USBID
        public var path: String?
        public var alt: Int
        public var name: String
        public var serial: String?
    }

    /// Parses `dfu-util -l` output lines such as
    /// `Found DFU: [0483:df11] ver=2200, devnum=5, cfg=1, intf=0, path="1-1", alt=0, name="@Internal Flash  /0x08000000/04*016Kg,01*064Kg,07*128Kg", serial="3276378F3332"`.
    public static func parseList(_ output: String) -> [Interface] {
        let pattern = /Found DFU: \[([0-9a-fA-F]{4}):([0-9a-fA-F]{4})\][^\n]*?(?:path="([^"]*)", )?alt=(\d+), name="([^"]*)"(?:, serial="([^"]*)")?/
        return output.matches(of: pattern).compactMap { m in
            guard let id = USBID(string: "\(m.1):\(m.2)"), let alt = Int(m.4) else { return nil }
            let serial = m.6.map(String.init).flatMap { $0 == "UNKNOWN" || $0.isEmpty ? nil : $0 }
            return Interface(usbID: id, path: m.3.map(String.init), alt: alt, name: String(m.5), serial: serial)
        }
    }

    private func deviceArguments(usbID: USBID, serial: String?) -> [String] {
        var args = ["-d", usbID.description]
        if let serial { args += ["-S", serial] }
        return args
    }

    public func detect(device: USBDeviceInfo, family: MCUFamily?) async throws -> BootloaderTarget {
        let result = try await ProcessRunner.run(tool, ["-l"] + deviceArguments(usbID: device.usbID, serial: nil), log: log)
        var interfaces = Self.parseList(result.output).filter { $0.usbID == device.usbID }
        if let serial = device.serialNumber, interfaces.contains(where: { $0.serial == serial }) {
            interfaces = interfaces.filter { $0.serial == serial }
        }
        guard !interfaces.isEmpty else {
            throw Self.classify(result.output, operation: "looking for the DFU device") ??
                FCError(.bootloaderNotFound, title: "Bootloader not found",
                        message: "dfu-util doesn't see a DFU device with ID \(device.usbID).", details: result.output)
        }

        var candidates: [(Interface, DfuMemoryRegion)] = []
        for interface in interfaces {
            guard let regions = try? DfuMemoryLayout.parse(interface.name) else {
                log(.bootloader, "Ignoring unparsable DFU descriptor \"\(interface.name)\"", level: .warning)
                continue
            }
            candidates += regions.map { (interface, $0) }
        }
        guard let region = DfuMemoryLayout.selectFirmwareRegion(candidates.map(\.1), preferredName: family?.dfuRegion),
              let interface = candidates.first(where: { $0.1 == region })?.0 else {
            throw FCError(.unsupported, title: "No flash region found",
                          message: "The bootloader doesn't report a writable flash region.",
                          details: interfaces.map(\.name).joined(separator: "\n"))
        }
        log(.bootloader, "DFU \(device.usbID) alt \(interface.alt): \(region.name) at \(String(format: "0x%08X", region.startAddress)), \(region.totalSize) bytes")
        return BootloaderTarget(backend: .dfuUtil, usbID: device.usbID, deviceSerial: interface.serial,
                                regionName: region.name, memoryLayout: DfuMemoryLayout.normalize(interface.name),
                                altSetting: interface.alt, startAddress: region.startAddress, size: region.totalSize)
    }

    public func readFlash(_ target: BootloaderTarget, to url: URL, progress: @escaping ProgressHandler) async throws {
        try? FileManager.default.removeItem(at: url)  // dfu-util refuses to overwrite
        let args = deviceArguments(usbID: target.usbID, serial: target.deviceSerial) + [
            "-a", "\(target.altSetting ?? 0)",
            "-s", String(format: "0x%08X:%d", target.startAddress, target.size),
            "-U", url.path,
        ]
        let result = try await ProcessRunner.run(tool, args, log: log) { line in
            if line.contains("Upload"), let p = ProcessRunner.percentage(in: line) { progress(p) }
        }
        guard result.succeeded else {
            throw Self.classify(result.output, operation: "reading the flash")
                ?? FCError(.toolFailed, title: "Reading the flash failed", message: "dfu-util reported an error.", details: result.output)
        }
        progress(1)
    }

    public func writeFlash(_ target: BootloaderTarget, from url: URL, progress: @escaping ProgressHandler) async throws {
        let args = deviceArguments(usbID: target.usbID, serial: target.deviceSerial) + [
            "-a", "\(target.altSetting ?? 0)",
            "-s", String(format: "0x%08X", target.startAddress),
            "-D", url.path,
        ]
        // DfuSe erases page by page ("Erase"), then downloads ("Download").
        let sawErase = Mutex(false)
        let result = try await ProcessRunner.run(tool, args, log: log) { line in
            guard let p = ProcessRunner.percentage(in: line) else { return }
            if line.contains("Erase") {
                sawErase.withLock { $0 = true }
                progress(p * 0.5)
            } else if line.contains("Download") {
                progress(sawErase.withLock { $0 } ? 0.5 + p * 0.5 : p)
            }
        }
        guard result.succeeded else {
            throw Self.classify(result.output, operation: "writing the flash")
                ?? FCError(.toolFailed, title: "Writing the flash failed", message: "dfu-util reported an error.", details: result.output)
        }
        progress(1)
    }

    public func exitBootloader(_ target: BootloaderTarget) async throws {
        // A tiny upload with the DfuSe "leave" modifier makes the bootloader jump to the application.
        let scratch = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-leave-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let args = deviceArguments(usbID: target.usbID, serial: target.deviceSerial) + [
            "-a", "\(target.altSetting ?? 0)",
            "-s", String(format: "0x%08X:4:leave", target.startAddress),
            "-U", scratch.path,
        ]
        let result = try await ProcessRunner.run(tool, args, log: log)
        // Many ROMs reset before dfu-util gets the final status, so a non-zero exit is expected here.
        if !result.succeeded {
            log(.bootloader, "dfu-util reported an error while leaving DFU (usually harmless)", level: .debug)
        }
    }

    /// Recovery command shown to the user when a restore fails.
    public static func manualRestoreCommand(target: BootloaderTarget, image: URL) -> String {
        "dfu-util -d \(target.usbID) -a \(target.altSetting ?? 0) -s \(String(format: "0x%08X", target.startAddress)):leave -D \"\(image.path)\""
    }

    static func classify(_ output: String, operation: String) -> FCError? {
        if output.contains("LIBUSB_ERROR_ACCESS") || output.contains("Cannot open DFU device") {
            return FCError(.permissionDenied, title: "Can't access the bootloader",
                           message: "macOS or another app is blocking USB access to the board while \(operation).",
                           recovery: "Close other flashing tools (Configurator, STM32CubeProgrammer) and try again.",
                           details: output)
        }
        if output.contains("No DFU capable USB device") {
            return FCError(.bootloaderNotFound, title: "Bootloader disappeared",
                           message: "The board left bootloader mode while \(operation). Check the USB cable.", details: output)
        }
        if operation.contains("reading"),
           output.contains("errTARGET") || output.contains("errVENDOR") || output.contains("errUNKNOWN")
            || output.localizedCaseInsensitiveContains("read protect") || output.contains("Error during upload") {
            return FCError(.readoutProtected, title: "Flash is read-protected",
                           message: "The bootloader refused to read the flash. Read-out protection is probably enabled on this board.",
                           recovery: "FC Snapshot will save a settings-only snapshot instead.", details: output)
        }
        return nil
    }
}
