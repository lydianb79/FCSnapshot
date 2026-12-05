import Foundation
import Synchronization

public struct ToolResult: Sendable {
    public var status: Int32
    public var output: String
    public var succeeded: Bool { status == 0 }
}

/// Runs an external tool (dfu-util, picotool) without blocking, streaming its output line by line.
/// Progress bars that redraw with `\r` are split into separate lines too.
/// Cancelling the calling task terminates the process.
public enum ProcessRunner {
    public static func run(
        _ executable: URL,
        _ arguments: [String],
        log: ActivityLog = .silent,
        onLine: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> ToolResult {
        try Task.checkCancellation()
        log(.tool, "$ \(executable.lastPathComponent) \(arguments.map(quoteIfNeeded).joined(separator: " "))")

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        let collected = Mutex((all: Data(), pending: Data()))

        @Sendable func emitLines(final: Bool) {
            let lines = collected.withLock { state -> [String] in
                var out: [String] = []
                while let idx = state.pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                    let line = state.pending[state.pending.startIndex..<idx]
                    state.pending.removeSubrange(state.pending.startIndex...idx)
                    if let s = String(data: Data(line), encoding: .utf8), !s.trimmingCharacters(in: .whitespaces).isEmpty {
                        out.append(s)
                    }
                }
                if final, !state.pending.isEmpty, let s = String(data: state.pending, encoding: .utf8) {
                    out.append(s)
                    state.pending.removeAll()
                }
                return out
            }
            lines.forEach(onLine)
        }

        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            collected.withLock {
                $0.all.append(chunk)
                $0.pending.append(chunk)
            }
            emitLines(final: false)
        }

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
                process.terminationHandler = { p in
                    continuation.resume(returning: p.terminationStatus)
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: FCError(.toolFailed, title: "Could not start \(executable.lastPathComponent)",
                                                          message: error.localizedDescription))
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }

        pipe.fileHandleForReading.readabilityHandler = nil
        let rest = (try? pipe.fileHandleForReading.readToEnd()) ?? nil
        if let rest, !rest.isEmpty {
            collected.withLock {
                $0.all.append(rest)
                $0.pending.append(rest)
            }
        }
        emitLines(final: true)

        let output = collected.withLock { String(decoding: $0.all, as: UTF8.self) }
        if Task.isCancelled { throw CancellationError() }
        log(.tool, "\(executable.lastPathComponent) exited with status \(status)", level: status == 0 ? .debug : .warning)
        return ToolResult(status: status, output: output)
    }

    private static func quoteIfNeeded(_ arg: String) -> String {
        arg.contains(" ") ? "\"\(arg)\"" : arg
    }

    /// Extracts the last "NN%" from a progress line, as fraction 0…1.
    public static func percentage(in line: String) -> Double? {
        guard let match = line.matches(of: /(\d{1,3})\s*%/).last, let value = Double(match.1) else { return nil }
        return min(max(value / 100, 0), 1)
    }
}
