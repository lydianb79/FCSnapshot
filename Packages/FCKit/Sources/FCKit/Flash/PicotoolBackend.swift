import Foundation

/// RP2350 BOOTSEL (USB boot ROM) via `picotool`. Firmware and config live in external QSPI flash at 0x10000000.
public struct PicotoolBackend: FlashBackend {
    public let tool: URL
    public let log: ActivityLog
    public static let flashBase: UInt32 = 0x1000_0000

    public init(tool: URL, log: ActivityLog = .silent) {
        self.tool = tool
        self.log = log
    }

    public var kind: BackendKind { .picotool }

    public struct DeviceInfo: Sendable, Equatable {
        public var flashSize: Int?
        public var package: String?
        public var chip: String?
    }

    /// Parses `picotool info -d` output. Flash size comes from the `flash size:` line or, if absent,
    /// from the CS0 size field of `flash devinfo` (RP2350 datasheet, FLASH_DEVINFO: size = 4 KB << code).
    public static func parseInfo(_ output: String) -> DeviceInfo {
        var info = DeviceInfo()
        if let m = output.firstMatch(of: /flash size:\s*(\d+)\s*K/), let kb = Int(m.1) {
            info.flashSize = kb * 1024
        } else if let m = output.firstMatch(of: /flash devinfo:\s*0x([0-9a-fA-F]+)/), let value = Int(m.1, radix: 16) {
            let code = (value >> 8) & 0xF
            if code > 0 { info.flashSize = 4096 << code }
        }
        if let m = output.firstMatch(of: /package:\s*(\S+)/) { info.package = String(m.1) }
        if let m = output.firstMatch(of: /type:\s*(RP\d+)/) { info.chip = String(m.1) }
        return info
    }

    public static func mcuName(for info: DeviceInfo) -> String? {
        guard let chip = info.chip else { return nil }
        switch info.package {
        case "QFN60": return chip + "A"
        case "QFN80": return chip + "B"
        default: return chip
        }
    }

    public static func layoutDescriptor(size: Int) -> String {
        "@External QSPI Flash /0x10000000/\(size / 4096)*004Kg"
    }

    private func deviceArguments(_ serial: String?) -> [String] {
        serial.map { ["--ser", $0] } ?? []
    }

    public func detect(device: USBDeviceInfo, family: MCUFamily?) async throws -> BootloaderTarget {
        let result = try await ProcessRunner.run(tool, ["info", "-d"] + deviceArguments(device.serialNumber), log: log)
        guard result.succeeded else { throw Self.classify(result.output) }
        let info = Self.parseInfo(result.output)
        let size = info.flashSize ?? 0
        if size == 0 {
            log(.bootloader, "picotool didn't report the flash size; it will be taken from a full read", level: .warning)
        }
        log(.bootloader, "RP2350 BOOTSEL: \(info.chip ?? "?") \(info.package ?? ""), flash \(size / 1024) KB")
        return BootloaderTarget(backend: .picotool, usbID: device.usbID, deviceSerial: device.serialNumber,
                                regionName: "External QSPI Flash", memoryLayout: Self.layoutDescriptor(size: size),
                                altSetting: nil, startAddress: Self.flashBase, size: size, mcuHint: Self.mcuName(for: info))
    }

    public func readFlash(_ target: BootloaderTarget, to url: URL, progress: @escaping ProgressHandler) async throws {
        try? FileManager.default.removeItem(at: url)
        var args = ["save"]
        if target.size > 0 {
            args += ["-r", String(format: "0x%08X", target.startAddress), String(format: "0x%08X", target.startAddress + UInt32(target.size))]
        } else {
            args += ["-a"]
        }
        args += deviceArguments(target.deviceSerial) + [url.path, "-t", "bin"]
        let result = try await ProcessRunner.run(tool, args, log: log) { line in
            if let p = ProcessRunner.percentage(in: line) { progress(p) }
        }
        guard result.succeeded else { throw Self.classify(result.output) }
        progress(1)
    }

    public func writeFlash(_ target: BootloaderTarget, from url: URL, progress: @escaping ProgressHandler) async throws {
        let args = ["load", url.path, "-t", "bin", "-o", String(format: "0x%08X", target.startAddress)] + deviceArguments(target.deviceSerial)
        let result = try await ProcessRunner.run(tool, args, log: log) { line in
            if let p = ProcessRunner.percentage(in: line) { progress(p) }
        }
        guard result.succeeded else { throw Self.classify(result.output) }
        progress(1)
    }

    public func exitBootloader(_ target: BootloaderTarget) async throws {
        let result = try await ProcessRunner.run(tool, ["reboot"] + deviceArguments(target.deviceSerial), log: log)
        if !result.succeeded { throw Self.classify(result.output) }
    }

    public static func manualRestoreCommand(image: URL) -> String {
        "picotool load \"\(image.path)\" -t bin -o 0x10000000 -x"
    }

    static func classify(_ output: String) -> FCError {
        if output.contains("No accessible RP") || output.contains("no accessible") {
            return FCError(.bootloaderNotFound, title: "RP2350 not in BOOTSEL mode",
                           message: "picotool can't find a board in BOOTSEL mode.", details: output)
        }
        if output.localizedCaseInsensitiveContains("secure") {
            return FCError(.readoutProtected, title: "Flash is protected",
                           message: "This RP2350 uses secure boot, so its flash can't be read.", details: output)
        }
        return FCError(.toolFailed, title: "picotool failed", message: "picotool reported an error.", details: output)
    }
}
