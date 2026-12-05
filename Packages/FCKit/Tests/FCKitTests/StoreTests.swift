import Foundation
import Testing
@testable import FCKit

let utc = TimeZone(identifier: "UTC")!

func makeDate(_ text: String) -> Date {
    ISO8601DateFormatter().date(from: text)!
}

func sampleSidecar(kind: SnapshotKind = .full, label: String = "before-filter-test", board: String = "SPEEDYBEEF405V4",
                   family: String = "stm32f4", size: Int = 1024 * 1024) -> SnapshotSidecar {
    let identity = FirmwareIdentity(variant: .betaflight, version: "4.5.1", apiVersion: "1.46", boardIdentifier: "S405",
                                    targetName: "STM32F405", boardName: board, buildDate: "Dec  5 2026", buildTime: "20:58:00",
                                    gitHash: "a1b2c3d", mcuName: "STM32F405")
    let layout = "@Internal Flash  /0x08000000/04*016Kg,01*064Kg,07*128Kg"
    return SnapshotSidecar(kind: kind, createdAt: makeDate("2026-12-05T20:58:00Z"), identity: identity, mcu: "STM32F405",
                           mcuFamily: family, backend: kind == .full ? .dfuUtil : nil,
                           flash: kind == .full ? FlashRecord(regionName: "Internal Flash", startAddress: 0x0800_0000, size: size) : nil,
                           bootloader: BootloaderRecord(usbID: USBID(0x0483, 0xDF11), memoryLayout: layout, altSetting: 0),
                           sha256: kind == .full ? String(repeating: "a", count: 64) : nil, label: label, notes: "n")
}

@Suite("Snapshot file naming")
struct NamingTests {
    @Test func matchesSpecExample() {
        let name = SnapshotNaming.baseName(date: makeDate("2026-12-05T20:58:00Z"), variant: .betaflight, version: "4.5.1",
                                           board: "SPEEDYBEEF405V4", label: "before-filter-test", timeZone: utc)
        #expect(name == "2026-12-05_2058_BTFL_4.5.1_SPEEDYBEEF405V4_before-filter-test")
        #expect(SnapshotNaming.fileName(name, .image) == name + ".bin")
        #expect(SnapshotNaming.fileName(name, .diff) == name + ".diff.txt")
        #expect(SnapshotNaming.fileName(name, .dump) == name + ".dump.txt")
        #expect(SnapshotNaming.fileName(name, .sidecar) == name + ".json")
    }

    @Test func noLabel() {
        let name = SnapshotNaming.baseName(date: makeDate("2026-01-02T03:04:00Z"), variant: .inav, version: "7.1.2",
                                           board: "matekf411", label: "  ", timeZone: utc)
        #expect(name == "2026-01-02_0304_INAV_7.1.2_MATEKF411")
    }

    static let labels: [(String, String)] = [
        ("before filter test", "before-filter-test"),
        ("Rates/PIDs: v2!", "Rates-PIDs-v2"),
        ("Ünïcödé label", "Unicode-label"),
        ("with_underscore", "with-underscore"),
        ("../../etc", "etc"),
        ("", ""),
    ]

    @Test(arguments: labels)
    func sanitizesLabels(input: String, expected: String) {
        #expect(SnapshotNaming.sanitize(input, fallback: "") == expected)
    }

    @Test func calendarVersionAndOddBoard() {
        let name = SnapshotNaming.baseName(date: makeDate("2026-12-05T20:58:00Z"), variant: .betaflight, version: "2026.12.1",
                                           board: "", label: "", timeZone: utc)
        #expect(name == "2026-12-05_2058_BTFL_2026.12.1_UNKNOWN")
    }
}

@Suite("Sidecar JSON")
struct SidecarTests {
    @Test func roundTrips() throws {
        let sidecar = sampleSidecar()
        let decoded = try SnapshotSidecar.decode(try sidecar.encoded())
        #expect(decoded == sidecar)
    }

    @Test func containsRequiredFields() throws {
        let json = try #require(try JSONSerialization.jsonObject(with: sampleSidecar().encoded()) as? [String: Any])
        for key in ["kind", "variant", "version", "gitHash", "buildDate", "board", "mcu", "mcuFamily", "backend", "flash",
                    "bootloader", "sha256", "label", "notes", "createdAt"] {
            #expect(json[key] != nil, "missing \(key)")
        }
        let flash = try #require(json["flash"] as? [String: Any])
        #expect(flash["startAddress"] as? String == "0x08000000")
        #expect(flash["size"] as? Int == 1024 * 1024)
        let bootloader = try #require(json["bootloader"] as? [String: Any])
        #expect(bootloader["usbID"] as? String == "0483:df11")
        #expect((bootloader["memoryLayout"] as? String)?.hasPrefix("@Internal Flash") == true)
        #expect(json["kind"] as? String == "full")
        #expect(json["variant"] as? String == "BTFL")
    }

    @Test func settingsOnlyHasNoFlash() throws {
        let json = try #require(try JSONSerialization.jsonObject(with: sampleSidecar(kind: .settingsOnly).encoded()) as? [String: Any])
        #expect(json["kind"] as? String == "settings-only")
        #expect(json["flash"] == nil)
        #expect(json["sha256"] == nil)
    }
}

@Suite("Restore compatibility")
struct CompatibilityTests {
    func target(size: Int = 1024 * 1024, usb: USBID = USBID(0x0483, 0xDF11), backend: BackendKind = .dfuUtil,
                layout: String = "@Internal Flash  /0x08000000/04*016Kg,01*064Kg,07*128Kg") -> BootloaderTarget {
        BootloaderTarget(backend: backend, usbID: usb, regionName: "Internal Flash", memoryLayout: layout, altSetting: 0,
                         startAddress: 0x0800_0000, size: size)
    }

    func identity(board: String = "SPEEDYBEEF405V4") -> FirmwareIdentity {
        FirmwareIdentity(variant: .betaflight, version: "2026.12.1", targetName: "STM32F405", boardName: board, mcuName: "STM32F405")
    }

    let f4 = SupportMatrix.shared.family(id: "stm32f4")

    @Test func identicalBoardIsClean() {
        let report = RestoreCompatibility.evaluate(snapshot: sampleSidecar(), board: BoardState(identity: identity(), family: f4, target: target()))
        #expect(report.isClean)
    }

    @Test func differentFamilyIsBlocked() {
        let report = RestoreCompatibility.evaluate(snapshot: sampleSidecar(family: "stm32f7"),
                                                   board: BoardState(identity: identity(), family: f4, target: target()))
        #expect(report.isBlocked)
    }

    @Test func differentFlashSizeIsBlocked() {
        let report = RestoreCompatibility.evaluate(snapshot: sampleSidecar(),
                                                   board: BoardState(identity: identity(), family: f4, target: target(size: 512 * 1024)))
        #expect(report.isBlocked)
    }

    @Test func differentVendorIsBlocked() {
        let report = RestoreCompatibility.evaluate(snapshot: sampleSidecar(),
                                                   board: BoardState(identity: identity(), family: nil, target: target(usb: USBID(0x2E3C, 0xDF11))))
        #expect(report.isBlocked)
    }

    @Test func differentBackendIsBlocked() {
        let report = RestoreCompatibility.evaluate(snapshot: sampleSidecar(),
                                                   board: BoardState(identity: identity(), family: f4, target: target(backend: .picotool)))
        #expect(report.isBlocked)
    }

    @Test func differentSectorLayoutIsBlocked() {
        let report = RestoreCompatibility.evaluate(snapshot: sampleSidecar(),
                                                   board: BoardState(identity: identity(), family: f4,
                                                                     target: target(layout: "@Internal Flash  /0x08000000/08*128Kg")))
        #expect(report.isBlocked)
    }

    @Test func layoutWhitespaceDoesNotMatter() {
        let report = RestoreCompatibility.evaluate(snapshot: sampleSidecar(),
                                                   board: BoardState(identity: identity(), family: f4,
                                                                     target: target(layout: "@Internal Flash /0x08000000/04*016Kg,01*064Kg,07*128Kg")))
        #expect(report.isClean)
    }

    @Test func differentTargetNeedsOverride() {
        let report = RestoreCompatibility.evaluate(snapshot: sampleSidecar(),
                                                   board: BoardState(identity: identity(board: "MATEKF405"), family: f4, target: target()))
        #expect(!report.isBlocked)
        #expect(report.needsOverride)
    }

    @Test func bootloaderModeWithoutIdentityWarns() {
        let report = RestoreCompatibility.evaluate(snapshot: sampleSidecar(), board: BoardState(identity: nil, family: f4, target: target()))
        #expect(!report.isBlocked)
        #expect(report.needsOverride)
    }

    @Test func settingsOnlyCannotBeFlashed() {
        let report = RestoreCompatibility.evaluate(snapshot: sampleSidecar(kind: .settingsOnly),
                                                   board: BoardState(identity: identity(), family: f4, target: target()))
        #expect(report.isBlocked)
    }

    @Test func settingsRestoreChecks() {
        var inav = identity()
        inav.variant = .inav
        #expect(RestoreCompatibility.evaluateSettings(snapshot: sampleSidecar(kind: .settingsOnly), identity: inav).isBlocked)
        let other = RestoreCompatibility.evaluateSettings(snapshot: sampleSidecar(kind: .settingsOnly), identity: identity())
        #expect(!other.isBlocked)
        #expect(other.warnings.count == 1)  // version differs (4.5.1 vs 2026.12.1)
    }

    @Test func settingsGoOnlyBackOntoTheSameBoard() {
        let settings = sampleSidecar(kind: .settingsOnly)
        #expect(RestoreCompatibility.settingsRestoreProblem(snapshot: settings, identity: identity()) == nil)
        #expect(RestoreCompatibility.settingsRestoreProblem(snapshot: settings, identity: identity(board: "MATEKF405")) != nil)
        var inav = identity()
        inav.variant = .inav
        #expect(RestoreCompatibility.settingsRestoreProblem(snapshot: settings, identity: inav) != nil)
        // A full snapshot's settings text can be restored too.
        #expect(RestoreCompatibility.settingsRestoreProblem(snapshot: sampleSidecar(), identity: identity()) == nil)
        #expect(RestoreCompatibility.evaluateSettings(snapshot: settings, identity: identity(board: "MATEKF405")).isBlocked)
    }

    @Test func firmwareRestoreNeedsImageAndMatchingBootloader() {
        let stm = USBID(0x0483, 0xDF11)
        #expect(RestoreCompatibility.firmwareRestoreProblem(snapshot: sampleSidecar(), bootloader: stm, families: [f4!]) == nil)
        #expect(RestoreCompatibility.firmwareRestoreProblem(snapshot: sampleSidecar(kind: .settingsOnly), bootloader: stm, families: [f4!]) != nil)
        #expect(RestoreCompatibility.firmwareRestoreProblem(snapshot: sampleSidecar(), bootloader: USBID(0x2E3C, 0xDF11), families: []) != nil)
        let f7 = SupportMatrix.shared.family(id: "stm32f7")!
        #expect(RestoreCompatibility.firmwareRestoreProblem(snapshot: sampleSidecar(), bootloader: stm, families: [f7]) != nil)
    }

    @Test func libraryMatch() {
        #expect(RestoreCompatibility.match(snapshot: sampleSidecar(), identity: identity(), family: f4) == .sameBoard)
        if case .incompatible = RestoreCompatibility.match(snapshot: sampleSidecar(family: "stm32f7"), identity: identity(), family: f4) {} else {
            Issue.record("expected incompatible")
        }
        #expect(RestoreCompatibility.match(snapshot: sampleSidecar(), identity: nil, family: nil) == .unknown)
    }
}

@Suite("Snapshot store")
struct StoreTests {
    func makeStore() throws -> (SnapshotStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (SnapshotStore(root: dir, timeZone: utc), dir)
    }

    func draft(_ sidecar: SnapshotSidecar = sampleSidecar()) throws -> SnapshotDraft {
        let image = FileManager.default.temporaryDirectory.appending(path: "img-\(UUID().uuidString).bin")
        try Data([1, 2, 3]).write(to: image)
        return SnapshotDraft(sidecar: sidecar, imageFile: sidecar.kind == .full ? image : nil, diff: "# diff\nset a = 1\n", dump: "# dump\n")
    }

    @Test func savesOneFolderWithFourFiles() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = try await store.save(try draft())
        let base = "2026-12-05_2058_BTFL_4.5.1_SPEEDYBEEF405V4_before-filter-test"
        #expect(snapshot.folder.lastPathComponent == base)
        let files = try FileManager.default.contentsOfDirectory(atPath: snapshot.folder.path).sorted()
        #expect(files == [base + ".bin", base + ".diff.txt", base + ".dump.txt", base + ".json"])
        #expect(snapshot.imageSize == 3)
        let loaded = try await store.loadAll()
        #expect(loaded.count == 1)
        #expect(loaded.first?.sidecar == snapshot.sidecar)
    }

    @Test func settingsOnlyHasNoBin() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = try await store.save(try draft(sampleSidecar(kind: .settingsOnly)))
        #expect(!FileManager.default.fileExists(atPath: snapshot.url(.image).path))
        #expect(snapshot.imageURL == nil)
    }

    @Test func duplicateNamesGetSuffix() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try await store.save(try draft())
        let b = try await store.save(try draft())
        #expect(a.baseName != b.baseName)
        #expect(b.baseName.hasSuffix("-2"))
    }

    @Test func renameRenamesEverything() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = try await store.save(try draft())
        let renamed = try await store.rename(snapshot, label: "after tune")
        let base = "2026-12-05_2058_BTFL_4.5.1_SPEEDYBEEF405V4_after-tune"
        #expect(renamed.baseName == base)
        #expect(renamed.folder.lastPathComponent == base)
        #expect(FileManager.default.fileExists(atPath: renamed.url(.image).path))
        #expect(FileManager.default.fileExists(atPath: renamed.url(.diff).path))
        #expect(!FileManager.default.fileExists(atPath: snapshot.folder.path))
        let loaded = try await store.loadAll()
        #expect(loaded.first?.sidecar.label == "after tune")
    }

    @Test func notesAndDuplicate() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snapshot = try await store.save(try draft())
        _ = try await store.updateNotes(snapshot, notes: "great tune")
        let copy = try await store.duplicate(snapshot)
        let loaded = try await store.loadAll()
        #expect(loaded.count == 2)
        #expect(loaded.contains { $0.sidecar.notes == "great tune" })
        #expect(copy.sidecar.label.hasSuffix("copy"))
        #expect(FileManager.default.fileExists(atPath: copy.url(.image).path))
    }

    @Test func ignoresUnrelatedFilesAndReadsLooseSidecars() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("hello".utf8).write(to: dir.appending(path: "readme.txt"))
        try Data("{".utf8).write(to: dir.appending(path: "broken.json"))
        let loose = sampleSidecar(kind: .settingsOnly, label: "loose")
        try loose.encoded().write(to: dir.appending(path: "loose.json"))
        let loaded = try await store.loadAll()
        #expect(loaded.map(\.sidecar.label) == ["loose"])
    }
}

@Suite("Importing existing settings files")
struct SettingsImportTests {
    static let betaflightDiff = """
    # diff all

    # version
    # Betaflight / STM32F405 (S405) 4.5.1 Oct  1 2024 / 12:34:56 (77d01ba) MSP API: 1.46
    # config rev: 8f0b3f4

    # start the command batch
    batch start

    board_name SPEEDYBEEF405V4
    manufacturer_id SPBE

    # master
    set gyro_lpf1_static_hz = 250
    """

    static let inavDiff = """
    # diff all

    # version
    # INAV/MATEKF722SE 7.1.2 Jun  1 2024 / 12:00:00 (1a2b3c4d)
    # GCC-10.3.1 20210824 (release)

    set nav_rth_altitude = 3000
    """

    @Test func readsBetaflightDiff() {
        let parsed = SettingsFileParser.parse(Self.betaflightDiff)
        #expect(parsed.kind == .diff)
        #expect(parsed.variant == .betaflight)
        #expect(parsed.version == "4.5.1")
        #expect(parsed.targetName == "STM32F405")
        #expect(parsed.boardName == "SPEEDYBEEF405V4")
        #expect(parsed.board == "SPEEDYBEEF405V4")
        #expect(parsed.boardIdentifier == "S405")
        #expect(parsed.gitHash == "77d01ba")
        #expect(parsed.mcu == "STM32F405")
    }

    @Test func readsINAVDiff() {
        let parsed = SettingsFileParser.parse(Self.inavDiff)
        #expect(parsed.variant == .inav)
        #expect(parsed.version == "7.1.2")
        #expect(parsed.board == "MATEKF722SE")
        #expect(parsed.gitHash == "1a2b3c4d")
        #expect(parsed.mcu == nil)
    }

    @Test func readsBoardNameFromVersionComment() {
        let text = "# dump all\r\n# Betaflight / STM32F7X2 (S7X2) 4.4.3 May  1 2024 / 10:00:00 (abc1234) MSP API: 1.45\r\n# board: manufacturer_id: SPBE, board_name: SPEEDYBEEF7V3\r\nset a = 1\r\n"
        let parsed = SettingsFileParser.parse(text)
        #expect(parsed.kind == .dump)
        #expect(parsed.boardName == "SPEEDYBEEF7V3")
        #expect(!parsed.text.contains("\r"))
    }

    @Test func fileWithoutHeader() {
        let parsed = SettingsFileParser.parse("set p_pitch = 52\nset i_pitch = 88\n")
        #expect(parsed.kind == .diff)
        #expect(parsed.variant == nil)
        #expect(parsed.version == nil)
        #expect(parsed.board == nil)
        let big = (0..<500).map { "set p\($0) = 1" }.joined(separator: "\n")
        #expect(SettingsFileParser.parse(big).kind == .dump)
    }

    @Test func importStoresTheFileAndRestoresFromIt() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SnapshotStore(root: dir, timeZone: utc)

        var sidecar = sampleSidecar(kind: .settingsOnly, label: "old tune")
        sidecar.importedFrom = "my-quad.txt"
        let dumpText = "# dump all\nset a = 1\n"
        let snapshot = try await store.importSettings(text: dumpText, kind: .dump, sidecar: sidecar)

        #expect(snapshot.sidecar.settingsFile == .dump)
        #expect(snapshot.sidecar.importedFrom == "my-quad.txt")
        #expect(snapshot.settingsURL == snapshot.dumpURL)
        #expect(try String(contentsOf: snapshot.dumpURL, encoding: .utf8) == dumpText)
        #expect(try String(contentsOf: snapshot.diffURL, encoding: .utf8).contains("Not available"))
        #expect(snapshot.imageURL == nil)
        let reloaded = try await store.loadAll()
        #expect(reloaded.first?.sidecar.settingsFile == .dump)
    }
}

@Suite("User folders in the library")
struct GroupTests {
    func makeStore() throws -> (SnapshotStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-groups-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (SnapshotStore(root: dir, timeZone: utc), dir)
    }

    func draft(label: String = "x") throws -> SnapshotDraft {
        let image = FileManager.default.temporaryDirectory.appending(path: "img-\(UUID().uuidString).bin")
        try Data([1, 2, 3]).write(to: image)
        return SnapshotDraft(sidecar: sampleSidecar(label: label), imageFile: image, diff: "# diff\n", dump: "# dump\n")
    }

    @Test func createSaveAndLoad() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await store.createGroup("good")
        try await store.createGroup("empty")
        let saved = try await store.save(try draft(), group: "good")
        #expect(saved.group == "good")
        #expect(saved.folder.deletingLastPathComponent().lastPathComponent == "good")
        let unfiled = try await store.save(try draft(label: "y"))
        #expect(unfiled.group == nil)
        #expect(try await store.loadGroups() == ["empty", "good"])
        let all = try await store.loadAll()
        #expect(all.count == 2)
        #expect(all.first { $0.sidecar.label == "x" }?.group == "good")
    }

    @Test func moveBetweenFoldersAndBack() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await store.createGroup("dev")
        let snapshot = try await store.save(try draft())
        let moved = try await store.move(snapshot, to: "dev")
        #expect(moved.group == "dev")
        #expect(FileManager.default.fileExists(atPath: moved.url(.image).path))
        #expect(!FileManager.default.fileExists(atPath: snapshot.folder.path))
        let back = try await store.move(moved, to: nil)
        #expect(back.group == nil)
        #expect(try await store.loadAll().first?.group == nil)
    }

    @Test func renameAndDeleteFolderKeepSnapshots() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await store.createGroup("test")
        _ = try await store.save(try draft(), group: "test")
        let newName = try await store.renameGroup("test", to: "prod/2")
        #expect(newName == "prod-2")
        #expect(try await store.loadAll().first?.group == "prod-2")
        try await store.deleteGroup("prod-2")
        #expect(try await store.loadGroups().isEmpty)
        let all = try await store.loadAll()
        #expect(all.count == 1)
        #expect(all.first?.group == nil)
    }

    @Test func labelRenameAndDuplicateStayInFolder() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let saved = try await store.save(try draft(), group: "bad")
        let renamed = try await store.rename(saved, label: "crashy")
        #expect(renamed.group == "bad")
        #expect(renamed.folder.deletingLastPathComponent().lastPathComponent == "bad")
        let copy = try await store.duplicate(renamed)
        #expect(copy.group == "bad")
        #expect(try await store.loadAll().allSatisfy { $0.group == "bad" })
    }

    @Test func duplicateFolderNamesAreRejected() async throws {
        let (store, dir) = try makeStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await store.createGroup("good")
        await #expect(throws: FCError.self) { try await store.createGroup("good") }
        await #expect(throws: FCError.self) { try await store.createGroup("  ") }
        #expect(SnapshotStore.sanitizeGroupName(" ..hidden/x:y ") == "hidden-x-y")
    }
}

@Suite("Comparing two snapshots' settings")
struct ComparisonTests {
    static let a = """
    # diff all
    # version
    batch start
    board_name SPEEDYBEEF405V4
    feature GPS
    feature -AIRMODE
    serial 1 64 115200 57600 0 115200
    resource MOTOR 1 B06
    set gyro_lpf1_static_hz = 250
    set motor_pwm_protocol = DSHOT600

    profile 0
    set p_pitch = 52
    set d_pitch = 44

    rateprofile 1
    set roll_rc_rate = 100
    batch end
    save
    """

    static let b = """
    # diff all
    batch start
    board_name SPEEDYBEEF405V4
    feature GPS
    feature AIRMODE
    serial 1 64 115200 57600 0 230400
    resource MOTOR 1 B07
    set motor_pwm_protocol = DSHOT600
    set gyro_lpf1_static_hz = 200

    profile 0
    set p_pitch = 60
    set i_pitch = 90

    rateprofile 1
    set roll_rc_rate = 100
    save
    """

    @Test func findsChangedAddedAndRemovedSettings() {
        let changes = SettingsComparison.compare(Self.a, Self.b)
        func change(_ section: String, _ name: String) -> SettingChange? { changes.first { $0.section == section && $0.name == name } }
        #expect(change("main", "gyro_lpf1_static_hz") == SettingChange(section: "main", name: "gyro_lpf1_static_hz", a: "250", b: "200", kind: .changed))
        #expect(change("main", "feature AIRMODE")?.a == "off")
        #expect(change("main", "feature AIRMODE")?.b == "on")
        #expect(change("main", "serial 1")?.kind == .changed)
        #expect(change("main", "resource MOTOR 1")?.b == "B07")
        #expect(change("profile 0", "p_pitch")?.kind == .changed)
        #expect(change("profile 0", "d_pitch")?.kind == .onlyInA)
        #expect(change("profile 0", "i_pitch")?.kind == .onlyInB)
        // Unchanged (also when the order differs) and comment/batch lines don't show up.
        #expect(change("main", "motor_pwm_protocol") == nil)
        #expect(change("rateprofile 1", "roll_rc_rate") == nil)
        #expect(change("main", "board_name") == nil)
        #expect(changes.count == 7)
    }

    @Test func identicalTextsHaveNoDifferences() {
        #expect(SettingsComparison.compare(Self.a, Self.a).isEmpty)
    }

    @Test func textDiffMarksLines() {
        let lines = SettingsComparison.textDiff("a\nb\nc\n", "a\nc\nd\n")
        #expect(lines.map(\.kind) == [.same, .removed, .same, .added])
        #expect(lines.map(\.text) == ["a", "b", "c", "d"])
    }
}

@Suite("Editing settings into a new snapshot")
struct EditedCopyTests {
    @Test func editedCopyLeavesOriginalUntouched() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SnapshotStore(root: dir, timeZone: utc)
        let image = FileManager.default.temporaryDirectory.appending(path: "img-\(UUID().uuidString).bin")
        try Data([9, 8, 7]).write(to: image)
        let original = try await store.save(SnapshotDraft(sidecar: sampleSidecar(label: "base"), imageFile: image,
                                                          diff: "set p_pitch = 52\n", dump: "# dump\n"), group: "good")
        let originalDiff = try Data(contentsOf: original.diffURL)
        let originalJSON = try Data(contentsOf: original.sidecarURL)

        let copy = try await store.saveEditedCopy(of: original, settingsText: "set p_pitch = 60\n", label: "softer pids",
                                                  notes: "less P", date: makeDate("2026-12-06T10:00:00Z"))

        // Original unchanged.
        #expect(try Data(contentsOf: original.diffURL) == originalDiff)
        #expect(try Data(contentsOf: original.sidecarURL) == originalJSON)
        // Copy: new files, same folder, same firmware image, edited text.
        #expect(copy.id != original.id)
        #expect(copy.group == "good")
        #expect(copy.sidecar.editedFrom == original.baseName)
        #expect(copy.sidecar.label == "softer pids")
        #expect(copy.sidecar.kind == .full)
        #expect(copy.baseName.hasSuffix("_softer-pids"))
        #expect(try String(contentsOf: copy.diffURL, encoding: .utf8) == "set p_pitch = 60\n")
        #expect(try Data(contentsOf: try #require(copy.imageURL)) == Data([9, 8, 7]))
        #expect(FileManager.default.fileExists(atPath: try #require(original.imageURL).path))
        #expect(try await store.loadAll().count == 2)
    }

    @Test func editedDumpReplacesTheDump() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SnapshotStore(root: dir, timeZone: utc)
        let imported = try await store.importSettings(text: "# dump all\nset a = 1\n", kind: .dump,
                                                      sidecar: sampleSidecar(kind: .settingsOnly, label: "old"))
        let copy = try await store.saveEditedCopy(of: imported, settingsText: "# dump all\nset a = 2\n", label: "new", notes: "")
        #expect(copy.settingsURL == copy.dumpURL)
        #expect(try String(contentsOf: copy.dumpURL, encoding: .utf8).contains("set a = 2"))
        #expect(try String(contentsOf: imported.dumpURL, encoding: .utf8).contains("set a = 1"))
    }
}

@Suite("Sharing snapshots as .fcsnap files")
struct ArchiveTests {
    @Test func exportAndImportRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-archive-\(UUID().uuidString)")
        let other = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-archive2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: other) }
        let store = SnapshotStore(root: dir, timeZone: utc)
        let image = FileManager.default.temporaryDirectory.appending(path: "img-\(UUID().uuidString).bin")
        let bytes = Data([1, 2, 3, 4])
        try bytes.write(to: image)
        var sidecar = sampleSidecar(label: "share me")
        sidecar.sha256 = FlashImage.sha256(of: bytes)
        let snapshot = try await store.save(SnapshotDraft(sidecar: sidecar, imageFile: image, diff: "set a = 1\n", dump: "# dump\n"))

        let file = dir.appending(path: "shared.fcsnap")
        try await SnapshotArchive.export(snapshot, to: file)
        #expect(FileManager.default.fileExists(atPath: file.path))

        let otherStore = SnapshotStore(root: other, timeZone: utc)
        let imported = try await SnapshotArchive.importArchive(file, into: otherStore, group: "friends")
        #expect(imported.group == "friends")
        #expect(imported.sidecar == snapshot.sidecar)
        #expect(try Data(contentsOf: try #require(imported.imageURL)) == bytes)
        #expect(try String(contentsOf: imported.diffURL, encoding: .utf8) == "set a = 1\n")
        // Importing again doesn't overwrite: it gets a new name.
        let again = try await SnapshotArchive.importArchive(file, into: otherStore, group: "friends")
        #expect(again.baseName != imported.baseName)
    }

    @Test func damagedImageIsRejected() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-archive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SnapshotStore(root: dir, timeZone: utc)
        let image = FileManager.default.temporaryDirectory.appending(path: "img-\(UUID().uuidString).bin")
        try Data([1, 2, 3]).write(to: image)
        let snapshot = try await store.save(SnapshotDraft(sidecar: sampleSidecar(), imageFile: image, diff: "", dump: ""))  // sha "aaaa…" won't match
        let file = dir.appending(path: "bad.fcsnap")
        try await SnapshotArchive.export(snapshot, to: file)
        await #expect { _ = try await SnapshotArchive.importArchive(file, into: store, group: nil) }
            throws: { ($0 as? FCError)?.kind == .checksumMismatch }
    }
}

@Suite("Checking the library")
struct LibraryCheckTests {
    @Test func findsDamagedMissingAndUnreadableSnapshots() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SnapshotStore(root: dir, timeZone: utc)

        func full(_ label: String) async throws -> Snapshot {
            let image = FileManager.default.temporaryDirectory.appending(path: "img-\(UUID().uuidString).bin")
            let bytes = Data(repeating: 7, count: 16)
            try bytes.write(to: image)
            var sidecar = sampleSidecar(label: label, size: 16)
            sidecar.sha256 = FlashImage.sha256(of: bytes)
            return try await store.save(SnapshotDraft(sidecar: sidecar, imageFile: image, diff: "set a = 1\n", dump: "#\n"))
        }
        let good = try await full("good")
        let damaged = try await full("damaged")
        let missing = try await full("missing")
        _ = good
        try Data(repeating: 8, count: 16).write(to: try #require(damaged.imageURL))
        try FileManager.default.removeItem(at: try #require(missing.imageURL))
        try Data("{".utf8).write(to: dir.appending(path: "broken.json"))

        let report = try await store.check()
        #expect(report.checked == 3)
        #expect(report.issues.count == 3)
        #expect(report.issues.contains { $0.name == damaged.baseName && $0.message.contains("SHA-256") })
        #expect(report.issues.contains { $0.name == missing.baseName && $0.message.contains("missing") })
        #expect(report.issues.contains { $0.name == "broken" })
    }

    @Test func healthyLibrary() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fcsnapshot-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SnapshotStore(root: dir, timeZone: utc)
        _ = try await store.save(SnapshotDraft(sidecar: sampleSidecar(kind: .settingsOnly), imageFile: nil, diff: "x", dump: "y"))
        #expect(try await store.check().isHealthy)
    }
}
