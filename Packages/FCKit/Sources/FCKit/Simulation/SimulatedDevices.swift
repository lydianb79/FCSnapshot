import Foundation
import Synchronization

/// Serial transport of a simulated flight controller: answers MSP and runs a small CLI.
final class SimulatedFCTransport: SerialTransport, Sendable {
    let path: String
    let boardID: String
    private let hub: SimulationHub
    private let incoming = ByteQueue()
    private let state = Mutex((cliMode: false, cliBuffer: "", parser: MSPParser()))

    init(path: String, boardID: String, hub: SimulationHub) {
        self.path = path
        self.boardID = boardID
        self.hub = hub
    }

    func write(_ data: Data) async throws {
        guard !incoming.isClosed else { throw SerialError.closed }
        let cliMode = state.withLock { $0.cliMode }
        if !cliMode && data == Data("#".utf8) {
            state.withLock { $0.cliMode = true }
            reply("\r\nEntering CLI Mode, type 'exit' to return, or 'help'\r\n\r\n# ")
            return
        }
        if cliMode {
            let lines = state.withLock { s -> [String] in
                s.cliBuffer += String(decoding: data, as: UTF8.self)
                var out: [String] = []
                while let idx = s.cliBuffer.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
                    out.append(String(s.cliBuffer[..<idx]))
                    s.cliBuffer.removeSubrange(...idx)
                }
                return out
            }
            for line in lines { handleCLI(line.trimmingCharacters(in: .whitespaces)) }
            return
        }
        let messages = state.withLock { $0.parser.feed(data) }
        for message in messages where message.direction == .request {
            handleMSP(message)
        }
    }

    func read(timeout: Duration) async throws -> Data {
        try await incoming.pop(timeout: timeout)
    }

    func discardInput() async { incoming.drain() }

    func close() async {
        incoming.close()
        hub.transportClosed(self)
    }

    func hubClosed() { incoming.close() }

    private func reply(_ text: String) { incoming.push(Data(text.utf8)) }

    private func scheduleReboot(to mode: SimulationHub.Mode) {
        let hub = self.hub, id = boardID
        let delay = 0.05 * hub.timeScale
        Task {
            try? await Task.sleep(for: .seconds(delay))
            hub.reboot(id, to: mode)
        }
    }

    // MARK: CLI

    private func handleCLI(_ line: String) {
        guard let (profile, variant, version, _) = hub.identity(of: boardID) else { return }
        reply(line + "\r\n")
        switch line {
        case "":
            reply("# ")
        case "diff all", "diff":
            var text = profile.diffText(extra: hub.settingsExtra(of: boardID))
            text = text.replacingOccurrences(of: " \(profile.version) ", with: " \(version) ")
            reply(text + "\r\n\r\n# ")
        case "dump all", "dump":
            reply(profile.dumpText() + "\r\n\r\n# ")
        case "version":
            reply(variant == .betaflight ? "# Betaflight / \(profile.targetName) (\(profile.boardIdentifier)) \(version)\r\n\r\n# "
                                         : "# INAV/\(profile.targetName) \(version)\r\n\r\n# ")
        case let command where variant == .betaflight && (command == "bl" || command.hasPrefix("bl ")):
            reply("\r\nRebooting into bootloader")
            if !profile.ignoresBootloaderRequest { scheduleReboot(to: .bootloader) }
        case "dfu" where variant == .inav:
            reply("\r\nRestarting in DFU mode")
            if !profile.ignoresBootloaderRequest { scheduleReboot(to: .bootloader) }
        case "exit":
            reply("\r\nLeaving CLI mode, rebooting\r\n")
            scheduleReboot(to: .firmware)
        case "save":
            reply("Saving\r\nRebooting\r\n")
            scheduleReboot(to: .firmware)
        default:
            let known = ["set ", "feature ", "serial ", "profile ", "rateprofile ", "aux ", "batch ", "resource ", "map ", "beacon ", "name ", "mixer "]
            if known.contains(where: { line.hasPrefix($0) }) && !line.contains("bogus") {
                if line.hasPrefix("set ") { hub.addSetting(line, to: boardID) }
                reply("\r\n# ")
            } else {
                reply("###ERROR IN \(line): UNKNOWN COMMAND###\r\n\r\n# ")
            }
        }
    }

    // MARK: MSP

    private func handleMSP(_ message: MSPMessage) {
        guard let (profile, variant, version, versionBytes) = hub.identity(of: boardID) else { return }
        var payload = Data()
        var isError = false

        func pstring(_ s: String) {
            payload.append(UInt8(s.utf8.count))
            payload.append(Data(s.utf8))
        }

        switch message.command {
        case MSPCommand.apiVersion.rawValue:
            payload = Data(profile.apiVersion)
        case MSPCommand.fcVariant.rawValue:
            payload = Data(variant.rawValue.utf8)
        case MSPCommand.fcVersion.rawValue:
            payload = Data(versionBytes)
            if variant == .betaflight && versionBytes[0] >= 25 { pstring(version) }
        case MSPCommand.boardInfo.rawValue:
            payload = Data(profile.boardIdentifier.utf8.prefix(4))
            payload.append(contentsOf: [0, 0, 2])
            payload.append(UInt8(1 | (profile.hasFlashBootloader ? 1 << 3 : 0)))
            pstring(profile.targetName)
            if variant == .betaflight {
                pstring(profile.boardName)
                pstring("SIMU")
                payload.append(Data(repeating: 0, count: 32))
                payload.append(contentsOf: [254, 2, 0x40, 0x1F, 0, 0, 0, 0])
            }
        case MSPCommand.buildInfo.rawValue:
            payload = Data("Dec  5 2026".utf8) + Data("20:58:00".utf8) + Data(profile.gitHash.utf8)
        case MSPCommand.mcuInfo.rawValue:
            if profile.reportsMCUInfo, let mcu = profile.mcu {
                payload = Data([254])
                pstring(mcu)
            } else {
                isError = true
            }
        case MSPCommand.reboot.rawValue:
            let mode = message.payload.first ?? 0
            payload = Data([mode])
            let wantsBootloader: Bool
            switch variant {
            case .betaflight: wantsBootloader = mode == 1 || (mode == 4 && profile.hasFlashBootloader)
            case .inav: wantsBootloader = versionBytes[0] >= 9 && mode != 0  // INAV < 9 ignores the payload
            case .unknown: wantsBootloader = false
            }
            if wantsBootloader {
                if !profile.ignoresBootloaderRequest { scheduleReboot(to: .bootloader) }
            } else {
                scheduleReboot(to: .firmware)
            }
        default:
            isError = true
        }

        let response = MSPMessage(command: message.command, payload: isError ? Data() : payload,
                                  direction: isError ? .error : .response, version: message.version)
        incoming.push(MSPCodec.encode(response))
    }
}

/// Simulated bootloader access for any backend kind (dfu-util or picotool behaviour).
public struct SimulatedFlashBackend: FlashBackend {
    public let kind: BackendKind
    let hub: SimulationHub

    public init(kind: BackendKind, hub: SimulationHub) {
        self.kind = kind
        self.hub = hub
    }

    public func detect(device: USBDeviceInfo, family: MCUFamily?) async throws -> BootloaderTarget {
        let (id, profile) = try hub.bootloaderBoard(for: device)
        let regions = try DfuMemoryLayout.parse(profile.memoryLayout)
        guard let region = DfuMemoryLayout.selectFirmwareRegion(regions, preferredName: family?.dfuRegion) else {
            throw FCError(.unsupported, title: "No flash region", message: "Simulated bootloader reports no flash region.")
        }
        return BootloaderTarget(backend: kind, usbID: device.usbID, deviceSerial: "SIM:\(id)", regionName: region.name,
                                memoryLayout: DfuMemoryLayout.normalize(profile.memoryLayout), altSetting: kind == .dfuUtil ? 0 : nil,
                                startAddress: region.startAddress, size: region.totalSize,
                                mcuHint: kind == .picotool ? profile.mcu : nil)
    }

    private func boardID(_ target: BootloaderTarget) throws -> String {
        guard let serial = target.deviceSerial, serial.hasPrefix("SIM:"), hub.mode(of: String(serial.dropFirst(4))) == .bootloader else {
            throw FCError(.bootloaderNotFound, title: "Bootloader disappeared", message: "The simulated board left bootloader mode.")
        }
        return String(serial.dropFirst(4))
    }

    private func pace(_ size: Int, progress: ProgressHandler) async throws {
        let steps = 40
        let total = max(0.4, Double(size) / Double(1024 * 1024) * 1.2) * hub.timeScale
        for i in 1...steps {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(total / Double(steps)))
            progress(Double(i) / Double(steps))
        }
    }

    public func readFlash(_ target: BootloaderTarget, to url: URL, progress: @escaping ProgressHandler) async throws {
        let id = try boardID(target)
        if hub.pluggedProfiles.first(where: { $0.id == id })?.readProtected == true {
            try await Task.sleep(for: .seconds(0.3 * hub.timeScale))
            throw DfuUtilBackend.classify("dfu-util: Error during upload (errTARGET)", operation: "reading the flash")!
        }
        try await pace(target.size, progress: progress)
        guard let flash = hub.readFlash(id) else { throw FCError(.bootloaderNotFound, title: "Board gone", message: "The board was unplugged.") }
        try flash.prefix(target.size).write(to: url)
    }

    public func writeFlash(_ target: BootloaderTarget, from url: URL, progress: @escaping ProgressHandler) async throws {
        let id = try boardID(target)
        let data = try Data(contentsOf: url)
        guard data.count <= target.size else {
            throw FCError(.toolFailed, title: "Image too large", message: "The image doesn't fit the flash region.")
        }
        try await pace(target.size, progress: progress)
        var flash = hub.readFlash(id) ?? Data()
        flash.replaceSubrange(0..<data.count, with: data)
        hub.writeFlash(id, data: flash)
    }

    public func exitBootloader(_ target: BootloaderTarget) async throws {
        let id = try boardID(target)
        hub.reboot(id, to: .firmware)
    }
}

public struct SimulatedHardwareEnvironment: HardwareEnvironment {
    public let hub: SimulationHub
    public init(hub: SimulationHub) { self.hub = hub }
    public var devices: any DeviceSource { hub }
    public var timeScale: Double { hub.timeScale }

    public func openSerial(_ port: SerialPortInfo, log: ActivityLog) async throws -> any SerialTransport {
        try hub.openTransport(path: port.path)
    }

    public func backend(_ kind: BackendKind, log: ActivityLog) throws -> any FlashBackend {
        kind == .settingsOnly ? SettingsOnlyBackend(reason: "Settings-only board") : SimulatedFlashBackend(kind: kind, hub: hub)
    }
}
