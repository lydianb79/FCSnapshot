import Foundation

/// Text CLI of Betaflight / INAV (entered by sending `#`).
public actor FCCLI {
    private let transport: any SerialTransport
    private let log: ActivityLog
    public private(set) var isActive = false

    public init(transport: any SerialTransport, log: ActivityLog = .silent) {
        self.transport = transport
        self.log = log
    }

    /// Enters CLI mode and waits for the `# ` prompt.
    public func enter() async throws {
        guard !isActive else { return }
        await transport.discardInput()
        log(.cli, "Entering CLI")
        try await transport.write(Data("#".utf8))
        let banner = try await readUntilPrompt(idle: .seconds(3), total: .seconds(6))
        guard banner.contains("CLI") || banner.hasSuffix("# ") || banner.contains("\n#") else {
            throw FCError(.protocolError, title: "The CLI did not open", message: "The flight controller did not show its CLI prompt.",
                          details: banner)
        }
        isActive = true
    }

    /// Runs a command and returns its output (without the echoed command and the trailing prompt).
    public func run(_ command: String, idleTimeout: Duration = .seconds(4), totalTimeout: Duration = .seconds(60)) async throws -> String {
        try await enter()
        log(.cli, "# \(command)")
        await transport.discardInput()
        try await transport.write(Data((command + "\n").utf8))
        let raw = try await readUntilPrompt(idle: idleTimeout, total: totalTimeout)
        let text = Self.clean(raw, command: command)
        log(.cli, "\(command): \(text.split(separator: "\n").count) lines", level: .debug)
        return text
    }

    /// Sends a command whose effect is a reboot (`bl`, `dfu`, `save`, `exit`). Does not wait for a prompt.
    public func sendReboot(_ command: String) async throws {
        try await enter()
        log(.cli, "# \(command)")
        try await transport.write(Data((command + "\n").utf8))
        isActive = false
    }

    /// Applies settings line by line (for settings-only restore). Returns lines the firmware reported as errors.
    public func apply(lines: [String], progress: @Sendable (Double) -> Void) async throws -> [String] {
        let commands = lines
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && $0 != "save" && $0 != "exit" }
        var errors: [String] = []
        for (index, line) in commands.enumerated() {
            try Task.checkCancellation()
            let output = try await run(line, idleTimeout: .seconds(3), totalTimeout: .seconds(20))
            if output.contains("###ERROR") || output.localizedCaseInsensitiveContains("invalid") {
                errors.append("\(line) → \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            progress(Double(index + 1) / Double(max(commands.count, 1)))
        }
        return errors
    }

    private func readUntilPrompt(idle: Duration, total: Duration) async throws -> String {
        let deadline = ContinuousClock.now + total
        var buffer = Data()
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let text = String(decoding: buffer, as: UTF8.self)
            let atPrompt = text.hasSuffix("\n# ") || text == "# " || text.hasSuffix("\r\n# ")
            // At a prompt, a short quiet period confirms the command is done.
            let wait = atPrompt ? Duration.milliseconds(250) : idle
            do {
                buffer.append(try await transport.read(timeout: wait))
            } catch SerialError.timeout {
                if atPrompt || !buffer.isEmpty && atPrompt { return text }
                throw FCError(.timeout, title: "The CLI stopped responding",
                              message: "No CLI output for \(idle.components.seconds) seconds.",
                              details: String(text.suffix(400)))
            }
        }
        throw FCError(.timeout, title: "CLI command took too long", message: "The CLI did not finish in time.")
    }

    static func clean(_ raw: String, command: String) -> String {
        var lines = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasSuffix(command) {
            lines.removeFirst()
        }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "#" || last.isEmpty {
            lines.removeLast()
        }
        while let first = lines.first, first.isEmpty { lines.removeFirst() }
        return lines.joined(separator: "\n") + "\n"
    }
}
