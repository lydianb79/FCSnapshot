import Foundation

public struct USBDeviceInfo: Hashable, Sendable, Identifiable {
    /// Stable for the lifetime of the USB connection (IORegistry entry id, or a simulated id).
    public var id: String
    public var usbID: USBID
    public var serialNumber: String?
    public var productName: String?
    public var manufacturer: String?
    public var locationID: UInt32?

    public init(id: String, usbID: USBID, serialNumber: String? = nil, productName: String? = nil,
                manufacturer: String? = nil, locationID: UInt32? = nil) {
        self.id = id
        self.usbID = usbID
        self.serialNumber = serialNumber
        self.productName = productName
        self.manufacturer = manufacturer
        self.locationID = locationID
    }

    public var isSimulated: Bool { id.hasPrefix("sim:") }
}

public struct SerialPortInfo: Hashable, Sendable, Identifiable {
    public var path: String
    public var usb: USBDeviceInfo?
    public var id: String { path }

    public init(path: String, usb: USBDeviceInfo?) {
        self.path = path
        self.usb = usb
    }

    public var isSimulated: Bool { path.hasPrefix("sim:") }
}

/// Everything plugged in right now.
public struct DeviceSnapshot: Sendable, Equatable {
    public var usbDevices: [USBDeviceInfo]
    public var serialPorts: [SerialPortInfo]

    public init(usbDevices: [USBDeviceInfo] = [], serialPorts: [SerialPortInfo] = []) {
        self.usbDevices = usbDevices
        self.serialPorts = serialPorts
    }

    public static let empty = DeviceSnapshot()
}

/// A flight controller as the app sees it, in either mode.
public enum ConnectedBoard: Hashable, Sendable, Identifiable {
    case firmware(SerialPortInfo, candidates: [String])
    case bootloader(USBDeviceInfo, backend: BackendKind?, candidates: [String])

    public var id: String {
        switch self {
        case .firmware(let port, _): "serial:\(port.path)"
        case .bootloader(let device, _, _): "usb:\(device.id)"
        }
    }

    public var usbID: USBID? {
        switch self {
        case .firmware(let port, _): port.usb?.usbID
        case .bootloader(let device, _, _): device.usbID
        }
    }

    public var isBootloader: Bool {
        if case .bootloader = self { return true }
        return false
    }

    public var isSimulated: Bool {
        switch self {
        case .firmware(let port, _): port.isSimulated
        case .bootloader(let device, _, _): device.isSimulated
        }
    }

    /// Family ids from the support matrix that match this USB ID.
    public var candidateFamilies: [String] {
        switch self {
        case .firmware(_, let candidates), .bootloader(_, _, let candidates): candidates
        }
    }
}

public enum DeviceClassifier {
    /// Turns raw USB and serial devices into flight controllers.
    /// Serial ports: known FC VCP USB IDs, plus any `usbmodem` port (boards behind unusual USB IDs).
    /// USB devices: bootloader USB IDs from the support matrix.
    public static func boards(in snapshot: DeviceSnapshot, matrix: SupportMatrix = .shared) -> [ConnectedBoard] {
        var boards: [ConnectedBoard] = []
        let bootloaderIDs = matrix.allBootloaderIDs
        let normalIDs = matrix.allNormalIDs
        for port in snapshot.serialPorts {
            let known = port.usb.map { normalIDs.contains($0.usbID) } ?? false
            guard known || port.path.contains("usbmodem") || port.isSimulated else { continue }
            let candidates = port.usb.map { matrix.families(forNormalMode: $0.usbID).map(\.id) } ?? []
            boards.append(.firmware(port, candidates: candidates))
        }
        let serialBacked = Set(snapshot.serialPorts.compactMap { $0.usb?.id })
        for device in snapshot.usbDevices where bootloaderIDs.contains(device.usbID) && !serialBacked.contains(device.id) {
            boards.append(.bootloader(device, backend: matrix.backend(forBootloader: device.usbID),
                                      candidates: matrix.families(forBootloader: device.usbID).map(\.id)))
        }
        return boards
    }
}
