import Foundation
import Synchronization
import Testing
@testable import FCKit

/// Records workflow events and answers prompts.
final class Recorder: Sendable {
    let events = Mutex([WorkflowEvent]())
    let prompts = Mutex([WorkflowPrompt]())
    let answer: @Sendable (WorkflowPrompt) -> Bool

    init(answer: @escaping @Sendable (WorkflowPrompt) -> Bool = { _ in true }) {
        self.answer = answer
    }

    var handler: EventHandler { { [self] event in events.withLock { $0.append(event) } } }
    var prompt: PromptHandler { { [self] p in prompts.withLock { $0.append(p) }; return answer(p) } }

    func finished(_ step: WorkflowStep) -> Bool {
        events.withLock { $0.contains { if case .finished(step, _) = $0 { true } else { false } } }
    }

    func skipped(_ step: WorkflowStep) -> Bool {
        events.withLock { $0.contains { if case .skipped(step, _) = $0 { true } else { false } } }
    }

    var askedForManualEntry: Bool {
        events.withLock { $0.contains { if case .waitingForManualBootloader = $0 { true } else { false } } }
    }
}

struct Rig {
    let hub = SimulationHub(timeScale: 0.02)
    let root: URL
    let store: SnapshotStore
    var environment: SimulatedHardwareEnvironment { SimulatedHardwareEnvironment(hub: hub) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-wf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = SnapshotStore(root: root)
    }

    func profile(_ id: String) -> SimulatedBoardProfile {
        SimulatedBoardProfile.all.first { $0.id == id }!
    }

    func plug(_ id: String, mode: SimulationHub.Mode = .firmware) -> SimulatedBoardProfile {
        let p = profile(id)
        hub.plug(p, mode: mode)
        return p
    }

    func port(_ id: String) -> SerialPortInfo {
        hub.current().serialPorts.first { $0.path.hasSuffix(id) }!
    }

    func board(_ id: String) -> ConnectedBoard {
        DeviceClassifier.boards(in: hub.current()).first { $0.id.contains(id) }!
    }

    func waitForMode(_ id: String, _ mode: SimulationHub.Mode) async throws {
        _ = try await DeviceWaiter.waitFor(source: hub, timeout: .seconds(3)) { snapshot -> Bool? in
            let present = mode == .firmware ? snapshot.serialPorts.contains { $0.path.hasSuffix(id) }
                                            : snapshot.usbDevices.contains { $0.id == "sim:\(id):bl" }
            return present ? true : nil
        }
    }

    /// Firmware running: settings snapshot.
    func settingsSnapshot(_ id: String, label: String = "", recorder: Recorder = Recorder()) async throws -> Snapshot {
        let workflow = SnapshotWorkflow(environment: environment, store: store, log: .silent, events: recorder.handler)
        return try await workflow.runSettings(port: port(id), options: SnapshotOptions(label: label))
    }

    func bootloaderDevice(_ id: String) -> USBDeviceInfo {
        hub.current().usbDevices.first { $0.id == "sim:\(id):bl" }!
    }

    /// Puts the board into DFU mode (as the Enter DFU button would), then takes a full snapshot there.
    func fullSnapshot(_ id: String, label: String = "", known: FirmwareIdentity? = nil,
                      recorder: Recorder = Recorder()) async throws -> Snapshot {
        if hub.mode(of: id) != .bootloader {
            hub.reboot(id, to: .bootloader)
            try await waitForMode(id, .bootloader)
        }
        let workflow = SnapshotWorkflow(environment: environment, store: store, log: .silent, events: recorder.handler)
        return try await workflow.runFull(device: bootloaderDevice(id), options: SnapshotOptions(label: label, knownIdentity: known))
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

@Suite("Workflows on simulated boards", .serialized)
struct WorkflowTests {
    @Test(arguments: ["f405-btfl", "f722-inav7", "h743-btfl2026", "h750-exst", "at32-inav9", "apm32-btfl", "rp2350-btfl"])
    func fullSnapshotPerBackend(id: String) async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        let profile = rig.plug(id)
        let recorder = Recorder()
        let snapshot = try await rig.fullSnapshot(id, label: "test", recorder: recorder)

        #expect(snapshot.sidecar.kind == .full)
        #expect(snapshot.sidecar.mcuFamily == profile.familyID)
        #expect(snapshot.sidecar.flash?.size == profile.flashSize)
        #expect(snapshot.sidecar.flash?.startAddress == profile.startAddress)
        #expect(snapshot.sidecar.bootloader?.usbID == profile.bootloaderUSBID)
        let image = try Data(contentsOf: try #require(snapshot.imageURL))
        #expect(image == rig.hub.flash(of: id))
        #expect(FlashImage.sha256(of: image) == snapshot.sidecar.sha256)
        #expect(snapshot.sidecar.board == profile.identity.board)
        #expect(snapshot.baseName.contains("_\(profile.variant.rawValue)_\(profile.version)_"))
        #expect(try String(contentsOf: snapshot.diffURL, encoding: .utf8).contains("set gyro_lpf1_static_hz"))
        #expect(try String(contentsOf: snapshot.dumpURL, encoding: .utf8).contains("sim_param_199"))
        #expect(recorder.finished(.restartFirmware))
        #expect(rig.hub.mode(of: id) == .firmware)
    }

    @Test func inav7UsesCLIBecauseMSPRebootIsIgnored() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("f722-inav7")
        let snapshot = try await rig.fullSnapshot("f722-inav7")
        #expect(snapshot.sidecar.kind == .full)
        // Family isn't reported by INAV; it was inferred from the DFU layout.
        #expect(snapshot.sidecar.mcu == "STM32F722")
    }

    @Test func settingsOnlyBoard() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("n657-btfl")
        let recorder = Recorder()
        let snapshot = try await rig.settingsSnapshot("n657-btfl", recorder: recorder)
        #expect(snapshot.sidecar.kind == .settingsOnly)
        #expect(snapshot.sidecar.settingsOnlyReason?.contains("XSPI") == true)
        #expect(snapshot.imageURL == nil)
        try await rig.waitForMode("n657-btfl", .firmware)
    }

    @Test func readProtectedFallsBackToSettingsOnly() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("f411-rdp")
        let snapshot = try await rig.fullSnapshot("f411-rdp")
        #expect(snapshot.sidecar.kind == .settingsOnly)
        #expect(try String(contentsOf: snapshot.diffURL, encoding: .utf8).contains("set gyro_lpf1_static_hz"))
        #expect(snapshot.sidecar.settingsOnlyReason?.localizedCaseInsensitiveContains("protection") == true)
        #expect(rig.hub.mode(of: "f411-rdp") == .firmware)
    }

    @Test func busyPortIsReported() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("f722-busy")
        await #expect { try await rig.settingsSnapshot("f722-busy") } throws: { ($0 as? FCError)?.kind == .portBusy }
    }

    @Test func firmwareModeTakesSettingsWithoutDFU() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("f405-btfl")
        let modes = Mutex([SimulationHub.Mode]())
        let watcher = Task {
            for await snapshot in rig.hub.snapshots() {
                if snapshot.usbDevices.contains(where: { $0.id == "sim:f405-btfl:bl" }) { modes.withLock { $0.append(.bootloader) } }
            }
        }
        defer { watcher.cancel() }
        let snapshot = try await rig.settingsSnapshot("f405-btfl")
        #expect(snapshot.sidecar.kind == .settingsOnly)
        #expect(snapshot.imageURL == nil)
        #expect(snapshot.sidecar.settingsOnlyReason?.contains("DFU mode") == true)
        #expect(try String(contentsOf: snapshot.diffURL, encoding: .utf8).contains("set gyro_lpf1_static_hz"))
        #expect(modes.withLock { $0.isEmpty })  // never entered the bootloader
        try await rig.waitForMode("f405-btfl", .firmware)
    }

    @Test func fullSnapshotAfterEnterDFUButton() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        let profile = rig.plug("at32-inav9")
        let control = BootloaderControl(environment: rig.environment, log: .silent, events: { _ in })
        let device = try await control.enter(port: rig.port("at32-inav9"))
        let workflow = SnapshotWorkflow(environment: rig.environment, store: rig.store, log: .silent, events: { _ in })
        let snapshot = try await workflow.runFull(device: device, options: SnapshotOptions(knownIdentity: profile.identity))
        #expect(snapshot.sidecar.kind == .full)
        #expect(snapshot.sidecar.variant == .inav)
        #expect(snapshot.sidecar.mcuFamily == "at32f43x")
        #expect(try String(contentsOf: snapshot.diffURL, encoding: .utf8).contains("set gyro_lpf1_static_hz"))
        try await rig.waitForMode("at32-inav9", .firmware)
    }

    @Test func brokenFirmwareStillSavesTheFlash() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        let profile = rig.plug("f405-broken", mode: .bootloader)
        let recorder = Recorder()
        let snapshot = try await rig.fullSnapshot("f405-broken", known: profile.identity, recorder: recorder)
        #expect(snapshot.sidecar.kind == .full)
        #expect(try Data(contentsOf: try #require(snapshot.imageURL)) == rig.hub.flash(of: "f405-broken"))
        #expect(snapshot.sidecar.board == "MATEKF405")  // named from what the app knew before DFU
        #expect(try String(contentsOf: snapshot.diffURL, encoding: .utf8).contains("Settings text not available"))
        #expect(recorder.skipped(.captureSettings))
        #expect(rig.hub.mode(of: "f405-broken") == .bootloader)
    }

    @Test func brokenFirmwareWithoutKnownIdentityIsUnknown() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("f405-broken", mode: .bootloader)
        let snapshot = try await rig.fullSnapshot("f405-broken")
        #expect(snapshot.sidecar.kind == .full)
        #expect(snapshot.sidecar.variant == .unknown)
        #expect(snapshot.sidecar.mcuFamily == "stm32f4")  // inferred from the DFU layout
        #expect(snapshot.baseName.contains("_UNKNOWN_"))
    }

    @Test func restoreWritesVerifiesAndRestartsTheSnapshotFirmware() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("f405-btfl")
        let snapshot = try await rig.fullSnapshot("f405-btfl")
        let original = rig.hub.flash(of: "f405-btfl")!

        // "Flash" other firmware onto the board.
        var other = original
        other.replaceSubrange(0..<64, with: SimulatedBoardProfile.header(variant: .betaflight, version: "2026.12.1", versionBytes: [26, 12, 1]))
        other[100_000] ^= 0xFF
        rig.hub.writeFlash("f405-btfl", data: other)

        let recorder = Recorder()
        let restore = RestoreWorkflow(environment: rig.environment, log: .silent, events: recorder.handler)
        let result = try await restore.run(snapshot: snapshot, board: rig.board("f405-btfl"), askBeforeBootloader: false, prompt: recorder.prompt)

        #expect(rig.hub.flash(of: "f405-btfl") == original)
        #expect(result.matchesSnapshot)
        #expect(result.identity?.version == "4.5.1")
        #expect(recorder.finished(.verifyFlash))
        #expect(recorder.prompts.withLock { $0.contains { if case .confirmRestore = $0 { true } else { false } } })
    }

    @Test func restoreFromBootloaderModeAsksForOverride() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("rp2350-btfl")
        let snapshot = try await rig.fullSnapshot("rp2350-btfl")
        rig.hub.unplug("rp2350-btfl")
        _ = rig.plug("rp2350-btfl", mode: .bootloader)

        let recorder = Recorder()
        let restore = RestoreWorkflow(environment: rig.environment, log: .silent, events: recorder.handler)
        let result = try await restore.run(snapshot: snapshot, board: rig.board("rp2350-btfl"), askBeforeBootloader: false, prompt: recorder.prompt)
        #expect(result.matchesSnapshot)
        #expect(recorder.prompts.withLock { $0.contains { if case .overrideWarnings = $0 { true } else { false } } })
    }

    @Test func restoreInDFUWithKnownBoardNeedsNoOverride() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        let profile = rig.plug("f405-btfl")
        let snapshot = try await rig.fullSnapshot("f405-btfl")
        rig.hub.reboot("f405-btfl", to: .bootloader)
        try await rig.waitForMode("f405-btfl", .bootloader)
        let recorder = Recorder()
        let restore = RestoreWorkflow(environment: rig.environment, log: .silent, events: recorder.handler)
        let result = try await restore.run(snapshot: snapshot, board: rig.board("f405-btfl"), askBeforeBootloader: false,
                                           knownIdentity: profile.identity, prompt: recorder.prompt)
        #expect(result.matchesSnapshot)
        #expect(!recorder.prompts.withLock { $0.contains { if case .overrideWarnings = $0 { true } else { false } } })
    }

    @Test func firmwareOnlyRestoreKeepsTheBoardsSettings() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("f405-btfl")
        let snapshot = try await rig.fullSnapshot("f405-btfl")
        try await rig.waitForMode("f405-btfl", .firmware)
        // The pilot tunes the board after the backup.
        rig.hub.addSetting("set p_roll = 77", to: "f405-btfl")

        let control = BootloaderControl(environment: rig.environment, log: .silent, events: { _ in })
        let entered = try await control.enter(port: rig.port("f405-btfl"), keepSettings: true)
        let kept = try #require(entered.kept)
        #expect(kept.text.contains("set p_roll = 77"))

        let recorder = Recorder()
        let restore = RestoreWorkflow(environment: rig.environment, log: .silent, events: recorder.handler)
        let result = try await restore.run(snapshot: snapshot, board: rig.board("f405-btfl"), askBeforeBootloader: false,
                                           knownIdentity: kept.identity, keepSettings: kept, prompt: recorder.prompt)
        #expect(result.matchesSnapshot)
        #expect(result.rejectedSettings.isEmpty)
        #expect(recorder.finished(.applySettings))
        // The kept settings were sent to the CLI again after the firmware was written.
        #expect(rig.hub.settingsExtra(of: "f405-btfl").filter { $0 == "set p_roll = 77" }.count == 2)
    }

    @Test func firmwareOnlyRestoreRefusesOtherFirmwareType() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("f405-btfl")
        let snapshot = try await rig.fullSnapshot("f405-btfl")
        rig.hub.reboot("f405-btfl", to: .bootloader)
        try await rig.waitForMode("f405-btfl", .bootloader)
        let inav = FirmwareIdentity(variant: .inav, version: "9.1.0", targetName: "SPEEDYBEEF405V4")
        let restore = RestoreWorkflow(environment: rig.environment, log: .silent, events: { _ in })
        await #expect {
            try await restore.run(snapshot: snapshot, board: rig.board("f405-btfl"), askBeforeBootloader: false,
                                  knownIdentity: inav, keepSettings: KeptSettings(text: "set a = 1", identity: inav), prompt: { _ in true })
        } throws: { ($0 as? FCError)?.kind == .incompatible }
    }

    @Test func firmwareRestoreMakesSafetyBackupFirst() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        let profile = rig.plug("f405-btfl")
        let snapshot = try await rig.fullSnapshot("f405-btfl")
        // Flash something else, then restore with a safety backup.
        var other = rig.hub.flash(of: "f405-btfl")!
        other[200_000] ^= 0xFF
        rig.hub.writeFlash("f405-btfl", data: other)
        try await rig.waitForMode("f405-btfl", .firmware)
        rig.hub.reboot("f405-btfl", to: .bootloader)
        try await rig.waitForMode("f405-btfl", .bootloader)

        let recorder = Recorder()
        let restore = RestoreWorkflow(environment: rig.environment, log: .silent, events: recorder.handler)
        _ = try await restore.run(snapshot: snapshot, board: rig.board("f405-btfl"), askBeforeBootloader: false,
                                  knownIdentity: profile.identity, safety: { [store = rig.store] in SafetyBackupOptions(store: store) },
                                  prompt: recorder.prompt)
        #expect(recorder.finished(.safetyBackup))
        let auto = try await rig.store.loadAll().filter { $0.group == "Auto" }
        #expect(auto.count == 1)
        // The safety backup holds what was on the board before: the "other" image.
        #expect(try Data(contentsOf: try #require(auto.first?.imageURL)) == other)
        #expect(auto.first?.sidecar.label == "before restore")
    }

    @Test func settingsRestoreMakesSafetyBackupFirst() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("f405-btfl")
        rig.hub.addSetting("set p_roll = 77", to: "f405-btfl")
        let workflow = SettingsRestoreWorkflow(environment: rig.environment, log: .silent, events: { _ in })
        _ = try await workflow.run(diff: "set p_pitch = 60\n", sidecar: sampleSidecar(kind: .settingsOnly), port: rig.port("f405-btfl"),
                                   safety: { [store = rig.store] in SafetyBackupOptions(store: store) }, prompt: { _ in true })
        let auto = try await rig.store.loadAll().filter { $0.group == "Auto" }
        #expect(auto.count == 1)
        #expect(auto.first?.sidecar.kind == .settingsOnly)
        #expect(try String(contentsOf: try #require(auto.first).diffURL, encoding: .utf8).contains("set p_roll = 77"))
    }

    @Test func restoreToDifferentFamilyIsBlockedBeforeReboot() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("h743-btfl2026")
        let snapshot = try await rig.fullSnapshot("h743-btfl2026")
        _ = rig.plug("f405-btfl")
        let restore = RestoreWorkflow(environment: rig.environment, log: .silent, events: { _ in })
        await #expect { try await restore.run(snapshot: snapshot, board: rig.board("f405-btfl"), askBeforeBootloader: false, prompt: { _ in true }) }
            throws: { ($0 as? FCError)?.kind == .incompatible }
        #expect(rig.hub.mode(of: "f405-btfl") == .firmware)
    }

    @Test func declinedConfirmationLeavesBoardRunning() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("at32-inav9")
        let snapshot = try await rig.fullSnapshot("at32-inav9")
        let restore = RestoreWorkflow(environment: rig.environment, log: .silent, events: { _ in })
        await #expect(throws: FCError.cancelled) {
            try await restore.run(snapshot: snapshot, board: rig.board("at32-inav9"), askBeforeBootloader: false, prompt: { p in
                if case .confirmRestore = p { return false }
                return true
            })
        }
        try await rig.waitForMode("at32-inav9", .firmware)
    }

    @Test func damagedImageIsRejected() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("f405-btfl")
        let snapshot = try await rig.fullSnapshot("f405-btfl")
        let handle = try FileHandle(forWritingTo: try #require(snapshot.imageURL))
        try handle.seek(toOffset: 10)
        try handle.write(contentsOf: Data([0x00, 0x01]))
        try handle.close()
        let restore = RestoreWorkflow(environment: rig.environment, log: .silent, events: { _ in })
        await #expect { try await restore.run(snapshot: snapshot, board: rig.board("f405-btfl"), askBeforeBootloader: false, prompt: { _ in true }) }
            throws: { ($0 as? FCError)?.kind == .checksumMismatch }
    }

    @Test func settingsRestoreReportsRejectedLines() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("f405-btfl")
        let recorder = Recorder()
        let workflow = SettingsRestoreWorkflow(environment: rig.environment, log: .silent, events: recorder.handler)
        let diff = "# diff all\nset p_pitch = 60\nset bogus_setting = 1\nsave\n"
        let errors = try await workflow.run(diff: diff, sidecar: sampleSidecar(kind: .settingsOnly), port: rig.port("f405-btfl"),
                                            prompt: recorder.prompt)
        #expect(errors.count == 1)
        #expect(errors.first?.contains("bogus") == true)
        #expect(rig.hub.settingsExtra(of: "f405-btfl") == ["set p_pitch = 60"])
        #expect(recorder.finished(.applySettings))
    }

    @Test func manualEnterAndExitDFU() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        _ = rig.plug("apm32-btfl")
        let control = BootloaderControl(environment: rig.environment, log: .silent, events: { _ in })
        let device = try await control.enter(port: rig.port("apm32-btfl"))
        #expect(device.usbID == USBID(0x314B, 0x0106))
        #expect(rig.hub.mode(of: "apm32-btfl") == .bootloader)
        let identity = try await control.exit(device: device)
        #expect(identity?.variant == .betaflight)
        #expect(rig.hub.mode(of: "apm32-btfl") == .firmware)
    }

    @Test func manualEntryGuideWhenSoftwareEntryFails() async throws {
        let rig = try Rig()
        defer { rig.cleanup() }
        var profile = rig.profile("f405-btfl")
        profile.ignoresBootloaderRequest = true
        rig.hub.plug(profile)
        let recorder = Recorder()
        let control = BootloaderControl(environment: rig.environment, log: .silent, events: recorder.handler)
        let port = rig.port("f405-btfl")
        let task = Task { try await control.enter(port: port) }
        // Wait until the app asks for manual entry, then "hold BOOT and replug".
        for _ in 0..<200 where !recorder.askedForManualEntry {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(recorder.askedForManualEntry)
        rig.hub.reboot("f405-btfl", to: .bootloader)
        let device = try await task.value
        #expect(device.usbID == USBID(0x0483, 0xDF11))
    }
}
