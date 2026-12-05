import Foundation

/// A conversation with running firmware: identity over MSP, settings over the CLI, and reboot into the bootloader.
public actor FirmwareSession {
    public nonisolated let transport: any SerialTransport
    public let msp: MSPClient
    public let cli: FCCLI
    private let log: ActivityLog
    private let matrix: SupportMatrix
    public private(set) var identity: FirmwareIdentity?

    public init(transport: any SerialTransport, matrix: SupportMatrix = .shared, log: ActivityLog = .silent) {
        self.transport = transport
        self.matrix = matrix
        self.log = log
        self.msp = MSPClient(transport: transport, log: log)
        self.cli = FCCLI(transport: transport, log: log)
    }

    /// Reads variant, version, board and build info over MSP.
    public func identify() async throws -> FirmwareIdentity {
        if let identity { return identity }
        let variantCode = MSPPayload.variant(try await msp.request(.fcVariant)) ?? ""
        guard let variant = FirmwareVariant(rawValue: variantCode) else {
            throw FCError(.unsupported, title: "Unsupported firmware",
                          message: "This board runs \"\(variantCode)\" firmware. FC Snapshot supports Betaflight and INAV.")
        }
        let api = (try? await msp.request(.apiVersion)).flatMap(MSPPayload.apiVersion) ?? ""
        let version = MSPPayload.version(try await msp.request(.fcVersion)) ?? "?"
        let board = MSPPayload.boardInfo(try await msp.request(.boardInfo))
        let build = (try? await msp.request(.buildInfo)).flatMap { MSPPayload.buildInfo($0, variant: variant) }

        var mcu: String?
        if variant == .betaflight {
            mcu = (try? await msp.request(.mcuInfo, timeout: .milliseconds(400), attempts: 1)).flatMap(MSPPayload.mcuInfo)
            if mcu == nil, let target = board?.targetName, matrix.family(forMCU: target) != nil {
                mcu = target  // Betaflight 4.4+: the target is the MCU
            }
        }

        let identity = FirmwareIdentity(
            variant: variant, version: version, apiVersion: api,
            boardIdentifier: board?.boardIdentifier ?? "", targetName: board?.targetName ?? "",
            boardName: board?.boardName ?? "", manufacturerId: board?.manufacturerId ?? "",
            buildDate: build?.date ?? "", buildTime: build?.time ?? "", gitHash: build?.gitHash ?? "",
            mcuName: mcu, hasFlashBootloader: board?.hasFlashBootloader ?? false)
        log(.msp, "\(variant.rawValue) \(version) on \(identity.board) (\(mcu ?? "MCU unknown")), git \(identity.gitHash)")
        self.identity = identity
        return identity
    }

    /// Captures `diff all` and `dump all` through the CLI. Leaves the FC in CLI mode.
    public func captureSettings(progress: ProgressHandler = { _ in }) async throws -> (diff: String, dump: String) {
        try await cli.enter()
        progress(0.1)
        let diff = try await cli.run("diff all")
        progress(0.5)
        let dump = try await cli.run("dump all", idleTimeout: .seconds(5), totalTimeout: .seconds(120))
        progress(1)
        guard diff.contains("#") || !diff.isEmpty else {
            throw FCError(.protocolError, title: "Settings could not be read", message: "`diff all` returned nothing.")
        }
        return (diff, dump)
    }

    /// Reboots into the bootloader with the method that matches the firmware and MCU:
    /// Betaflight `bl` / MSP_REBOOT 1 (ROM) or 4 (flash bootloader); INAV `dfu` / MSP_REBOOT 1 (9.0+).
    public func rebootToBootloader(family: MCUFamily?) async throws {
        if let family, !family.bootloader.softwareEntry {
            throw FCError(.unsupported, title: "Manual bootloader entry needed",
                          message: "\(family.name) can't be put into bootloader mode by software.",
                          recovery: "Hold the BOOT button while plugging in USB.")
        }
        let identity = try await identify()
        guard let spec = matrix.reboot(for: identity.variant) else { return }

        if await cli.isActive || identity.majorVersion < spec.mspRebootMinimumMajorVersion {
            log(.bootloader, "Rebooting to bootloader with CLI `\(spec.cliBootloaderCommand)`")
            try await cli.sendReboot(spec.cliBootloaderCommand)
        } else {
            let mode = identity.hasFlashBootloader ? (spec.mspRebootFlashBootloader ?? spec.mspRebootRom) : spec.mspRebootRom
            log(.bootloader, "Rebooting to bootloader with MSP_REBOOT \(mode)")
            do {
                _ = try await msp.request(.reboot, payload: Data([mode]), timeout: .milliseconds(500), attempts: 1)
            } catch let error as FCError where error.kind == .timeout {
                // The board may reset before it answers.
            } catch let error as FCError where error.kind == .protocolError {
                log(.bootloader, "MSP reboot rejected, falling back to CLI `\(spec.cliBootloaderCommand)`", level: .warning)
                try await cli.sendReboot(spec.cliBootloaderCommand)
            }
        }
    }

    /// Leaves the CLI. Both firmwares reboot on `exit`.
    public func exitCLI() async throws {
        if await cli.isActive { try await cli.sendReboot("exit") }
    }

    public func close() async {
        await transport.close()
    }
}
