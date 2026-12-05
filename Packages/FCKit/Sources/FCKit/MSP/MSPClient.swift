import Foundation

/// Request/response MSP client on top of a serial transport.
public actor MSPClient {
    private let transport: any SerialTransport
    private var parser = MSPParser()
    private var backlog: [MSPMessage] = []
    private let log: ActivityLog

    public init(transport: any SerialTransport, log: ActivityLog = .silent) {
        self.transport = transport
        self.log = log
    }

    /// Sends a request and waits for the matching reply.
    /// - Throws: `FCError` with `.timeout` when the FC doesn't answer, `.protocolError` when it rejects the command.
    public func request(_ command: MSPCommand, payload: Data = Data(),
                        timeout: Duration = .milliseconds(800), attempts: Int = 3) async throws -> Data {
        try await request(command.rawValue, payload: payload, timeout: timeout, attempts: attempts, name: "\(command)")
    }

    public func request(_ command: UInt16, payload: Data = Data(), timeout: Duration = .milliseconds(800),
                        attempts: Int = 3, name: String? = nil) async throws -> Data {
        let label = name ?? "#\(command)"
        for attempt in 1...max(1, attempts) {
            try Task.checkCancellation()
            log(.msp, "→ \(label)\(payload.isEmpty ? "" : " " + payload.hexPreview)", level: .debug)
            try await transport.write(MSPCodec.encodeRequest(command: command, payload: payload))
            do {
                let reply = try await awaitReply(command, timeout: timeout)
                if reply.direction == .error {
                    log(.msp, "← \(label) not supported by this firmware", level: .debug)
                    throw FCError(.protocolError, title: "Command rejected",
                                  message: "The flight controller rejected MSP command \(label).")
                }
                log(.msp, "← \(label) \(reply.payload.hexPreview)", level: .debug)
                return reply.payload
            } catch SerialError.timeout {
                log(.msp, "No reply to \(label) (attempt \(attempt)/\(attempts))", level: .warning)
            }
        }
        throw FCError(.timeout, title: "The flight controller doesn't answer",
                      message: "No reply to MSP \(label). The board may be in CLI mode, still booting, or running other firmware.")
    }

    /// Sends a command without waiting for a reply (used for reboot, where the FC may reset before replying).
    public func send(_ command: MSPCommand, payload: Data = Data()) async throws {
        log(.msp, "→ \(command) \(payload.hexPreview)", level: .debug)
        try await transport.write(MSPCodec.encodeRequest(command: command.rawValue, payload: payload))
    }

    private func awaitReply(_ command: UInt16, timeout: Duration) async throws -> MSPMessage {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let index = backlog.firstIndex(where: { $0.command == command && $0.direction != .request }) {
                return backlog.remove(at: index)
            }
            let remaining = deadline - ContinuousClock.now
            guard remaining > .zero else { throw SerialError.timeout }
            let data = try await transport.read(timeout: remaining)
            backlog.append(contentsOf: parser.feed(data))
            if backlog.count > 32 { backlog.removeFirst(backlog.count - 32) }
        }
    }
}
