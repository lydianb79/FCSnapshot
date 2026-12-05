import Foundation

public struct SnapshotOptions: Sendable {
    public var label: String
    public var notes: String
    public var appVersion: String?
    /// What the app knew about the board before it entered DFU mode. Only used to name a
    /// flash-only snapshot when the firmware doesn't start afterwards.
    public var knownIdentity: FirmwareIdentity?
    /// User folder to save into (nil = directly in the library).
    public var group: String?

    public init(label: String = "", notes: String = "", appVersion: String? = nil, knownIdentity: FirmwareIdentity? = nil,
                group: String? = nil) {
        self.label = label
        self.notes = notes
        self.appVersion = appVersion
        self.knownIdentity = knownIdentity
        self.group = group
    }
}

/// Taking snapshots. What is saved depends on the board's mode:
/// - **Firmware running** → `runSettings`: settings only (`diff all`, `dump all`, board info). No DFU reboot.
/// - **DFU mode** → `runFull`: the whole flash image (firmware *and* settings, bit-exact), then the
///   firmware is started to also save `diff all` / `dump all` as readable text.
public struct SnapshotWorkflow: Sendable {
    let context: WorkflowContext
    let store: SnapshotStore

    public init(environment: any HardwareEnvironment, store: SnapshotStore, matrix: SupportMatrix = .shared,
                log: ActivityLog, events: @escaping EventHandler) {
        self.context = WorkflowContext(environment: environment, matrix: matrix, log: log, events: events)
        self.store = store
    }

    static let settingsOnlyReason = "Taken while the firmware was running. The flash can only be read in DFU mode, so this snapshot holds the settings only."

    // MARK: - Firmware running: settings only

    public func runSettings(port: SerialPortInfo, options: SnapshotOptions) async throws -> Snapshot {
        let events = context.events

        events(.started(.identify, port.path))
        let transport = try await context.openWithRetry(port, attempts: 1)
        let session = FirmwareSession(transport: transport, matrix: context.matrix, log: context.log)
        let identity: FirmwareIdentity
        let family: MCUFamily?
        let settings: (diff: String, dump: String)
        do {
            identity = try await session.identify()
            family = context.family(for: identity, port: port)
            events(.finished(.identify, "\(identity.variant.rawValue) \(identity.version) · \(identity.board)"))

            events(.started(.captureSettings))
            settings = try await session.captureSettings { events(.progress(.captureSettings, $0)) }
            events(.finished(.captureSettings, "\(settings.diff.split(separator: "\n").count) lines in diff"))

            // Leaving the CLI reboots the firmware on both Betaflight and INAV.
            events(.started(.restartFirmware))
            try? await session.exitCLI()
            await session.close()
        } catch {
            await session.close()
            throw error
        }
        if let back = try? await context.waitForFirmware(family: family, previousPort: port.path) {
            events(.finished(.restartFirmware, "\(back.variant.rawValue) \(back.version) running"))
        } else {
            events(.skipped(.restartFirmware, "The board didn't reconnect. Unplug and replug it."))
        }

        return try await save(identity: identity, mcu: identity.mcuName, family: family, target: nil, image: nil, sha: nil,
                              diff: settings.diff, dump: settings.dump,
                              reason: family?.settingsOnlyReason ?? Self.settingsOnlyReason, options: options)
    }

    // MARK: - DFU mode: firmware + settings

    public func runFull(device: USBDeviceInfo, options: SnapshotOptions) async throws -> Snapshot {
        let events = context.events
        let matrix = context.matrix

        // 1. Bootloader and flash layout. A family is only assumed if it matches this bootloader.
        events(.started(.detectBootloader))
        var family = options.knownIdentity.flatMap(matrix.family(for:)).flatMap {
            $0.bootloader.usbIDs.contains(device.usbID) ? $0 : nil
        }
        if let family, !family.supportsFullSnapshot {
            throw FCError(.unsupported, title: "This board's flash can't be read",
                          message: family.settingsOnlyReason ?? "\(family.name) flash can't be read.",
                          recovery: "Exit DFU mode and take a settings snapshot instead.")
        }
        let (backend, detectedTarget, detectedFamily, mcuHint) = try await context.detect(device: device, family: family)
        var target = detectedTarget
        family = family ?? detectedFamily
        events(.finished(.detectBootloader, String(format: "%@ at 0x%08X, %@", target.regionName, target.startAddress,
                                                  ByteCountFormatter.string(fromByteCount: Int64(target.size), countStyle: .binary))))

        // 2. Read the whole flash: firmware and settings.
        events(.started(.readFlash))
        let url = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-\(UUID().uuidString).bin")
        var image: URL?
        var sha: String?
        var unreadableReason: String?
        do {
            try await backend.readFlash(target, to: url) { events(.progress(.readFlash, $0)) }
            if target.size == 0 {
                target.size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                if target.backend == .picotool { target.memoryLayout = PicotoolBackend.layoutDescriptor(size: target.size) }
            }
            try FlashImage.validate(url, expectedSize: target.size)
            sha = try FlashImage.sha256(of: url)
            image = url
            events(.finished(.readFlash, "SHA-256 \(sha!.prefix(12))…"))
        } catch let error as FCError where error.kind == .readoutProtected {
            try? FileManager.default.removeItem(at: url)
            unreadableReason = error.message
            events(.skipped(.readFlash, error.message))
            events(.warning("The flash couldn't be read: \(error.message) Only the settings will be saved."))
        } catch {
            try? FileManager.default.removeItem(at: url)
            await context.tryExitBootloader(backend, target)
            throw error
        }

        // 3. Start the firmware, so the settings can also be saved as readable text.
        events(.started(.restartFirmware))
        try await backend.exitBootloader(target)
        var identity: FirmwareIdentity?
        var settings: (diff: String, dump: String)?
        var port: SerialPortInfo?
        do {
            port = try await context.waitForFirmwarePort(family: family)
        } catch {
            events(.skipped(.restartFirmware, "The firmware didn't start. The board may need a replug, or the firmware is broken."))
        }
        if let port {
            events(.finished(.restartFirmware, "Firmware started"))
            events(.started(.identify, port.path))
            let transport = try await context.openWithRetry(port)
            let session = FirmwareSession(transport: transport, matrix: matrix, log: context.log)
            do {
                let found = try await session.identify()
                identity = found
                family = family ?? context.family(for: found, port: port)
                events(.finished(.identify, "\(found.variant.rawValue) \(found.version) · \(found.board)"))
                events(.started(.captureSettings))
                settings = try await session.captureSettings { events(.progress(.captureSettings, $0)) }
                events(.finished(.captureSettings, "\(settings!.diff.split(separator: "\n").count) lines in diff"))
                try? await session.exitCLI()
            } catch {
                context.log(.app, "Settings couldn't be read after the flash read: \(FCError.wrap(error).message)", level: .warning)
            }
            await session.close()
            if settings != nil {
                // Leaving the CLI reboots the firmware once more; finish only when it's back.
                _ = try? await context.waitForFirmwarePort(family: family, previousPort: port.path)
            }
        }
        if settings == nil {
            if identity == nil { events(.skipped(.identify, "Firmware not running")) }
            events(.skipped(.captureSettings, "Only the flash image was saved; it contains the settings too."))
        }

        guard image != nil || settings != nil else {
            throw FCError(.readoutProtected, title: "Nothing could be saved",
                          message: "The flash is read-protected and the firmware didn't start, so neither the flash nor the settings could be read.",
                          details: unreadableReason)
        }

        let note = "# Settings text not available: the firmware didn't start after the flash was read.\n# The flash image (.bin) contains the settings.\n"
        let finalIdentity = identity ?? options.knownIdentity ?? .unknown
        return try await save(identity: finalIdentity, mcu: finalIdentity.mcuName ?? mcuHint, family: family,
                              target: target, image: image, sha: sha,
                              diff: settings?.diff ?? note, dump: settings?.dump ?? note,
                              reason: unreadableReason, options: options)
    }

    // MARK: - Save

    private func save(identity: FirmwareIdentity, mcu: String?, family: MCUFamily?, target: BootloaderTarget?, image: URL?,
                      sha: String?, diff: String, dump: String, reason: String?, options: SnapshotOptions) async throws -> Snapshot {
        let events = context.events
        events(.started(.save))
        let isFull = image != nil
        let sidecar = SnapshotSidecar(
            kind: isFull ? .full : .settingsOnly, createdAt: Date(), identity: identity, mcu: mcu, mcuFamily: family?.id,
            backend: isFull ? target?.backend : family?.backend,
            flash: isFull ? target.map { FlashRecord(regionName: $0.regionName, startAddress: $0.startAddress, size: $0.size) } : nil,
            bootloader: target.map { BootloaderRecord(usbID: $0.usbID, memoryLayout: $0.memoryLayout, altSetting: $0.altSetting) },
            sha256: isFull ? sha : nil, label: options.label, notes: options.notes,
            settingsOnlyReason: isFull ? nil : reason, appVersion: options.appVersion)
        let snapshot = try await store.save(SnapshotDraft(sidecar: sidecar, imageFile: image, diff: diff, dump: dump), group: options.group)
        events(.finished(.save, snapshot.baseName))
        context.log(.app, "Saved snapshot \(snapshot.baseName)")
        return snapshot
    }
}
