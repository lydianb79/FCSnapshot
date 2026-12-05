import Foundation
import IOKit
import IOUSBHost

/// DfuSe over USB with Apple's IOUSBHost framework — no dfu-util needed.
/// Experimental: it follows the same protocol as dfu-util but hasn't been verified on every bootloader yet.
public struct NativeDfuBackend: FlashBackend {
    public let log: ActivityLog
    public init(log: ActivityLog = .silent) { self.log = log }

    /// Same protocol family as dfu-util, so snapshots stay interchangeable.
    public var kind: BackendKind { .dfuUtil }

    public func detect(device: USBDeviceInfo, family: MCUFamily?) async throws -> BootloaderTarget {
        try await Task.detached {
            let connection = try IOUSBHostDfuTransport.open(usbID: device.usbID, serial: device.serialNumber, log: log)
            defer { connection.close() }
            var candidates: [(alt: UInt8, region: DfuMemoryRegion, layout: String)] = []
            for (alt, nameIndex) in connection.info.alternateSettings {
                guard let name = connection.string(nameIndex), let regions = try? DfuMemoryLayout.parse(name) else { continue }
                candidates += regions.map { (alt, $0, DfuMemoryLayout.normalize(name)) }
            }
            guard let region = DfuMemoryLayout.selectFirmwareRegion(candidates.map(\.region), preferredName: family?.dfuRegion),
                  let chosen = candidates.first(where: { $0.region == region }) else {
                throw FCError(.unsupported, title: "No flash region found", message: "The bootloader doesn't report a writable flash region.")
            }
            log(.bootloader, "Built-in DFU: \(device.usbID) alt \(chosen.alt): \(region.name) at \(String(format: "0x%08X", region.startAddress)), \(region.totalSize) bytes, transfer size \(connection.info.transferSize)")
            return BootloaderTarget(backend: .dfuUtil, usbID: device.usbID, deviceSerial: device.serialNumber,
                                    regionName: region.name, memoryLayout: chosen.layout, altSetting: Int(chosen.alt),
                                    startAddress: region.startAddress, size: region.totalSize)
        }.value
    }

    private func withDevice<T: Sendable>(_ target: BootloaderTarget, _ body: @escaping @Sendable (DfuSeDevice) throws -> T) async throws -> T {
        try await Task.detached {
            let connection = try IOUSBHostDfuTransport.open(usbID: target.usbID, serial: target.deviceSerial, log: log)
            defer { connection.close() }
            try connection.selectAlternateSetting(UInt8(target.altSetting ?? 0))
            return try body(DfuSeDevice(transport: connection, transferSize: connection.info.transferSize, log: log))
        }.value
    }

    public func readFlash(_ target: BootloaderTarget, to url: URL, progress: @escaping ProgressHandler) async throws {
        let data = try await withDevice(target) { dfu in
            try dfu.upload(from: target.startAddress, size: target.size, progress: progress)
        }
        try data.write(to: url)
        progress(1)
    }

    public func writeFlash(_ target: BootloaderTarget, from url: URL, progress: @escaping ProgressHandler) async throws {
        let data = try Data(contentsOf: url)
        guard data.count <= target.size else {
            throw FCError(.toolFailed, title: "Image too large", message: "The image doesn't fit the flash region.")
        }
        let pages = Self.pagesToErase(target: target, length: data.count)
        try await withDevice(target) { dfu in
            try dfu.download(data, to: target.startAddress, erasePages: pages, progress: progress)
        }
        progress(1)
    }

    public func exitBootloader(_ target: BootloaderTarget) async throws {
        try await withDevice(target) { dfu in try dfu.leave(startAddress: target.startAddress) }
    }

    /// Start addresses of the erasable sectors the image overlaps, from the device's memory layout.
    static func pagesToErase(target: BootloaderTarget, length: Int) -> [UInt32] {
        guard let region = target.region else { return [] }
        var pages: [UInt32] = []
        var address = region.startAddress
        let end = region.startAddress + UInt32(length)
        for run in region.runs {
            for _ in 0..<run.count {
                if address < end && run.isErasable { pages.append(address) }
                address += UInt32(run.sectorSize)
            }
        }
        return pages
    }
}

/// A DFU interface opened with IOUSBHost.
final class IOUSBHostDfuTransport: DfuTransport, @unchecked Sendable {
    let device: IOUSBHostDevice
    var interface: IOUSBHostInterface?
    let info: DfuInterfaceInfo
    private let log: ActivityLog

    private init(device: IOUSBHostDevice, info: DfuInterfaceInfo, log: ActivityLog) {
        self.device = device
        self.info = info
        self.log = log
    }

    /// Finds the bootloader by USB ID (and serial number, if known) and opens it.
    static func open(usbID: USBID, serial: String?, log: ActivityLog) throws -> IOUSBHostDfuTransport {
        guard let service = findDevice(usbID: usbID, serial: serial) else {
            throw FCError(.bootloaderNotFound, title: "Bootloader not found", message: "No DFU device with ID \(usbID) is connected.")
        }
        defer { IOObjectRelease(service) }
        let device: IOUSBHostDevice
        do {
            device = try IOUSBHostDevice(__ioService: service, options: [], queue: nil, interestHandler: nil)
        } catch {
            throw FCError(.permissionDenied, title: "Can't open the bootloader",
                          message: "macOS or another app is using the DFU device (\(error.localizedDescription)).",
                          recovery: "Close other flashing tools (Configurator, STM32CubeProgrammer, dfu-util) and try again.")
        }
        let config = try device.configurationDescriptor(with: 0)
        let total = Int(UInt16(littleEndian: config.pointee.wTotalLength))
        let bytes = [UInt8](UnsafeRawBufferPointer(start: UnsafeRawPointer(config), count: total))
        guard let info = DfuInterfaceInfo.parse(configuration: bytes) else {
            device.destroy()
            throw FCError(.unsupported, title: "Not a DFU device", message: "The device \(usbID) has no DFU interface.")
        }
        return IOUSBHostDfuTransport(device: device, info: info, log: log)
    }

    static func findDevice(usbID: USBID, serial: String?) -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var fallback: io_service_t?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard (property("idVendor") as? NSNumber)?.uint16Value == usbID.vendor,
                  (property("idProduct") as? NSNumber)?.uint16Value == usbID.product else {
                IOObjectRelease(entry)
                continue
            }
            if let serial, (property("USB Serial Number") as? String) == serial {
                if let fallback { IOObjectRelease(fallback) }
                return entry
            }
            if fallback == nil { fallback = entry } else { IOObjectRelease(entry) }
        }
        return fallback
    }

    func string(_ index: UInt8) -> String? {
        guard index != 0 else { return nil }
        return (try? device.__string(with: Int(index), languageID: 0x0409)).map { String($0) }
    }

    /// Opens the DFU interface (configuring the device first if needed) and selects the alternate setting.
    func selectAlternateSetting(_ alt: UInt8) throws {
        if interface == nil {
            if findInterfaceService() == nil {
                try? device.__configure(withValue: 1, matchInterfaces: false)
            }
            for _ in 0..<20 {
                if let service = findInterfaceService() {
                    defer { IOObjectRelease(service) }
                    interface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil)
                    break
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        guard let interface else {
            throw FCError(.toolFailed, title: "DFU interface unavailable", message: "The DFU interface of the bootloader couldn't be opened.")
        }
        try interface.selectAlternateSetting(Int(alt))
    }

    private func findInterfaceService() -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(device.ioService, kIOServicePlane, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            if IOObjectConformsTo(entry, "IOUSBHostInterface") != 0,
               let number = IORegistryEntryCreateCFProperty(entry, "bInterfaceNumber" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber, number.uint8Value == info.interfaceNumber {
                return entry
            }
            IOObjectRelease(entry)
        }
        return nil
    }

    private var requestTarget: IOUSBHostObject { interface ?? device }

    func controlOut(request: UInt8, value: UInt16, data: Data) throws {
        let setup = IOUSBDeviceRequest(bmRequestType: 0x21, bRequest: request, wValue: value,
                                       wIndex: UInt16(info.interfaceNumber), wLength: UInt16(data.count))
        let buffer = data.isEmpty ? nil : NSMutableData(data: data)
        var transferred: UInt = 0
        try requestTarget.__send(setup, data: buffer, bytesTransferred: &transferred, completionTimeout: 10)
    }

    func controlIn(request: UInt8, value: UInt16, length: Int) throws -> Data {
        let setup = IOUSBDeviceRequest(bmRequestType: 0xA1, bRequest: request, wValue: value,
                                       wIndex: UInt16(info.interfaceNumber), wLength: UInt16(length))
        let buffer = NSMutableData(length: length)!
        var transferred: UInt = 0
        try requestTarget.__send(setup, data: buffer, bytesTransferred: &transferred, completionTimeout: 10)
        return Data(buffer.prefix(Int(transferred)))
    }

    func close() {
        interface?.destroy()
        device.destroy()
    }
}
