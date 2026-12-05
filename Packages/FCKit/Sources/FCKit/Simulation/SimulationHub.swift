import Foundation
import Synchronization

/// A fake USB bus with simulated flight controllers. Acts as `DeviceSource`, serves serial
/// transports (MSP + CLI) in firmware mode and flash access in bootloader mode.
public final class SimulationHub: DeviceSource, Sendable {
    public enum Mode: Sendable, Equatable { case firmware, bootloader }

    struct Board: Sendable {
        var profile: SimulatedBoardProfile
        var mode: Mode
        var flash: Data
        var settingsExtra: [String] = []
    }

    private let boards = Mutex([String: Board]())
    private let transports = Mutex([String: [SimulatedFCTransport]]())
    private let broadcaster = SnapshotBroadcaster()
    /// Multiplies all simulated delays (1 in the app, ~0 in tests).
    public let timeScale: Double

    public init(timeScale: Double = 1) {
        self.timeScale = timeScale
    }

    public func snapshots() -> AsyncStream<DeviceSnapshot> { broadcaster.stream() }
    public func current() -> DeviceSnapshot { broadcaster.current }

    public var pluggedProfiles: [SimulatedBoardProfile] { boards.withLock { $0.values.map(\.profile) } }

    // MARK: Plugging

    public func plug(_ profile: SimulatedBoardProfile, mode: Mode = .firmware) {
        boards.withLock { $0[profile.id] = Board(profile: profile, mode: mode, flash: profile.makeFlash()) }
        publish()
    }

    public func unplug(_ id: String) {
        boards.withLock { _ = $0.removeValue(forKey: id) }
        closeTransports(id)
        publish()
    }

    public func mode(of id: String) -> Mode? { boards.withLock { $0[id]?.mode } }
    public func flash(of id: String) -> Data? { boards.withLock { $0[id]?.flash } }

    /// Simulates a reboot: the device disappears, then comes back in the new mode.
    func reboot(_ id: String, to mode: Mode) {
        closeTransports(id)
        let present = boards.withLock { state -> Bool in
            guard let board = state[id] else { return false }
            state[id]!.mode = board.profile.firmwareBroken ? .bootloader : mode
            return true
        }
        guard present else { return }
        // Disappear…
        _ = hiddenIDs.withLock { $0.insert(id) }
        publish()
        // …and re-enumerate.
        let delay = 0.8 * timeScale
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            _ = self?.hiddenIDs.withLock { $0.remove(id) }
            self?.publish()
        }
    }

    private let hiddenIDs = Mutex(Set<String>())

    private func publish() {
        let hidden = hiddenIDs.withLock { $0 }
        let all = boards.withLock { $0 }
        var snapshot = DeviceSnapshot()
        for (id, board) in all.sorted(by: { $0.key < $1.key }) where !hidden.contains(id) {
            switch board.mode {
            case .firmware:
                let usb = USBDeviceInfo(id: "sim:\(id):fw", usbID: board.profile.normalUSBID, serialNumber: "SIM\(id.uppercased())",
                                        productName: board.profile.displayName, manufacturer: "Simulator")
                snapshot.usbDevices.append(usb)
                snapshot.serialPorts.append(SerialPortInfo(path: Self.portPath(id), usb: usb))
            case .bootloader:
                snapshot.usbDevices.append(USBDeviceInfo(id: "sim:\(id):bl", usbID: board.profile.bootloaderUSBID,
                                                         serialNumber: "SIM\(id.uppercased())", productName: "Simulated bootloader",
                                                         manufacturer: "Simulator"))
            }
        }
        broadcaster.publish(snapshot)
    }

    static func portPath(_ id: String) -> String { "sim:/dev/cu.usbmodem-\(id)" }

    static func boardID(fromPath path: String) -> String? {
        path.hasPrefix("sim:/dev/cu.usbmodem-") ? String(path.dropFirst("sim:/dev/cu.usbmodem-".count)) : nil
    }

    static func boardID(fromDevice device: USBDeviceInfo) -> String? {
        guard device.id.hasPrefix("sim:") else { return nil }
        let parts = device.id.split(separator: ":")
        return parts.count >= 3 ? String(parts[1]) : nil
    }

    // MARK: Serial

    public func openTransport(path: String) throws -> any SerialTransport {
        guard let id = Self.boardID(fromPath: path), let board = boards.withLock({ $0[id] }), board.mode == .firmware,
              !hiddenIDs.withLock({ $0.contains(id) }) else {
            throw FCError(.portUnavailable, title: "The board was disconnected", message: "\(path) is no longer available.")
        }
        if board.profile.portBusy { throw FCError.portBusy(path) }
        if transports.withLock({ !($0[id] ?? []).isEmpty }) { throw FCError.portBusy(path) }
        let transport = SimulatedFCTransport(path: path, boardID: id, hub: self)
        transports.withLock { $0[id, default: []].append(transport) }
        return transport
    }

    func transportClosed(_ transport: SimulatedFCTransport) {
        transports.withLock { $0[transport.boardID]?.removeAll { $0 === transport } }
    }

    private func closeTransports(_ id: String) {
        let open = transports.withLock { $0.removeValue(forKey: id) ?? [] }
        open.forEach { $0.hubClosed() }
    }

    /// Current identity, derived from what's in flash (so a restore changes what the board reports).
    func identity(of id: String) -> (SimulatedBoardProfile, FirmwareVariant, String, [UInt8])? {
        boards.withLock { state in
            guard let board = state[id] else { return nil }
            if let (variant, version, bytes) = SimulatedBoardProfile.parseHeader(board.flash) {
                return (board.profile, variant, version, bytes)
            }
            return (board.profile, board.profile.variant, board.profile.version, board.profile.versionBytes)
        }
    }

    func settingsExtra(of id: String) -> [String] { boards.withLock { $0[id]?.settingsExtra ?? [] } }
    func addSetting(_ line: String, to id: String) { boards.withLock { $0[id]?.settingsExtra.append(line) } }

    // MARK: Bootloader

    func bootloaderBoard(for device: USBDeviceInfo) throws -> (String, SimulatedBoardProfile) {
        guard let id = Self.boardID(fromDevice: device), let board = boards.withLock({ $0[id] }), board.mode == .bootloader else {
            throw FCError(.bootloaderNotFound, title: "Bootloader not found", message: "The simulated board isn't in bootloader mode.")
        }
        return (id, board.profile)
    }

    func readFlash(_ id: String) -> Data? { boards.withLock { $0[id]?.flash } }

    func writeFlash(_ id: String, data: Data) {
        boards.withLock { $0[id]?.flash = data }
    }
}
