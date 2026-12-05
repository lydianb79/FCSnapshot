import Foundation
import Synchronization
import Testing
@testable import FCKit

/// A fake STM32 ROM bootloader: DfuSe state machine over a small flash with real erase/program rules.
final class FakeDfuDevice: DfuTransport, Sendable {
    struct State {
        var flash: [UInt8]
        var pointer: UInt32 = 0
        var dfuState: DfuSeDevice.State = .idle
        var status: UInt8 = 0
        var erased: [UInt32] = []
        var left = false
        var readProtected = false
        var busyPolls = 0
    }
    let base: UInt32 = 0x0800_0000
    let pageSize: Int
    let transfer: Int
    let state: Mutex<State>

    init(size: Int, pageSize: Int, transfer: Int = 256, readProtected: Bool = false) {
        self.pageSize = pageSize
        self.transfer = transfer
        var flash = [UInt8](repeating: 0xFF, count: size)
        for i in 0..<size { flash[i] = UInt8(truncatingIfNeeded: i &* 7) }
        state = Mutex(State(flash: flash, readProtected: readProtected))
    }

    func controlOut(request: UInt8, value: UInt16, data: Data) throws {
        try state.withLock { s in
            switch request {
            case 1:  // DNLOAD
                if value == 0 {
                    let bytes = [UInt8](data)
                    let address = bytes.count >= 5 ? UInt32(bytes[1]) | UInt32(bytes[2]) << 8 | UInt32(bytes[3]) << 16 | UInt32(bytes[4]) << 24 : 0
                    if bytes.first == 0x21 { s.pointer = address }
                    if bytes.first == 0x41 {
                        let offset = Int(address - base)
                        guard offset % pageSize == 0 else { s.dfuState = .error; s.status = 0x08; return }
                        for i in offset..<min(offset + pageSize, s.flash.count) { s.flash[i] = 0xFF }
                        s.erased.append(address)
                    }
                } else if data.isEmpty {
                    s.left = true  // leave request
                } else {
                    let offset = Int(s.pointer - base) + (Int(value) - 2) * transfer
                    for (i, byte) in data.enumerated() {
                        guard s.flash[offset + i] == 0xFF else { s.dfuState = .error; s.status = 0x05; return }  // not erased
                        s.flash[offset + i] = byte
                    }
                }
                if s.dfuState != .error { s.dfuState = .downloadBusy; s.busyPolls = 1 }
            case 4: s.dfuState = .idle; s.status = 0       // CLRSTATUS
            case 6: if s.dfuState != .error { s.dfuState = .idle }  // ABORT
            default: throw FCError(.toolFailed, title: "stall", message: "unsupported request \(request)")
            }
        }
    }

    func controlIn(request: UInt8, value: UInt16, length: Int) throws -> Data {
        try state.withLock { s in
            switch request {
            case 3:  // GETSTATUS
                if s.dfuState == .downloadBusy {
                    if s.busyPolls > 0 { s.busyPolls -= 1 } else { s.dfuState = .downloadIdle }
                }
                return Data([s.status, 1, 0, 0, s.dfuState.rawValue, 0])
            case 2:  // UPLOAD
                if s.readProtected { s.dfuState = .error; s.status = 0x01; throw FCError(.toolFailed, title: "stall", message: "protected") }
                let offset = Int(s.pointer - base) + (Int(value) - 2) * transfer
                let end = min(offset + length, s.flash.count)
                s.dfuState = .uploadIdle
                return Data(s.flash[offset..<end])
            default: throw FCError(.toolFailed, title: "stall", message: "unsupported request \(request)")
            }
        }
    }
}

@Suite("Built-in DfuSe protocol")
struct DfuSeTests {
    @Test func readsTheWholeFlash() throws {
        let fake = FakeDfuDevice(size: 4096, pageSize: 1024)
        let dfu = DfuSeDevice(transport: fake, transferSize: 256)
        var lastProgress = 0.0
        let data = try dfu.upload(from: 0x0800_0000, size: 4096) { lastProgress = $0 }
        #expect(data == Data(fake.state.withLock { $0.flash }))
        #expect(lastProgress == 1)
    }

    @Test func erasesThenWritesAndReadsBack() throws {
        let fake = FakeDfuDevice(size: 4096, pageSize: 1024)
        let dfu = DfuSeDevice(transport: fake, transferSize: 256)
        let image = Data((0..<4096).map { UInt8(truncatingIfNeeded: 255 - $0) })
        let pages: [UInt32] = [0x0800_0000, 0x0800_0400, 0x0800_0800, 0x0800_0C00]
        try dfu.download(image, to: 0x0800_0000, erasePages: pages) { _ in }
        #expect(fake.state.withLock { $0.erased } == pages)
        #expect(try dfu.upload(from: 0x0800_0000, size: 4096) { _ in } == image)
    }

    @Test func writingWithoutEraseFailsCleanly() throws {
        let fake = FakeDfuDevice(size: 2048, pageSize: 1024)
        let dfu = DfuSeDevice(transport: fake, transferSize: 256)
        #expect(throws: FCError.self) {
            try dfu.download(Data(repeating: 0, count: 256), to: 0x0800_0000, erasePages: []) { _ in }
        }
        // The error state is cleared, so the device is usable again.
        try dfu.prepare()
    }

    @Test func readProtectionIsReported() {
        let fake = FakeDfuDevice(size: 2048, pageSize: 1024, readProtected: true)
        let dfu = DfuSeDevice(transport: fake, transferSize: 256)
        #expect(throws: FCError.self) { _ = try dfu.upload(from: 0x0800_0000, size: 2048) { _ in } }
    }

    @Test func leaveSendsZeroLengthDownload() throws {
        let fake = FakeDfuDevice(size: 2048, pageSize: 1024)
        try DfuSeDevice(transport: fake, transferSize: 256).leave(startAddress: 0x0800_0000)
        #expect(fake.state.withLock { $0.left })
    }

    @Test func parsesDfuInterfaceFromConfigurationDescriptor() {
        let config: [UInt8] = [
            9, 2, 45, 0, 1, 1, 0, 0xC0, 50,               // configuration
            9, 4, 0, 0, 0, 0xFE, 1, 2, 4,                  // interface 0 alt 0, DFU, string 4
            9, 4, 0, 1, 0, 0xFE, 1, 2, 5,                  // alt 1, string 5
            9, 4, 0, 2, 0, 0xFE, 1, 2, 6,                  // alt 2, string 6
            9, 0x21, 0x0B, 0xFF, 0, 0x00, 0x08, 0x1A, 0x01 // functional: wTransferSize 2048
        ]
        let info = DfuInterfaceInfo.parse(configuration: config)
        #expect(info?.interfaceNumber == 0)
        #expect(info?.alternateSettings.map(\.alt) == [0, 1, 2])
        #expect(info?.alternateSettings.map(\.nameIndex) == [4, 5, 6])
        #expect(info?.transferSize == 2048)
    }

    @Test func pagesToEraseFollowTheLayout() {
        let target = BootloaderTarget(backend: .dfuUtil, usbID: USBID(0x0483, 0xDF11), regionName: "Internal Flash",
                                      memoryLayout: "@Internal Flash  /0x08000000/04*016Kg,01*064Kg,07*128Kg", altSetting: 0,
                                      startAddress: 0x0800_0000, size: 1024 * 1024)
        let pages = NativeDfuBackend.pagesToErase(target: target, length: 100 * 1024)
        // 4×16K + 64K covers 128K, so a 100K image needs the four 16K sectors and the 64K sector.
        #expect(pages == [0x0800_0000, 0x0800_4000, 0x0800_8000, 0x0800_C000, 0x0801_0000])
        #expect(NativeDfuBackend.pagesToErase(target: target, length: 1024 * 1024).count == 12)
    }
}
