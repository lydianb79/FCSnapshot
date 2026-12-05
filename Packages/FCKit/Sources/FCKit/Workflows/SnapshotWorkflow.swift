import Foundation

public struct SnapshotOptions: Sendable {
    public var label: String
    public var notes: String
    public var askBeforeBootloader: Bool
    public var appVersion: String?
    /// Skip the bootloader and flash read: save only `diff all` / `dump all` and metadata.
    public var settingsOnly: Bool

    public init(label: String = "", notes: String = "", askBeforeBootloader: Bool = false, appVersion: String? = nil,
                settingsOnly: Bool = false) {
        self.label = label
        self.notes = notes
        self.settingsOnly = settingsOnly
        self.askBeforeBootloader = askBeforeBootloader
        self.appVersion = appVersion
    }
}

/// Take snapshot: MSP identity → CLI diff/dump → bootloader → read flash → back to firmware → save.
public struct SnapshotWorkflow: Sendable {
    let context: WorkflowContext
    let store: SnapshotStore

    public init(environment: any HardwareEnvironment, store: SnapshotStore, matrix: SupportMatrix = .shared,
                log: ActivityLog, events: @escaping EventHandler) {
        self.context = WorkflowContext(environment: environment, matrix: matrix, log: log, events: events)
        self.store = store
    }

    public func run(port: SerialPortInfo, options: SnapshotOptions, prompt: PromptHandler) async throws -> Snapshot {
        let events = context.events
        let log = context.log

        // 1. Identify
        events(.started(.identify, port.path))
        let transport = try await context.openWithRetry(port, attempts: 1)
        let session = FirmwareSession(transport: transport, matrix: context.matrix, log: log)
        var sessionOpen = true
        defer { if sessionOpen { Task { await session.close() } } }
        let identity = try await session.identify()
        var family = context.family(for: identity, port: port)
        events(.finished(.identify, "\(identity.variant.rawValue) \(identity.version) · \(identity.board)"))

        // 2. Settings
        events(.started(.captureSettings))
        let settings = try await session.captureSettings { events(.progress(.captureSettings, $0)) }
        events(.finished(.captureSettings, "\(settings.diff.split(separator: "\n").count) lines in diff"))

        // 3. Decide whether a full snapshot is possible
        var settingsOnlyReason = family?.settingsOnlyReason
        if settingsOnlyReason == nil, options.settingsOnly {
            settingsOnlyReason = "Settings-only snapshot was chosen, so the flash wasn't read."
        }
        if settingsOnlyReason == nil, options.askBeforeBootloader {
            let approved = await prompt(.confirmBootloaderReboot(board: identity.board))
            if !approved { settingsOnlyReason = "You chose not to reboot the board into its bootloader." }
        }

        var imageFile: URL?
        var target: BootloaderTarget?
        var backend: (any FlashBackend)?
        var mcu = identity.mcuName
        var sha: String?

        if let reason = settingsOnlyReason {
            for step in [WorkflowStep.enterBootloader, .detectBootloader, .readFlash] {
                events(.skipped(step, "Skipped: settings-only snapshot"))
            }
            if !options.settingsOnly { events(.warning("Settings-only snapshot: \(reason)")) }
            events(.started(.restartFirmware))
            try? await session.exitCLI()
            await session.close()
            sessionOpen = false
            if let back = try? await context.waitForFirmware(family: family, previousPort: port.path) {
                events(.finished(.restartFirmware, "\(back.variant.rawValue) \(back.version) running"))
            } else {
                events(.skipped(.restartFirmware, "The board didn't reconnect. Unplug and replug it."))
            }
        } else {
            // 4. Bootloader
            events(.started(.enterBootloader))
            let before = Set(context.environment.devices.current().usbDevices.map(\.id))
            try await session.rebootToBootloader(family: family)
            await session.close()
            sessionOpen = false
            events(.finished(.enterBootloader))

            events(.started(.detectBootloader))
            let usbIDs = Set(family?.bootloader.usbIDs ?? Array(context.matrix.allBootloaderIDs))
            let device = try await context.waitForBootloader(usbIDs: usbIDs, before: before, family: family)
            let detected = try await context.detect(device: device, family: family)
            backend = detected.0
            target = detected.1
            family = family ?? detected.2
            mcu = mcu ?? detected.3
            events(.finished(.detectBootloader, String(format: "%@ at 0x%08X, %@", detected.1.regionName, detected.1.startAddress,
                                                      ByteCountFormatter.string(fromByteCount: Int64(detected.1.size), countStyle: .binary))))

            // 5. Read
            events(.started(.readFlash))
            let url = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-\(UUID().uuidString).bin")
            do {
                try await detected.0.readFlash(detected.1, to: url) { events(.progress(.readFlash, $0)) }
                if target!.size == 0 {
                    target!.size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                    if target!.backend == .picotool { target!.memoryLayout = PicotoolBackend.layoutDescriptor(size: target!.size) }
                }
                try FlashImage.validate(url, expectedSize: target!.size)
                sha = try FlashImage.sha256(of: url)
                imageFile = url
                events(.finished(.readFlash, "SHA-256 \(sha!.prefix(12))…"))
            } catch let error as FCError where error.kind == .readoutProtected {
                try? FileManager.default.removeItem(at: url)
                settingsOnlyReason = error.message
                events(.skipped(.readFlash, error.message))
                events(.warning("Saved as settings-only snapshot: \(error.message)"))
            } catch {
                try? FileManager.default.removeItem(at: url)
                await context.tryExitBootloader(backend, target)
                throw error
            }

            // 6. Back to firmware
            events(.started(.restartFirmware))
            try await detected.0.exitBootloader(target!)
            do {
                let back = try await context.waitForFirmware(family: family)
                if back.variant != identity.variant || back.version != identity.version {
                    events(.warning("After restart the board reports \(back.variant.rawValue) \(back.version)."))
                }
                events(.finished(.restartFirmware, "\(back.variant.rawValue) \(back.version) running"))
            } catch {
                events(.skipped(.restartFirmware, "The board didn't reconnect by itself. Unplug and replug it — the snapshot is saved."))
            }
        }

        // 7. Save
        events(.started(.save))
        let isFull = imageFile != nil
        let sidecar = SnapshotSidecar(
            kind: isFull ? .full : .settingsOnly, createdAt: Date(), identity: identity, mcu: mcu, mcuFamily: family?.id,
            backend: isFull ? target?.backend : family?.backend,
            flash: isFull ? target.map { FlashRecord(regionName: $0.regionName, startAddress: $0.startAddress, size: $0.size) } : nil,
            bootloader: target.map { BootloaderRecord(usbID: $0.usbID, memoryLayout: $0.memoryLayout, altSetting: $0.altSetting) },
            sha256: isFull ? sha : nil, label: options.label, notes: options.notes,
            settingsOnlyReason: isFull ? nil : settingsOnlyReason, appVersion: options.appVersion)
        let snapshot = try await store.save(SnapshotDraft(sidecar: sidecar, imageFile: imageFile, diff: settings.diff, dump: settings.dump))
        events(.finished(.save, snapshot.baseName))
        log(.app, "Saved snapshot \(snapshot.baseName)")
        return snapshot
    }
}
