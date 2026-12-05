import Foundation
import IOKit
import IOKit.serial
import IOKit.usb
import Synchronization

/// Source of plug/unplug information. Real: `IOKitDeviceSource`. Tests/simulation: `SimulationHub`.
public protocol DeviceSource: Sendable {
    /// Current devices, then a new snapshot after every change.
    func snapshots() -> AsyncStream<DeviceSnapshot>
    func current() -> DeviceSnapshot
}

/// Broadcasts snapshots to any number of `AsyncStream` subscribers.
public final class SnapshotBroadcaster: Sendable {
    private let state = Mutex((current: DeviceSnapshot.empty, subscribers: [UUID: AsyncStream<DeviceSnapshot>.Continuation]()))

    public init() {}

    public var current: DeviceSnapshot { state.withLock { $0.current } }

    public func publish(_ snapshot: DeviceSnapshot) {
        let subscribers = state.withLock { s -> [AsyncStream<DeviceSnapshot>.Continuation] in
            guard s.current != snapshot else { return [] }
            s.current = snapshot
            return Array(s.subscribers.values)
        }
        subscribers.forEach { $0.yield(snapshot) }
    }

    public func stream() -> AsyncStream<DeviceSnapshot> {
        let (stream, continuation) = AsyncStream<DeviceSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(4))
        let id = UUID()
        let current = state.withLock { s -> DeviceSnapshot in
            s.subscribers[id] = continuation
            return s.current
        }
        continuation.yield(current)
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.subscribers.removeValue(forKey: id) }
        }
        return stream
    }
}

/// Watches USB devices and serial ports with IOKit notifications.
public final class IOKitDeviceSource: DeviceSource, @unchecked Sendable {
    private let broadcaster = SnapshotBroadcaster()
    private let queue = DispatchQueue(label: "fcsnapshot.devices")
    private var notifyPort: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var pendingRescan: DispatchWorkItem?
    private let log: ActivityLog

    public init(log: ActivityLog = .silent) {
        self.log = log
        queue.sync { start() }
    }

    deinit {
        iterators.forEach { IOObjectRelease($0) }
        if let notifyPort { IONotificationPortDestroy(notifyPort) }
    }

    public func snapshots() -> AsyncStream<DeviceSnapshot> { broadcaster.stream() }
    public func current() -> DeviceSnapshot { broadcaster.current }

    private func start() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, queue)
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            guard let refcon else { return }
            let source = Unmanaged<IOKitDeviceSource>.fromOpaque(refcon).takeUnretainedValue()
            source.drain(iterator)
            source.scheduleRescan()
        }
        for className in ["IOUSBHostDevice", kIOSerialBSDServiceValue] {
            for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                var iterator: io_iterator_t = 0
                let matching = IOServiceMatching(className)
                if IOServiceAddMatchingNotification(port, type, matching, callback, context, &iterator) == KERN_SUCCESS {
                    drain(iterator)  // arms the notification
                    iterators.append(iterator)
                }
            }
        }
        rescan()
    }

    private func drain(_ iterator: io_iterator_t) {
        while case let entry = IOIteratorNext(iterator), entry != 0 { IOObjectRelease(entry) }
    }

    private func scheduleRescan() {
        pendingRescan?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rescan() }
        pendingRescan = work
        queue.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    private func rescan() {
        let snapshot = DeviceSnapshot(usbDevices: Self.usbDevices(), serialPorts: Self.serialPorts())
        if snapshot != broadcaster.current {
            log(.device, "USB: \(snapshot.usbDevices.count) devices, \(snapshot.serialPorts.count) serial ports", level: .debug)
        }
        broadcaster.publish(snapshot)
    }

    // MARK: IORegistry helpers

    private static func usbDevices() -> [USBDeviceInfo] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var devices: [USBDeviceInfo] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            if let info = usbInfo(entry, searchParents: false) { devices.append(info) }
        }
        return devices
    }

    private static func serialPorts() -> [SerialPortInfo] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOSerialBSDServiceValue), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var ports: [SerialPortInfo] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let path = property(entry, kIOCalloutDeviceKey) as? String else { continue }
            ports.append(SerialPortInfo(path: path, usb: usbInfo(entry, searchParents: true)))
        }
        return ports.sorted { $0.path < $1.path }
    }

    private static func usbInfo(_ entry: io_registry_entry_t, searchParents: Bool) -> USBDeviceInfo? {
        func value(_ key: String) -> Any? {
            searchParents ? searchProperty(entry, key) : property(entry, key)
        }
        guard let vendor = (value("idVendor") as? NSNumber)?.uint16Value,
              let product = (value("idProduct") as? NSNumber)?.uint16Value else { return nil }
        let location = (value("locationID") as? NSNumber)?.uint32Value
        var registryID: UInt64 = 0
        if searchParents {
            // Identify the USB device (not the serial interface) so both views agree.
            registryID = UInt64(location ?? 0)
        } else {
            IORegistryEntryGetRegistryEntryID(entry, &registryID)
        }
        let id = location.map { "loc:\(String($0, radix: 16))" } ?? "reg:\(registryID)"
        return USBDeviceInfo(id: id, usbID: USBID(vendor, product),
                             serialNumber: value("USB Serial Number") as? String ?? value(kUSBSerialNumberString) as? String,
                             productName: value("USB Product Name") as? String ?? value(kUSBProductString) as? String,
                             manufacturer: value("USB Vendor Name") as? String ?? value(kUSBVendorString) as? String,
                             locationID: location)
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func searchProperty(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntrySearchCFProperty(entry, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                        IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
    }
}

/// Waiting for devices to appear / disappear.
public enum DeviceWaiter {
    /// Waits until a bootloader device with one of `usbIDs` appears that wasn't in `before`.
    public static func waitForBootloader(source: any DeviceSource, usbIDs: Set<USBID>, excluding before: Set<String>,
                                         timeout: Duration) async throws -> USBDeviceInfo {
        try await waitFor(source: source, timeout: timeout) { snapshot in
            snapshot.usbDevices.first { usbIDs.contains($0.usbID) && !before.contains($0.id) }
        }
    }

    /// Waits for a firmware serial port with one of `usbIDs` (any port if empty).
    public static func waitForSerialPort(source: any DeviceSource, usbIDs: Set<USBID>, excluding before: Set<String> = [],
                                         timeout: Duration) async throws -> SerialPortInfo {
        try await waitFor(source: source, timeout: timeout) { snapshot in
            DeviceClassifier.boards(in: snapshot).compactMap { board -> SerialPortInfo? in
                guard case .firmware(let port, _) = board, !before.contains(port.path) else { return nil }
                guard usbIDs.isEmpty || port.usb.map({ usbIDs.contains($0.usbID) }) == true || port.isSimulated else { return nil }
                return port
            }.first
        }
    }

    /// Waits until the device with this id is gone.
    public static func waitForRemoval(source: any DeviceSource, deviceID: String, timeout: Duration) async throws {
        _ = try await waitFor(source: source, timeout: timeout) { snapshot -> Bool? in
            snapshot.usbDevices.contains { $0.id == deviceID } ? nil : true
        }
    }

    public static func waitFor<T: Sendable>(source: any DeviceSource, timeout: Duration,
                                             _ match: @escaping @Sendable (DeviceSnapshot) -> T?) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask {
                for await snapshot in source.snapshots() {
                    if let found = match(snapshot) { return found }
                }
                return nil
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let found = first else {
                try Task.checkCancellation()
                throw SerialError.timeout
            }
            return found
        }
    }
}
