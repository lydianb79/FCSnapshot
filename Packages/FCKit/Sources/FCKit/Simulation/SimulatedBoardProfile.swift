import Foundation

/// A simulated flight controller: one per bootloader backend/family so every flow can be exercised without hardware.
public struct SimulatedBoardProfile: Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String
    public var familyID: String
    public var variant: FirmwareVariant
    /// Version bytes as reported over MSP_FC_VERSION, and the version string.
    public var versionBytes: [UInt8]
    public var version: String
    public var apiVersion: [UInt8]
    public var targetName: String
    public var boardName: String
    public var boardIdentifier: String
    public var mcu: String?
    public var reportsMCUInfo: Bool
    public var hasFlashBootloader: Bool
    public var normalUSBID: USBID
    public var bootloaderUSBID: USBID
    /// DFU descriptor(s), one per alt setting (dfu-util boards), or nil for picotool.
    public var memoryLayout: String
    public var regionName: String
    public var startAddress: UInt32
    public var flashSize: Int
    public var readProtected: Bool = false
    /// Port opens fail as if Configurator still had it open.
    public var portBusy: Bool = false
    /// Firmware ignores software bootloader requests (exercises the manual-entry guide).
    public var ignoresBootloaderRequest: Bool = false
    /// The firmware doesn't start: leaving the bootloader leaves the board in the bootloader.
    public var firmwareBroken: Bool = false

    public var gitHash: String { variant == .inav ? "1a2b3c4d" : "a1b2c3d" }
}

extension SimulatedBoardProfile {
    public static let all: [SimulatedBoardProfile] = [
        SimulatedBoardProfile(
            id: "f405-btfl", displayName: "SpeedyBee F405 V4 · Betaflight 4.5.1 (STM32 DFU)", familyID: "stm32f4",
            variant: .betaflight, versionBytes: [4, 5, 1], version: "4.5.1", apiVersion: [0, 1, 46],
            targetName: "STM32F405", boardName: "SPEEDYBEEF405V4", boardIdentifier: "S405", mcu: nil, reportsMCUInfo: false,
            hasFlashBootloader: false, normalUSBID: USBID(0x0483, 0x5740), bootloaderUSBID: USBID(0x0483, 0xDF11),
            memoryLayout: "@Internal Flash  /0x08000000/04*016Kg,01*064Kg,07*128Kg", regionName: "Internal Flash",
            startAddress: 0x0800_0000, flashSize: 1024 * 1024),
        SimulatedBoardProfile(
            id: "f722-inav7", displayName: "Matek F722-SE · INAV 7.1.2 (CLI-only DFU entry)", familyID: "stm32f7",
            variant: .inav, versionBytes: [7, 1, 2], version: "7.1.2", apiVersion: [0, 2, 5],
            targetName: "MATEKF722SE", boardName: "", boardIdentifier: "MKF7", mcu: nil, reportsMCUInfo: false,
            hasFlashBootloader: false, normalUSBID: USBID(0x0483, 0x5740), bootloaderUSBID: USBID(0x0483, 0xDF11),
            memoryLayout: "@Internal Flash  /0x08000000/04*016Kg,01*64Kg,03*128Kg", regionName: "Internal Flash",
            startAddress: 0x0800_0000, flashSize: 512 * 1024),
        SimulatedBoardProfile(
            id: "h743-btfl2026", displayName: "Generic H743 · Betaflight 2026.12.1 (STM32 DFU)", familyID: "stm32h7",
            variant: .betaflight, versionBytes: [26, 12, 1], version: "2026.12.1", apiVersion: [0, 1, 49],
            targetName: "STM32H743", boardName: "MATEKH743", boardIdentifier: "H743", mcu: "STM32H743", reportsMCUInfo: true,
            hasFlashBootloader: false, normalUSBID: USBID(0x0483, 0x5740), bootloaderUSBID: USBID(0x0483, 0xDF11),
            memoryLayout: "@Internal Flash   /0x08000000/16*128Kg", regionName: "Internal Flash",
            startAddress: 0x0800_0000, flashSize: 2 * 1024 * 1024),
        SimulatedBoardProfile(
            id: "h750-exst", displayName: "SPRacing H7 Extreme · Betaflight 4.5.2 (EXST external flash)", familyID: "stm32h7-exst",
            variant: .betaflight, versionBytes: [4, 5, 2], version: "4.5.2", apiVersion: [0, 1, 46],
            targetName: "STM32H750", boardName: "SPRACINGH7EXTREME", boardIdentifier: "SP7E", mcu: nil, reportsMCUInfo: false,
            hasFlashBootloader: true, normalUSBID: USBID(0x0483, 0x5740), bootloaderUSBID: USBID(0x0483, 0xDF11),
            memoryLayout: "@External Flash /0x90000000/62*128Kg,2*128Ka", regionName: "External Flash",
            startAddress: 0x9000_0000, flashSize: 64 * 128 * 1024),
        SimulatedBoardProfile(
            id: "at32-inav9", displayName: "AT32F435 board · INAV 9.1.0 (AT32 DFU)", familyID: "at32f43x",
            variant: .inav, versionBytes: [9, 1, 0], version: "9.1.0", apiVersion: [0, 2, 6],
            targetName: "TBS_LUCID_H7", boardName: "", boardIdentifier: "AT43", mcu: nil, reportsMCUInfo: false,
            hasFlashBootloader: false, normalUSBID: USBID(0x2E3C, 0x5740), bootloaderUSBID: USBID(0x2E3C, 0xDF11),
            memoryLayout: "@Internal Flash   /0x08000000/08*04Ka,1000*04Kg", regionName: "Internal Flash",
            startAddress: 0x0800_0000, flashSize: 4032 * 1024),
        SimulatedBoardProfile(
            id: "apm32-btfl", displayName: "APM32F405 board · Betaflight 2025.12.5 (APM32 DFU)", familyID: "apm32f4",
            variant: .betaflight, versionBytes: [25, 12, 5], version: "2025.12.5", apiVersion: [0, 1, 47],
            targetName: "APM32F405", boardName: "GENERICAPM405", boardIdentifier: "A405", mcu: "APM32F405", reportsMCUInfo: true,
            hasFlashBootloader: false, normalUSBID: USBID(0x314B, 0x5740), bootloaderUSBID: USBID(0x314B, 0x0106),
            memoryLayout: "@Internal Flash  /0x08000000/04*016Kg,01*064Kg,07*128Kg", regionName: "Internal Flash",
            startAddress: 0x0800_0000, flashSize: 1024 * 1024),
        SimulatedBoardProfile(
            id: "rp2350-btfl", displayName: "RP2350B board · Betaflight 2026.12.1 (BOOTSEL / picotool)", familyID: "rp2350",
            variant: .betaflight, versionBytes: [26, 12, 1], version: "2026.12.1", apiVersion: [0, 1, 49],
            targetName: "RP2350B", boardName: "LAURELRP2350", boardIdentifier: "R235", mcu: "RP2350B", reportsMCUInfo: true,
            hasFlashBootloader: false, normalUSBID: USBID(0x2E8A, 0x0009), bootloaderUSBID: USBID(0x2E8A, 0x000F),
            memoryLayout: PicotoolBackend.layoutDescriptor(size: 4 * 1024 * 1024), regionName: "External QSPI Flash",
            startAddress: 0x1000_0000, flashSize: 4 * 1024 * 1024),
        SimulatedBoardProfile(
            id: "n657-btfl", displayName: "STM32N657 board · Betaflight 2026.12.1 (settings-only)", familyID: "stm32n6",
            variant: .betaflight, versionBytes: [26, 12, 1], version: "2026.12.1", apiVersion: [0, 1, 49],
            targetName: "STM32N657", boardName: "OPENN657V1", boardIdentifier: "N657", mcu: "STM32N657", reportsMCUInfo: true,
            hasFlashBootloader: false, normalUSBID: USBID(0x0483, 0x5740), bootloaderUSBID: USBID(0x0483, 0xDF11),
            memoryLayout: "@Internal Flash  /0x34000000/64*8Kg", regionName: "Internal Flash",
            startAddress: 0x3400_0000, flashSize: 512 * 1024),
        SimulatedBoardProfile(
            id: "f411-rdp", displayName: "F411 board · INAV 7.1.2, read-protected", familyID: "stm32f4",
            variant: .inav, versionBytes: [7, 1, 2], version: "7.1.2", apiVersion: [0, 2, 5],
            targetName: "MATEKF411", boardName: "", boardIdentifier: "MK41", mcu: nil, reportsMCUInfo: false,
            hasFlashBootloader: false, normalUSBID: USBID(0x0483, 0x5740), bootloaderUSBID: USBID(0x0483, 0xDF11),
            memoryLayout: "@Internal Flash  /0x08000000/04*016Kg,01*064Kg,03*128Kg", regionName: "Internal Flash",
            startAddress: 0x0800_0000, flashSize: 512 * 1024, readProtected: true),
        SimulatedBoardProfile(
            id: "f405-broken", displayName: "F405 board · broken firmware (stays in DFU)", familyID: "stm32f4",
            variant: .betaflight, versionBytes: [4, 5, 1], version: "4.5.1", apiVersion: [0, 1, 46],
            targetName: "STM32F405", boardName: "MATEKF405", boardIdentifier: "S405", mcu: nil, reportsMCUInfo: false,
            hasFlashBootloader: false, normalUSBID: USBID(0x0483, 0x5740), bootloaderUSBID: USBID(0x0483, 0xDF11),
            memoryLayout: "@Internal Flash  /0x08000000/04*016Kg,01*064Kg,07*128Kg", regionName: "Internal Flash",
            startAddress: 0x0800_0000, flashSize: 1024 * 1024, firmwareBroken: true),
        SimulatedBoardProfile(
            id: "f722-busy", displayName: "F722 board · port busy (Configurator open)", familyID: "stm32f7",
            variant: .betaflight, versionBytes: [4, 5, 1], version: "4.5.1", apiVersion: [0, 1, 46],
            targetName: "STM32F7X2", boardName: "SPEEDYBEEF7V3", boardIdentifier: "S7X2", mcu: nil, reportsMCUInfo: false,
            hasFlashBootloader: false, normalUSBID: USBID(0x0483, 0x5740), bootloaderUSBID: USBID(0x0483, 0xDF11),
            memoryLayout: "@Internal Flash  /0x08000000/04*016Kg,01*64Kg,03*128Kg", regionName: "Internal Flash",
            startAddress: 0x0800_0000, flashSize: 512 * 1024, portBusy: true),
    ]

    /// The identity this profile's firmware reports.
    public var identity: FirmwareIdentity {
        FirmwareIdentity(variant: variant, version: version, apiVersion: "\(apiVersion[1]).\(apiVersion[2])",
                         boardIdentifier: boardIdentifier, targetName: targetName,
                         boardName: variant == .betaflight ? boardName : "", buildDate: "Dec  5 2026", buildTime: "20:58:00",
                         gitHash: gitHash, mcuName: mcu ?? (variant == .betaflight ? targetName : nil),
                         hasFlashBootloader: hasFlashBootloader)
    }

    func diffText(extra: [String] = []) -> String {
        let firmware = variant == .betaflight ? "Betaflight / \(targetName) (\(boardIdentifier)) \(version) Dec  5 2026 / 20:58:00 (\(gitHash)) MSP API: \(apiVersion[1]).\(apiVersion[2])"
                                              : "INAV/\(targetName) \(version) Dec  5 2026 / 20:58:00 (\(gitHash))"
        var lines = [
            "# diff all", "", "# version", "# \(firmware)", "",
            variant == .betaflight ? "# start the command batch" : "", variant == .betaflight ? "batch start" : "", "",
            "# name: SimQuad", "",
            "# feature", "feature GPS", "feature TELEMETRY", "",
            "# serial", "serial 1 64 115200 57600 0 115200", "",
            "# master", "set gyro_lpf1_static_hz = 250", "set dyn_notch_count = 2", "set motor_pwm_protocol = DSHOT600",
            "set craft_name = SimQuad",
            "", "# profile 0", "profile 0", "", "set p_pitch = 52", "set i_pitch = 88", "set d_pitch = 44",
        ]
        lines += extra
        if variant == .betaflight { lines += ["", "batch end"] }
        lines.append("")
        lines.append("save")
        return lines.joined(separator: "\r\n")
    }

    func dumpText() -> String {
        diffText().replacingOccurrences(of: "# diff all", with: "# dump all") + "\r\n" +
            (0..<200).map { "set sim_param_\($0) = \($0 * 3 % 17)" }.joined(separator: "\r\n")
    }

    /// Initial flash content: a header naming the firmware (so restore changes what the board reports)
    /// followed by a deterministic pattern and erased (0xFF) space.
    func makeFlash() -> Data {
        var data = Data(repeating: 0xFF, count: flashSize)
        let header = Self.header(variant: variant, version: version, versionBytes: versionBytes)
        data.replaceSubrange(0..<header.count, with: header)
        var x: UInt32 = id.utf8.reduce(0x1234_5678) { $0 &* 31 &+ UInt32($1) }
        let used = min(flashSize / 2, 256 * 1024)
        for i in header.count..<used {
            x = x &* 1_664_525 &+ 1_013_904_223
            data[i] = UInt8(truncatingIfNeeded: x >> 24)
        }
        return data
    }

    static func header(variant: FirmwareVariant, version: String, versionBytes: [UInt8]) -> Data {
        var header = Data("SIMFW|\(variant.rawValue)|\(version)|".utf8)
        header.append(contentsOf: versionBytes)
        header.append(contentsOf: [UInt8](repeating: 0, count: 64 - header.count))
        return header
    }

    /// Reads the firmware variant/version from a simulated flash header.
    static func parseHeader(_ flash: Data) -> (FirmwareVariant, String, [UInt8])? {
        guard flash.count >= 64, let text = String(data: flash.prefix(48), encoding: .ascii) else { return nil }
        let parts = text.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count >= 4, parts[0] == "SIMFW", let variant = FirmwareVariant(rawValue: String(parts[1])) else { return nil }
        let headerPrefix = "SIMFW|\(parts[1])|\(parts[2])|".utf8.count
        let bytes = [UInt8](flash[headerPrefix..<headerPrefix + 3])
        return (variant, String(parts[2]), bytes)
    }
}
