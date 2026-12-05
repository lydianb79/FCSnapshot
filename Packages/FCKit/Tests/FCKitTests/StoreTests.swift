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
