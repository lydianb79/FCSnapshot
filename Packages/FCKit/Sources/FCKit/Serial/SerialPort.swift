import Foundation
import Darwin

/// Byte-level connection to a flight controller. Implemented by the real POSIX serial port
/// and by the simulated flight controller used in tests and the app's simulation mode.
public protocol SerialTransport: AnyObject, Sendable {
    var path: String { get }
    func write(_ data: Data) async throws
    /// Returns the bytes available now, waiting up to `timeout` for at least one byte.
    func read(timeout: Duration) async throws -> Data
    /// Discards any unread input.
    func discardInput() async
    func close() async
}

/// A USB CDC serial port (`/dev/cu.usbmodem…`) opened exclusively with raw POSIX I/O.
///
/// Opening is exclusive (`O_EXLOCK` + `TIOCEXCL`), which is how a busy port — typically
/// Betaflight/INAV Configurator still connected — is detected and reported.
public final class SerialPort: SerialTransport, @unchecked Sendable {
    public let path: String
    private let fd: Int32
    private let incoming = ByteQueue()
    private let ioQueue: DispatchQueue
    private let source: DispatchSourceRead
    private let log: ActivityLog
    private let closeLock = NSLock()
    private var isClosed = false

    /// `_IO('t', 13)` — not imported into Swift.
    private static let TIOCEXCL: UInt = 0x2000_740D

    public static func open(path: String, log: ActivityLog = .silent) throws -> SerialPort {
        let fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_EXLOCK)
        if fd < 0 {
            let code = errno
            switch code {
            case EBUSY, EWOULDBLOCK:
                throw FCError.portBusy(path)
            case ENOENT, ENXIO:
                throw FCError(.portUnavailable, title: "The board was disconnected",
                              message: "\(path) is no longer available.")
            case EACCES, EPERM:
                throw FCError(.permissionDenied, title: "No permission to open the port",
                              message: "macOS refused access to \(path).",
                              details: String(cString: strerror(code)))
            default:
                throw FCError(.portUnavailable, title: "Could not open the port",
                              message: "\(path): \(String(cString: strerror(code)))")
            }
        }
        _ = ioctl(fd, TIOCEXCL)

        var options = termios()
        if tcgetattr(fd, &options) == 0 {
            cfmakeraw(&options)
            options.c_cflag |= tcflag_t(CLOCAL | CREAD)
            // USB CDC ignores the baud rate, but USB-UART bridges need one; 115200 is the MSP default.
            cfsetspeed(&options, speed_t(B115200))
            tcsetattr(fd, TCSANOW, &options)
        }
        tcflush(fd, TCIOFLUSH)
        return SerialPort(path: path, fd: fd, log: log)
    }

    private init(path: String, fd: Int32, log: ActivityLog) {
        self.path = path
        self.fd = fd
        self.log = log
        self.ioQueue = DispatchQueue(label: "serial.\(path)")
        self.source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        let incoming = self.incoming
        source.setEventHandler { [source] in
            var buffer = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                incoming.push(Data(buffer[0..<n]))
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                // Device unplugged or rebooted (EIO / ENXIO).
                incoming.close()
                source.cancel()
            }
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        source.resume()
        log(.device, "Opened \(path)", level: .debug)
    }

    deinit {
        closeSync()
    }

    public func write(_ data: Data) async throws {
        guard !incoming.isClosed else { throw SerialError.closed }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            ioQueue.async { [fd] in
                var offset = 0
                var attempts = 0
                let bytes = [UInt8](data)
                while offset < bytes.count {
                    let n = bytes[offset...].withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress, $0.count) }
                    if n > 0 {
                        offset += n
                        attempts = 0
                    } else if n < 0 && (errno == EAGAIN || errno == EINTR) && attempts < 200 {
                        attempts += 1
                        usleep(1000)
                    } else {
                        continuation.resume(throwing: SerialError.closed)
                        return
                    }
                }
                continuation.resume()
            }
        }
    }

    public func read(timeout: Duration) async throws -> Data {
        try await incoming.pop(timeout: timeout)
    }

    public func discardInput() async {
        incoming.drain()
    }

    public func close() async {
        closeSync()
    }

    private func closeSync() {
        closeLock.lock()
        defer { closeLock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        incoming.close()
        source.cancel()
        log(.device, "Closed \(path)", level: .debug)
    }
}
