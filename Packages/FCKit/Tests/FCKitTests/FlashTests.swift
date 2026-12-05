import Foundation
import Testing
@testable import FCKit

@Suite("DFU memory layout parsing")
struct DfuLayoutTests {
    static let sizes: [(String, Int)] = [
        ("@Internal Flash  /0x08000000/04*016Kg,01*064Kg,07*128Kg", 1_048_576),   // F405
        ("@Internal Flash  /0x08000000/04*016Kg,01*064Kg,03*128Kg", 524_288),    // F411
        ("@Internal Flash  /0x08000000/04*016Kg,01*64Kg,03*128Kg", 524_288),     // F722
        ("@Internal Flash  /0x08000000/04*032Kg,01*128Kg,03*256Kg", 1_048_576),  // F745
        ("@Internal Flash  /0x08000000/04*032Kg,01*128Kg,07*256Kg", 2_097_152),  // F765
        ("@Internal Flash   /0x08000000/16*128Kg", 2_097_152),                   // H743
        ("@Internal Flash   /0x08000000/08*04Ka,1000*04Kg", 4_128_768),          // AT32F437
        ("@External Flash /0x90000000/998*128Kg,1*128Kg,4*128Kg,21*128Ka", 134_217_728), // SP Racing EXST
    ]

    @Test(arguments: sizes)
    func parsesSize(descriptor: String, size: Int) throws {
        let regions = try DfuMemoryLayout.parse(descriptor)
        #expect(regions.count == 1)
        #expect(regions[0].totalSize == size)
        #expect(regions[0].isWritable)
    }

    @Test func parsesNameAndAddress() throws {
        let region = try #require(try DfuMemoryLayout.parse("@Internal Flash  /0x08000000/04*016Kg,01*064Kg,07*128Kg").first)
        #expect(region.name == "Internal Flash")
        #expect(region.startAddress == 0x0800_0000)
        #expect(region.runs.map(\.count) == [4, 1, 7])
        #expect(region.runs.map(\.sectorSize) == [16384, 65536, 131072])
        #expect(region.isReadable)
    }

    @Test func attributeBits() throws {
        let runs = try DfuMemoryLayout.parse("@X /0x0/1*1Ka,1*1Kb,1*1Kd,1*1Kg").first!.runs
        #expect(runs.map(\.isReadable) == [true, false, false, true])
        #expect(runs.map(\.isErasable) == [false, true, false, true])
        #expect(runs.map(\.isWritable) == [false, false, true, true])
    }

    @Test func spaceUnitAndOptionBytes() throws {
        let region = try #require(try DfuMemoryLayout.parse("@Option Bytes  /0x1FFFC000/01*016 e").first)
        #expect(region.totalSize == 16)
        #expect(!region.isFlash)
    }

    @Test func multipleSegmentsUnderOneName() throws {
        let regions = try DfuMemoryLayout.parse("@Option Bytes   /0x1FFF7800/01*048 e/0x1FFFF800/01*048 e")
        #expect(regions.map(\.startAddress) == [0x1FFF_7800, 0x1FFF_F800])
    }

    @Test func um32TwoRegionsInOneString() throws {
        let regions = try DfuMemoryLayout.parse("@Internal Flash   /0x08000000/64*8Kg  @External Flash   /0x38000000/128*4Kg")
        #expect(regions.map(\.name) == ["Internal Flash", "External Flash"])
        let selected = DfuMemoryLayout.selectFirmwareRegion(regions, preferredName: "Internal Flash")
        #expect(selected?.startAddress == 0x0800_0000)
        #expect(selected?.totalSize == 512 * 1024)
    }

    @Test func vendorQuirksAreNormalized() throws {
        #expect(DfuMemoryLayout.normalize("@External Flash /0x90000000/1001*128Kg,3*128Kg,20*128Ka")
                == "@External Flash /0x90000000/998*128Kg,1*128Kg,4*128Kg,21*128Ka")
        #expect(try DfuMemoryLayout.parse("@Option byte   /0x1FFFC000/01*4096 g").first?.name == "Option bytes")
        #expect(try DfuMemoryLayout.parse("@InternalFlash /0x08000000/512*8Kg").first?.name == "Internal Flash")
    }

    @Test(arguments: ["", "Internal Flash /0x08000000/1*1Kg", "@Internal Flash /zzz/1*1Kg", "@Internal Flash /0x08000000/4x16K"])
    func malformedThrows(descriptor: String) {
        #expect(throws: DfuLayoutError.self) { try DfuMemoryLayout.parse(descriptor) }
    }

    @Test func prefersFamilyRegion() throws {
        let regions = try DfuMemoryLayout.parse("@Internal Flash /0x08000000/16*8Kg") +
            DfuMemoryLayout.parse("@External Flash /0x90000000/64*128Kg")
        #expect(DfuMemoryLayout.selectFirmwareRegion(regions, preferredName: "External Flash")?.startAddress == 0x9000_0000)
        #expect(DfuMemoryLayout.selectFirmwareRegion(regions, preferredName: nil)?.startAddress == 0x0800_0000)
    }
}

@Suite("Tool output parsing")
struct ToolOutputTests {
    @Test func parsesDfuUtilList() {
        let output = """
        dfu-util 0.11
        Found DFU: [0483:df11] ver=2200, devnum=12, cfg=1, intf=0, path="20-1", alt=1, name="@Option Bytes  /0x1FFFC000/01*016 e", serial="3276378F3332"
        Found DFU: [0483:df11] ver=2200, devnum=12, cfg=1, intf=0, path="20-1", alt=0, name="@Internal Flash  /0x08000000/04*016Kg,01*064Kg,07*128Kg", serial="3276378F3332"
        Found Runtime: [05ac:8290] ver=0104, devnum=3, cfg=1, intf=3, path="0-1", alt=0, name="UNKNOWN", serial="UNKNOWN"
        """
        let interfaces = DfuUtilBackend.parseList(output)
        #expect(interfaces.count == 2)
        #expect(interfaces[1].alt == 0)
        #expect(interfaces[1].name.hasPrefix("@Internal Flash"))
        #expect(interfaces[1].serial == "3276378F3332")
        #expect(interfaces[1].usbID == USBID(0x0483, 0xDF11))
    }

    @Test func dfuUtilReadProtectionIsClassified() {
        let error = DfuUtilBackend.classify("Error during upload\ndfu-util: status(errTARGET)", operation: "reading the flash")
        #expect(error?.kind == .readoutProtected)
        #expect(DfuUtilBackend.classify("LIBUSB_ERROR_ACCESS", operation: "reading the flash")?.kind == .permissionDenied)
    }

    @Test func progressPercentage() {
        #expect(ProcessRunner.percentage(in: "Upload\t[=========                ]  37%       387072 bytes") == 0.37)
        #expect(ProcessRunner.percentage(in: "no progress here") == nil)
    }

    @Test func parsesPicotoolInfo() {
        let output = """
        Device Information
         type:                   RP2350
         package:                QFN80
         flash devinfo:          0x0c00
         flash size:             16384K
        """
        let info = PicotoolBackend.parseInfo(output)
        #expect(info.flashSize == 16 * 1024 * 1024)
        #expect(PicotoolBackend.mcuName(for: info) == "RP2350B")
    }

    @Test func picotoolFlashSizeFromDevinfo() {
        let info = PicotoolBackend.parseInfo(" type: RP2350\n package: QFN60\n flash devinfo: 0x0b00\n")
        #expect(info.flashSize == 8 * 1024 * 1024)
        #expect(PicotoolBackend.mcuName(for: info) == "RP2350A")
    }

    @Test func flashImageValidation() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let blank = dir.appending(path: "blank.bin")
        try Data(repeating: 0xFF, count: 4096).write(to: blank)
        #expect(throws: FCError.self) { try FlashImage.validate(blank, expectedSize: 4096) }
        let zero = dir.appending(path: "zero.bin")
        try Data(repeating: 0, count: 4096).write(to: zero)
        #expect(throws: FCError.self) { try FlashImage.validate(zero, expectedSize: 4096) }
        let good = dir.appending(path: "good.bin")
        try (Data(repeating: 0, count: 10) + Data(repeating: 0xFF, count: 4086)).write(to: good)
        try FlashImage.validate(good, expectedSize: 4096)
        #expect(throws: FCError.self) { try FlashImage.validate(good, expectedSize: 8192) }
        #expect(try FlashImage.sha256(of: good) == FlashImage.sha256(of: try Data(contentsOf: good)))
    }
}

@Suite("Support matrix and backend selection")
struct SupportMatrixTests {
    let matrix = SupportMatrix.shared

    @Test func loadsAllRequiredFamilies() {
        let ids = Set(matrix.families.map(\.id))
        for required in ["stm32f4", "stm32f7", "stm32h7", "stm32h7-exst", "stm32g4", "at32f43x", "apm32f4", "rp2350", "esp32"] {
            #expect(ids.contains(required), "missing \(required)")
        }
        for family in matrix.families {
            #expect(!family.bootloader.usbIDs.isEmpty, "\(family.id) has no bootloader USB ID")
        }
    }

    static let mcus: [(String, String)] = [
        ("STM32F405", "stm32f4"), ("STM32F411", "stm32f4"), ("STM32F7X2", "stm32f7"), ("STM32F745", "stm32f7"),
        ("STM32H743", "stm32h7"), ("STM32H750", "stm32h7-exst"), ("STM32G47X", "stm32g4"), ("AT32F435M", "at32f43x"),
        ("APM32F405", "apm32f4"), ("RP2350B", "rp2350"), ("STM32N657", "stm32n6"), ("ESP32S3", "esp32"),
    ]

    @Test(arguments: mcus)
    func familyForMCU(mcu: String, family: String) {
        #expect(matrix.family(forMCU: mcu)?.id == family)
    }

    @Test func unknownMCU() {
        #expect(matrix.family(forMCU: "Z80") == nil)
        #expect(matrix.family(forMCU: nil) == nil)
    }

    static let backends: [(String, BackendKind)] = [
        ("0483:df11", .dfuUtil), ("2e3c:df11", .dfuUtil), ("314b:0106", .dfuUtil), ("2e8a:000f", .picotool),
        ("28e9:0189", .dfuUtil), ("396a:df00", .dfuUtil),
    ]

    @Test(arguments: backends)
    func backendForBootloader(id: String, kind: BackendKind) {
        #expect(matrix.backend(forBootloader: USBID(string: id)!) == kind)
    }

    @Test func settingsOnlyFamilies() {
        for id in ["stm32n6", "ch32", "esp32"] {
            #expect(matrix.family(id: id)?.supportsFullSnapshot == false)
            #expect(matrix.family(id: id)?.settingsOnlyReason != nil)
        }
        #expect(matrix.family(id: "stm32f4")?.supportsFullSnapshot == true)
    }

    @Test func exstDetectedFromFlashBootloaderFlag() {
        let identity = FirmwareIdentity(variant: .betaflight, version: "4.5.2", targetName: "STM32H750", hasFlashBootloader: true)
        #expect(matrix.family(for: identity)?.id == "stm32h7-exst")
    }

    @Test func inavFamilyIsUnknownUntilBootloader() throws {
        let identity = FirmwareIdentity(variant: .inav, version: "7.1.2", targetName: "MATEKF405")
        #expect(matrix.family(for: identity) == nil)
        let region = try DfuMemoryLayout.parse("@Internal Flash  /0x08000000/04*016Kg,01*064Kg,07*128Kg").first
        let inferred = matrix.inferFamily(bootloader: USBID(0x0483, 0xDF11), region: region)
        #expect(inferred?.family.id == "stm32f4")
        #expect(inferred?.mcu == "STM32F405/F407")
        #expect(matrix.inferFamily(bootloader: USBID(0x2E3C, 0xDF11), region: nil)?.family.id == "at32f43x")
    }

    @Test func classifierFindsBothModes() {
        let fcUSB = USBDeviceInfo(id: "loc:1", usbID: USBID(0x0483, 0x5740))
        let dfu = USBDeviceInfo(id: "loc:2", usbID: USBID(0x0483, 0xDF11))
        let mouse = USBDeviceInfo(id: "loc:3", usbID: USBID(0x046D, 0xC077))
        let snapshot = DeviceSnapshot(usbDevices: [fcUSB, dfu, mouse],
                                      serialPorts: [SerialPortInfo(path: "/dev/cu.usbmodem1", usb: fcUSB),
                                                    SerialPortInfo(path: "/dev/cu.Bluetooth-Incoming-Port", usb: nil)])
        let boards = DeviceClassifier.boards(in: snapshot)
        #expect(boards.count == 2)
        #expect(boards.contains { if case .firmware(let p, _) = $0 { p.path == "/dev/cu.usbmodem1" } else { false } })
        #expect(boards.contains { if case .bootloader(let d, let kind, _) = $0 { d.id == "loc:2" && kind == .dfuUtil } else { false } })
    }

    @Test func usbIDCoding() throws {
        let id = try #require(USBID(string: "2e8a:000f"))
        #expect(id.description == "2e8a:000f")
        let json = try JSONEncoder().encode([id])
        #expect(String(decoding: json, as: UTF8.self) == "[\"2e8a:000f\"]")
        #expect(try JSONDecoder().decode([USBID].self, from: json) == [id])
    }
}
