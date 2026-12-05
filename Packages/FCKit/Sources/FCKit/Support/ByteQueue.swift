import Foundation
import Synchronization

/// An ordered byte FIFO filled synchronously from any thread (e.g. a dispatch read source)
/// and drained with `async` reads that support timeouts and task cancellation.
public final class ByteQueue: Sendable {
    private struct State {
        var buffer = Data()
        var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
        var closed = false
    }

    private let state = Mutex(State())

    public init() {}

    public func push(_ data: Data) {
        guard !data.isEmpty else { return }
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.buffer.append(data)
            defer { s.waiters.removeAll() }
            return Array(s.waiters.values)
        }
        waiters.forEach { $0.resume() }
    }

    public func close() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.closed = true
            defer { s.waiters.removeAll() }
            return Array(s.waiters.values)
        }
        waiters.forEach { $0.resume() }
    }

    public var isClosed: Bool { state.withLock { $0.closed } }

    /// Discards everything buffered so far.
    public func drain() {
        state.withLock { $0.buffer.removeAll() }
    }

    /// Returns all bytes available right now, waiting up to `timeout` for at least one byte.
    public func pop(timeout: Duration) async throws -> Data {
        let deadline = ContinuousClock.now + timeout
        while true {
            try Task.checkCancellation()
            let result = state.withLock { s -> (Data?, Bool) in
                if !s.buffer.isEmpty {
                    let data = s.buffer
                    s.buffer = Data()
                    return (data, s.closed)
                }
                return (nil, s.closed)
            }
            if let data = result.0 { return data }
            if result.1 { throw SerialError.closed }
            if ContinuousClock.now >= deadline { throw SerialError.timeout }

            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let ready = state.withLock { s -> Bool in
                        if !s.buffer.isEmpty || s.closed { return true }
                        s.waiters[id] = continuation
                        return false
                    }
                    if ready {
                        continuation.resume()
                    } else {
                        Task { [weak self] in
                            try? await Task.sleep(until: deadline, clock: .continuous)
                            self?.wake(id)
                        }
                    }
                }
            } onCancel: {
                self.wake(id)
            }
        }
    }

    private func wake(_ id: UUID) {
        let continuation = state.withLock { $0.waiters.removeValue(forKey: id) }
        continuation?.resume()
    }
}

public enum SerialError: Error, Sendable, Equatable {
    case timeout
    case closed
}
