import Foundation

public struct RestoreResult: Sendable {
    public var identity: FirmwareIdentity?
    public var matchesSnapshot: Bool
}

/// A restore failed after writing started. Carries what the UI needs to offer Retry and a manual command.
public struct RestoreFailure: Error, Sendable {
    public var error: FCError
    /// The board was left in bootloader mode; Retry works from there.
    public var boardInBootloader: Bool
    public var manualCommand: String?
}

/// Restore a full snapshot: verify file → bootloader → safety check → confirm → write → verify → firmware.
public struct RestoreWorkflow: Sendable {
    let context: WorkflowContext

    public init(environment: any HardwareEnvironment, matrix: SupportMatrix = .shared, log: ActivityLog, events: @escaping EventHandler) {
        self.context = WorkflowContext(environment: environment, matrix: matrix, log: log, events: events)
    }

    /// - Parameter knownIdentity: what the app knew about the board before it entered DFU mode, so the
    ///   board name can still be checked when restoring from bootloader mode.
    public func run(snapshot: Snapshot, board: ConnectedBoard, askBeforeBootloader: Bool, knownIdentity: FirmwareIdentity? = nil,
                    prompt: PromptHandler) async throws -> RestoreResult {
        let events = context.events
        let sidecar = snapshot.sidecar
        guard sidecar.kind == .full, let image = snapshot.imageURL, let expectedSHA = sidecar.sha256 else {
            throw FCError(.unsupported, title: "Settings-only snapshot", message: "This snapshot has no flash image. Use “Apply Settings” instead.")
        }

        // 1. Check the file
        events(.started(.verifyImage))
        let actualSHA = try FlashImage.sha256(of: image)
        guard actualSHA == expectedSHA else {
            throw FCError(.checksumMismatch, title: "The snapshot file is damaged",
                          message: "The .bin file's SHA-256 doesn't match the one recorded when the snapshot was taken. It won't be written.",
                          details: "expected \(expectedSHA)\nactual   \(actualSHA)")
        }
        events(.finished(.verifyImage, "SHA-256 matches"))

        // 2. Get the board into the bootloader
        var identity: FirmwareIdentity?
        var family: MCUFamily?
        let device: USBDeviceInfo
        switch board {
        case .firmware(let port, _):
            events(.started(.identify, port.path))
            let transport = try await context.openWithRetry(port, attempts: 1)
            let session = FirmwareSession(transport: transport, matrix: context.matrix, log: context.log)
            do {
                identity = try await session.identify()
                family = context.family(for: identity!, port: port)
                events(.finished(.identify, "\(identity!.variant.rawValue) \(identity!.version) · \(identity!.board)"))
                if let snapshotFamily = sidecar.mcuFamily, let family, snapshotFamily != family.id {
                    throw FCError(.incompatible, title: "This snapshot doesn't fit this board",
                                  message: "The snapshot is for \(context.matrix.family(id: snapshotFamily)?.name ?? snapshotFamily), but this board is \(family.name).")
                }
                if askBeforeBootloader, !(await prompt(.confirmBootloaderReboot(board: identity!.board))) {
                    throw FCError.cancelled
                }
                events(.started(.enterBootloader))
                let before = Set(context.environment.devices.current().usbDevices.map(\.id))
                try await session.rebootToBootloader(family: family)
                await session.close()
                events(.finished(.enterBootloader))
                events(.started(.detectBootloader))
                let ids = Set(family?.bootloader.usbIDs ?? sidecar.bootloader.map { [$0.usbID] } ?? [])
                device = try await context.waitForBootloader(usbIDs: ids, before: before, family: family)
            } catch {
                await session.close()
                throw error
            }
        case .bootloader(let bootloaderDevice, _, _):
            events(.started(.detectBootloader))
            device = bootloaderDevice
            family = context.matrix.family(id: sidecar.mcuFamily).flatMap {
                $0.bootloader.usbIDs.contains(bootloaderDevice.usbID) ? $0 : nil
            }
            identity = knownIdentity
        }

        let (backend, target, detectedFamily, _) = try await context.detect(device: device, family: family)
        family = family ?? detectedFamily
        events(.finished(.detectBootloader, "\(target.regionName), \(ByteCountFormatter.string(fromByteCount: Int64(target.size), countStyle: .binary))"))

        // 3. Safety check
        events(.started(.checkCompatibility))
        let state = BoardState(identity: identity, family: family, target: target)
        let report = RestoreCompatibility.evaluate(snapshot: sidecar, board: state)
        if report.isBlocked {
            await context.tryExitBootloader(backend, target)
            throw FCError(.incompatible, title: "This snapshot can't be written to this board",
                          message: report.blockers.joined(separator: "\n"))
        }
        if report.needsOverride {
            events(.finished(.checkCompatibility, "\(report.warnings.count) warning(s)"))
            if !(await prompt(.overrideWarnings(report.warnings))) {
                await context.tryExitBootloader(backend, target)
                throw FCError.cancelled
            }
        } else {
            events(.finished(.checkCompatibility, "Same MCU, bootloader and flash layout"))
        }

        // 4. Confirm
        events(.started(.confirm))
        guard await prompt(.confirmRestore(RestorePlan(snapshot: sidecar, board: state, report: report))) else {
            await context.tryExitBootloader(backend, target)
            throw FCError.cancelled
        }
        events(.finished(.confirm))

        // 5. Write + 6. verify — failures here leave the board in the bootloader so Retry works.
        let manual = WorkflowContext.manualRestoreCommand(target: target, image: image)
        do {
            events(.started(.writeFlash))
            events(.writeStarted)
            try await backend.writeFlash(target, from: image) { events(.progress(.writeFlash, $0)) }
            events(.writeFinished)
            events(.finished(.writeFlash))

            events(.started(.verifyFlash))
            let ok = try await backend.verify(target, expectedSHA256: expectedSHA) { events(.progress(.verifyFlash, $0)) }
            guard ok else {
                throw FCError(.verificationFailed, title: "Verification failed",
                              message: "The flash content read back doesn't match the snapshot.")
            }
            events(.finished(.verifyFlash, "SHA-256 matches"))
        } catch {
            events(.writeFinished)
            throw RestoreFailure(error: FCError.wrap(error), boardInBootloader: true, manualCommand: manual)
        }

        // 7. Back to firmware
        events(.started(.restartFirmware))
        try await backend.exitBootloader(target)
        do {
            let back = try await context.waitForFirmware(family: family)
            let matches = back.variant == sidecar.variant && back.version == sidecar.version
            if matches {
                events(.finished(.restartFirmware, "\(back.variant.rawValue) \(back.version) running"))
            } else {
                events(.warning("The board runs \(back.variant.rawValue) \(back.version), expected \(sidecar.variant.rawValue) \(sidecar.version)."))
                events(.finished(.restartFirmware, "\(back.variant.rawValue) \(back.version) running"))
            }
            return RestoreResult(identity: back, matchesSnapshot: matches)
        } catch {
            throw RestoreFailure(
                error: FCError(.timeout, title: "The board didn't start",
                               message: "The flash was written and verified, but the firmware didn't show up over USB.",
                               recovery: "Unplug and replug the board. If it stays in bootloader mode, use Retry."),
                boardInBootloader: false, manualCommand: manual)
        }
    }
}

/// Settings-only restore: paste `diff all` into the CLI and `save`.
public struct SettingsRestoreWorkflow: Sendable {
    let context: WorkflowContext

    public init(environment: any HardwareEnvironment, matrix: SupportMatrix = .shared, log: ActivityLog, events: @escaping EventHandler) {
        self.context = WorkflowContext(environment: environment, matrix: matrix, log: log, events: events)
    }

    /// Returns the lines the firmware rejected.
    public func run(diff: String, sidecar: SnapshotSidecar, port: SerialPortInfo, prompt: PromptHandler) async throws -> [String] {
        let events = context.events
        events(.started(.identify, port.path))
        let transport = try await context.openWithRetry(port, attempts: 1)
        let session = FirmwareSession(transport: transport, matrix: context.matrix, log: context.log)
        do {
            let identity = try await session.identify()
            events(.finished(.identify, "\(identity.variant.rawValue) \(identity.version) · \(identity.board)"))

            events(.started(.checkCompatibility))
            let report = RestoreCompatibility.evaluateSettings(snapshot: sidecar, identity: identity)
            if report.isBlocked {
                throw FCError(.incompatible, title: "These settings don't fit", message: report.blockers.joined(separator: "\n"))
            }
            events(.finished(.checkCompatibility, report.warnings.isEmpty ? "OK" : "\(report.warnings.count) warning(s)"))

            events(.started(.confirm))
            guard await prompt(.confirmApplySettings(diff: diff, warnings: report.warnings)) else { throw FCError.cancelled }
            events(.finished(.confirm))

            events(.started(.applySettings))
            let lines = diff.components(separatedBy: .newlines)
            let errors = try await session.cli.apply(lines: lines) { events(.progress(.applySettings, $0)) }
            try await session.cli.sendReboot("save")
            await session.close()
            events(.finished(.applySettings, errors.isEmpty ? "All lines accepted" : "\(errors.count) line(s) rejected"))

            events(.started(.restartFirmware))
            if let back = try? await context.waitForFirmware(family: context.family(for: identity, port: port), previousPort: port.path) {
                events(.finished(.restartFirmware, "\(back.variant.rawValue) \(back.version) running"))
            } else {
                events(.skipped(.restartFirmware, "The board didn't reconnect. Unplug and replug it."))
            }
            return errors
        } catch {
            await session.close()
            throw error
        }
    }
}

/// The manual "Enter DFU" / "Exit DFU" buttons.
public struct BootloaderControl: Sendable {
    let context: WorkflowContext

    public init(environment: any HardwareEnvironment, matrix: SupportMatrix = .shared, log: ActivityLog, events: @escaping EventHandler) {
        self.context = WorkflowContext(environment: environment, matrix: matrix, log: log, events: events)
    }

    /// Reboots the running firmware into its bootloader and waits until the bootloader device appears.
    public func enter(port: SerialPortInfo) async throws -> USBDeviceInfo {
        let events = context.events
        events(.started(.enterBootloader))
        let transport = try await context.openWithRetry(port, attempts: 1)
        let session = FirmwareSession(transport: transport, matrix: context.matrix, log: context.log)
        let before = Set(context.environment.devices.current().usbDevices.map(\.id))
        let family: MCUFamily?
        do {
            let identity = try await session.identify()
            family = context.family(for: identity, port: port)
            try await session.rebootToBootloader(family: family)
            await session.close()
        } catch {
            await session.close()
            throw error
        }
        events(.finished(.enterBootloader))
        events(.started(.detectBootloader))
        let ids = Set(family?.bootloader.usbIDs ?? Array(context.matrix.allBootloaderIDs))
        let device = try await context.waitForBootloader(usbIDs: ids, before: before, family: family)
        events(.finished(.detectBootloader, "\(device.usbID) detected"))
        return device
    }

    /// Starts the firmware from bootloader mode.
    public func exit(device: USBDeviceInfo) async throws -> FirmwareIdentity? {
        let events = context.events
        events(.started(.restartFirmware))
        let (backend, target, family, _) = try await context.detect(device: device, family: nil)
        try await backend.exitBootloader(target)
        let identity = try? await context.waitForFirmware(family: family)
        if let identity {
            events(.finished(.restartFirmware, "\(identity.variant.rawValue) \(identity.version) running"))
        } else {
            events(.skipped(.restartFirmware, "The firmware didn't show up. If the board stays in bootloader mode, unplug and replug it."))
        }
        return identity
    }
}
