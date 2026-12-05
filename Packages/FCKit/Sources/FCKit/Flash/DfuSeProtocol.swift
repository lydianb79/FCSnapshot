import Foundation

/// Raw access to a DFU interface's control requests. Implemented over USB by `IOUSBHostDfuTransport`
/// and by a fake bootloader in the tests.
public protocol DfuTransport: AnyObject, Sendable {
    /// Class request host → device (bmRequestType 0x21).
    func controlOut(request: UInt8, value: UInt16, data: Data) throws
    /// Class request device → host (bmRequestType 0xA1).
    func controlIn(request: UInt8, value: UInt16, length: Int) throws -> Data
}

/// DFU 1.1 + ST DfuSe extensions (UM0424 / AN3156): status polling, set address, erase, upload, download, leave.
public final class DfuSeDevice: @unchecked Sendable {
    enum Request: UInt8 { case detach = 0, download = 1, upload = 2, getStatus = 3, clearStatus = 4, getState = 5, abort = 6 }

    public enum State: UInt8 {
        case appIdle = 0, appDetach, idle, downloadSync, downloadBusy, downloadIdle, manifestSync, manifest
        case manifestWaitReset, uploadIdle, error
    }

    public struct Status: Equatable {
        public var status: UInt8
        public var pollTimeout: Int
        public var state: State
    }

    let transport: any DfuTransport
    /// wTransferSize from the DFU functional descriptor.
    public let transferSize: Int
    private let log: ActivityLog

    public init(transport: any DfuTransport, transferSize: Int, log: ActivityLog = .silent) {
        self.transport = transport
        self.transferSize = max(64, transferSize)
        self.log = log
    }

    // MARK: Basic requests

    public func getStatus() throws -> Status {
        let data = try transport.controlIn(request: Request.getStatus.rawValue, value: 0, length: 6)
        guard data.count >= 5 else { throw protocolError("short DFU_GETSTATUS reply") }
        let bytes = [UInt8](data)
        return Status(status: bytes[0], pollTimeout: Int(bytes[1]) | Int(bytes[2]) << 8 | Int(bytes[3]) << 16,
                      state: State(rawValue: bytes[4]) ?? .error)
    }

    public func clearStatus() throws {
        try transport.controlOut(request: Request.clearStatus.rawValue, value: 0, data: Data())
    }

    public func abort() throws {
        try transport.controlOut(request: Request.abort.rawValue, value: 0, data: Data())
    }

    /// Brings the device to dfuIDLE (clears an error state, aborts a pending transfer).
    public func prepare() throws {
        var status = try getStatus()
        if status.state == .error {
            try clearStatus()
            status = try getStatus()
        }
        if status.state != .idle {
            try abort()
            status = try getStatus()
        }
        guard status.state == .idle else { throw protocolError("device not idle (state \(status.state))") }
    }

    /// Polls DFU_GETSTATUS until the device has finished the last command.
    func waitUntilDone() throws {
        for _ in 0..<2000 {
            let status = try getStatus()
            switch status.state {
            case .downloadBusy, .manifest, .downloadSync:
                Thread.sleep(forTimeInterval: Double(max(status.pollTimeout, 1)) / 1000)
            case .error:
                try? clearStatus()
                throw statusError(status.status)
            default:
                return
            }
        }
        throw protocolError("the device stayed busy")
    }

    // MARK: DfuSe commands

    private func special(_ command: UInt8, address: UInt32?) throws {
        var payload = Data([command])
        if let address { withUnsafeBytes(of: address.littleEndian) { payload.append(contentsOf: $0) } }
        try transport.controlOut(request: Request.download.rawValue, value: 0, data: payload)
        try waitUntilDone()
    }

    public func setAddress(_ address: UInt32) throws { try special(0x21, address: address) }
    public func erasePage(_ address: UInt32) throws { try special(0x41, address: address) }

    /// Reads `size` bytes starting at `address`.
    public func upload(from address: UInt32, size: Int, progress: (Double) -> Void) throws -> Data {
        try prepare()
        try setAddress(address)
        try abort()  // back to dfuIDLE so the upload starts at the pointer
        var result = Data(capacity: size)
        var block: UInt16 = 2
        while result.count < size {
            let length = min(transferSize, size - result.count)
            let chunk = try transport.controlIn(request: Request.upload.rawValue, value: block, length: length)
            guard !chunk.isEmpty else { throw protocolError("upload ended early at \(result.count) bytes") }
            result.append(chunk.prefix(length))
            block &+= 1
            progress(Double(result.count) / Double(size))
        }
        try? abort()
        return result
    }

    /// Erases the pages covered by `data` (page start addresses from the memory layout), then writes it.
    public func download(_ data: Data, to address: UInt32, erasePages pages: [UInt32], progress: (Double) -> Void) throws {
        try prepare()
        let eraseWeight = pages.isEmpty ? 0.0 : 0.3
        for (index, page) in pages.enumerated() {
            try erasePage(page)
            progress(eraseWeight * Double(index + 1) / Double(pages.count))
        }
        var offset = 0
        while offset < data.count {
            let chunk = data.subdata(in: offset..<min(offset + transferSize, data.count))
            try setAddress(address + UInt32(offset))
            try transport.controlOut(request: Request.download.rawValue, value: 2, data: chunk)
            try waitUntilDone()
            offset += chunk.count
            progress(eraseWeight + (1 - eraseWeight) * Double(offset) / Double(data.count))
        }
    }

    /// Leaves DFU mode and starts the application at `address`.
    public func leave(startAddress address: UInt32) throws {
        try prepare()
        try setAddress(address)
        try transport.controlOut(request: Request.download.rawValue, value: 2, data: Data())
        _ = try? getStatus()  // the device resets here; errors are expected
    }

    // MARK: Errors

    private func protocolError(_ text: String) -> FCError {
        FCError(.toolFailed, title: "DFU error", message: "The bootloader didn't respond as expected: \(text).")
    }

    static let statusNames: [UInt8: String] = [
        0x01: "errTARGET", 0x02: "errFILE", 0x03: "errWRITE", 0x04: "errERASE", 0x05: "errCHECK_ERASED",
        0x06: "errPROG", 0x07: "errVERIFY", 0x08: "errADDRESS", 0x09: "errNOTDONE", 0x0A: "errFIRMWARE",
        0x0B: "errVENDOR", 0x0C: "errUSBR", 0x0D: "errPOR", 0x0E: "errUNKNOWN", 0x0F: "errSTALLEDPKT",
    ]

    private func statusError(_ code: UInt8) -> FCError {
        let name = Self.statusNames[code] ?? "status \(code)"
        if code == 0x01 || code == 0x0B || code == 0x0E {
            return FCError(.readoutProtected, title: "Flash is read-protected",
                           message: "The bootloader refused the request (\(name)). Read-out protection is probably enabled on this board.",
                           recovery: "FC Snapshot will save a settings-only snapshot instead.")
        }
        return FCError(.toolFailed, title: "DFU error", message: "The bootloader reported \(name).")
    }
}

/// What the configuration descriptor says about a DFU interface.
public struct DfuInterfaceInfo: Sendable, Equatable {
    public var interfaceNumber: UInt8
    /// Alternate setting → string descriptor index of its name (the memory layout).
    public var alternateSettings: [(alt: UInt8, nameIndex: UInt8)]
    public var transferSize: Int

    public static func == (lhs: DfuInterfaceInfo, rhs: DfuInterfaceInfo) -> Bool {
        lhs.interfaceNumber == rhs.interfaceNumber && lhs.transferSize == rhs.transferSize
            && lhs.alternateSettings.map(\.alt) == rhs.alternateSettings.map(\.alt)
            && lhs.alternateSettings.map(\.nameIndex) == rhs.alternateSettings.map(\.nameIndex)
    }

    /// Finds the DFU interface (class 0xFE, subclass 0x01) in raw configuration descriptor bytes.
    public static func parse(configuration bytes: [UInt8]) -> DfuInterfaceInfo? {
        var info: DfuInterfaceInfo?
        var index = 0
        var inDFU = false
        while index + 2 <= bytes.count {
            let length = Int(bytes[index])
            guard length >= 2, index + length <= bytes.count else { break }
            let type = bytes[index + 1]
            if type == 0x04, length >= 9 {  // interface
                let number = bytes[index + 2], alt = bytes[index + 3]
                let cls = bytes[index + 5], subclass = bytes[index + 6], name = bytes[index + 8]
                inDFU = cls == 0xFE && subclass == 0x01
                if inDFU {
                    if info == nil { info = DfuInterfaceInfo(interfaceNumber: number, alternateSettings: [], transferSize: 1024) }
                    if info?.interfaceNumber == number { info?.alternateSettings.append((alt, name)) }
                }
            } else if type == 0x21, length >= 7, inDFU {  // DFU functional descriptor
                info?.transferSize = Int(bytes[index + 5]) | Int(bytes[index + 6]) << 8
            }
            index += length
        }
        return info
    }
}
