import Foundation

public struct RestoreResult: Sendable {
    public var identity: FirmwareIdentity?
    public var matchesSnapshot: Bool
    /// Firmware-only restore: lines of the kept settings the new firmware rejected.
    public var rejectedSettings: [String] = []
}

/// The board's own settings, read before it entered DFU, to put back after a firmware-only restore.
public struct KeptSettings: Sendable {
    public var text: String
    public var identity: FirmwareIdentity

    public init(text: String, identity: FirmwareIdentity) {
        self.text = text
        self.identity = identity
    }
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
    /// - Parameter keepSettings: firmware-only restore: after writing the image, these settings (the board's own,
    ///   read before it entered DFU) are applied again instead of the settings in the image.
    public func run(snapshot: Snapshot, board: ConnectedBoard, askBeforeBootloader: Bool, knownIdentity: FirmwareIdentity? = nil,
                    keepSettings: KeptSettings? = nil, safety: SafetyBackupProvider? = nil,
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

        if let keepSettings, keepSettings.identity.variant != sidecar.variant {
            await context.tryExitBootloader(backend, target)
            throw FCError(.incompatible, title: "The settings can't be kept",
                          message: "The board's settings are for \(keepSettings.identity.variant.displayName), but the snapshot's firmware is \(sidecar.variant.displayName). Settings can't move between the two.",
                          recovery: "Use Restore (firmware + settings) instead.")
        }

        // 4. Confirm
        events(.started(.confirm))
        guard await prompt(.confirmRestore(RestorePlan(snapshot: sidecar, board: state, report: report,
                                                         keepsSettings: keepSettings != nil))) else {
            await context.tryExitBootloader(backend, target)
            throw FCError.cancelled
        }
        events(.finished(.confirm))

        // Safety backup of what's on the board now, before anything is overwritten (if the user chose one).
        let chosenSafety = await safety?()
        if safety != nil && chosenSafety == nil { events(.skipped(.safetyBackup, "Not selected")) }
        if let safety = chosenSafety {
            do {
                try await makeSafetyBackup(safety, backend: backend, target: target, identity: identity ?? keepSettings?.identity,
                                           kept: keepSettings, family: family, replacing: snapshot)
            } catch {
                await context.tryExitBootloader(backend, target)
                throw FCError(.fileError, title: "Safety backup failed — nothing was written",
                              message: FCError.wrap(error).message,
                              recovery: "Check the library folder, or turn off the safety backup in Settings and try again.")
            }
        }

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
            guard let keepSettings else { return RestoreResult(identity: back, matchesSnapshot: matches) }
            let rejected = try await applyKeptSettings(keepSettings, family: family)
            return RestoreResult(identity: back, matchesSnapshot: matches, rejectedSettings: rejected)
        } catch let failure as RestoreFailure {
            throw failure
        } catch let error as FCError where error.kind == .protocolError || error.kind == .portBusy {
            throw RestoreFailure(
                error: FCError(.protocolError, title: "The firmware is back, but the settings weren't applied",
                               message: "The firmware was written, but putting the board's settings back failed: \(error.message)",
                               recovery: "The board's settings from before are in the log. Restore a settings backup, or paste them in the Configurator CLI."),
                boardInBootloader: false, manualCommand: nil)
        } catch {
            throw RestoreFailure(
                error: FCError(.timeout, title: "The board didn't start",
                               message: "The flash was written and verified, but the firmware didn't show up over USB.",
                               recovery: "Unplug and replug the board. If it stays in bootloader mode, use Retry."),
                boardInBootloader: false, manualCommand: manual)
        }
    }
}

extension RestoreWorkflow {
    /// Saves the board's current flash (and settings, if known) into the "Auto" folder.
    func makeSafetyBackup(_ safety: SafetyBackupOptions, backend: any FlashBackend, target: BootloaderTarget,
                          identity: FirmwareIdentity?, kept: KeptSettings?, family: MCUFamily?, replacing: Snapshot) async throws {
        let events = context.events
        events(.started(.safetyBackup))
        var image: URL?
        var sha: String?
        if safety.readFlash {
            let url = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-safety-\(UUID().uuidString).bin")
            do {
                try await backend.readFlash(target, to: url) { events(.progress(.safetyBackup, $0)) }
                try FlashImage.validate(url, expectedSize: target.size)
                sha = try FlashImage.sha256(of: url)
                image = url
            } catch let error as FCError where error.kind == .readoutProtected {
                try? FileManager.default.removeItem(at: url)
                context.log(.app, "Safety backup: the flash can't be read (\(error.message))", level: .warning)
            }
        }
        guard image != nil || kept != nil else {
            events(.skipped(.safetyBackup, "Nothing could be read from the board."))
            return
        }
        let note = "# Settings text not available: the board was already in DFU mode when the safety backup was taken.\n"
        let finalIdentity = identity ?? .unknown
        let sidecar = SnapshotSidecar(
            kind: image != nil ? .full : .settingsOnly, createdAt: Date(), identity: finalIdentity,
            mcu: finalIdentity.mcuName ?? target.mcuHint, mcuFamily: family?.id,
            backend: image != nil ? target.backend : nil,
            flash: image != nil ? FlashRecord(regionName: target.regionName, startAddress: target.startAddress, size: target.size) : nil,
            bootloader: BootloaderRecord(usbID: target.usbID, memoryLayout: target.memoryLayout, altSetting: target.altSetting),
            sha256: sha, label: "before restore",
            notes: "Automatic safety backup taken before restoring \(replacing.baseName).",
            settingsOnlyReason: image == nil ? "Automatic safety backup of the board's settings." : nil,
            appVersion: safety.appVersion)
        let saved = try await safety.store.save(SnapshotDraft(sidecar: sidecar, imageFile: image,
                                                              diff: kept?.text ?? note, dump: kept?.text ?? note),
                                                group: SafetyBackupOptions.folder)
        events(.finished(.safetyBackup, "Saved in “\(SafetyBackupOptions.folder)”: \(saved.baseName)"))
    }

    /// Puts the board's own settings back after the firmware image was written.
    func applyKeptSettings(_ kept: KeptSettings, family: MCUFamily?) async throws -> [String] {
        let events = context.events
        events(.started(.applySettings))
        context.log(.app, "Settings kept from before the firmware restore:\n\(kept.text)", level: .debug)
        let port = try await context.waitForFirmwarePort(family: family)
        let transport = try await context.openWithRetry(port)
        let session = FirmwareSession(transport: transport, matrix: context.matrix, log: context.log)
        do {
            let rejected = try await session.cli.apply(lines: kept.text.components(separatedBy: .newlines)) {
                events(.progress(.applySettings, $0))
            }
            try await session.cli.sendReboot("save")
            await session.close()
            events(.finished(.applySettings, rejected.isEmpty ? "All settings put back" : "\(rejected.count) line(s) rejected by this firmware"))
            _ = try? await context.waitForFirmwarePort(family: family, previousPort: port.path)
            return rejected
        } catch {
            await session.close()
            throw error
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
    public func run(diff: String, sidecar: SnapshotSidecar, port: SerialPortInfo, safety: SafetyBackupProvider? = nil,
                    prompt: PromptHandler) async throws -> [String] {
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

            let chosenSafety = await safety?()
            if safety != nil && chosenSafety == nil { events(.skipped(.safetyBackup, "Not selected")) }
            if let safety = chosenSafety {
                events(.started(.safetyBackup))
                let current = try await session.captureSettings()
                let backup = SnapshotSidecar(
                    kind: .settingsOnly, createdAt: Date(), identity: identity, mcu: identity.mcuName,
                    mcuFamily: context.family(for: identity, port: port)?.id, backend: nil, flash: nil, bootloader: nil,
                    sha256: nil, label: "before restore", notes: "Automatic safety backup taken before restoring settings.",
                    settingsOnlyReason: "Automatic safety backup of the board's settings.", appVersion: safety.appVersion)
                let saved = try await safety.store.save(SnapshotDraft(sidecar: backup, imageFile: nil, diff: current.diff, dump: current.dump),
                                                        group: SafetyBackupOptions.folder)
                events(.finished(.safetyBackup, "Saved in “\(SafetyBackupOptions.folder)”: \(saved.baseName)"))
            }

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
        try await enter(port: port, keepSettings: false).device
    }

    /// Reboots into the bootloader. With `keepSettings`, the board's `diff all` is read first (the CLI's
    /// bootloader command then does the reboot), so a firmware-only restore can put the settings back.
    public func enter(port: SerialPortInfo, keepSettings: Bool) async throws -> (device: USBDeviceInfo, kept: KeptSettings?) {
        let events = context.events
        events(.started(.enterBootloader))
        let transport = try await context.openWithRetry(port, attempts: 1)
        let session = FirmwareSession(transport: transport, matrix: context.matrix, log: context.log)
        let before = Set(context.environment.devices.current().usbDevices.map(\.id))
        let family: MCUFamily?
        var kept: KeptSettings?
        do {
            let identity = try await session.identify()
            family = context.family(for: identity, port: port)
            if keepSettings {
                if let settings = try? await session.captureSettings() {
                    kept = KeptSettings(text: settings.diff, identity: identity)
                } else {
                    context.log(.app, "The board's settings couldn't be read before entering DFU", level: .warning)
                }
            }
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
        return (device, kept)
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

/// Reads the settings currently on a running board (for "Compare with Board").
public struct BoardSettingsReader: Sendable {
    let context: WorkflowContext

    public init(environment: any HardwareEnvironment, matrix: SupportMatrix = .shared, log: ActivityLog) {
        self.context = WorkflowContext(environment: environment, matrix: matrix, log: log, events: { _ in })
    }

    /// Returns the board's identity and `diff all`. Leaving the CLI restarts the board once.
    public func read(port: SerialPortInfo) async throws -> (identity: FirmwareIdentity, diff: String) {
        let transport = try await context.openWithRetry(port, attempts: 1)
        let session = FirmwareSession(transport: transport, matrix: context.matrix, log: context.log)
        do {
            let identity = try await session.identify()
            let diff = try await session.cli.run("diff all")
            try? await session.exitCLI()
            await session.close()
            return (identity, diff)
        } catch {
            await session.close()
            throw error
        }
    }
}
