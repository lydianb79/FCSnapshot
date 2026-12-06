import Foundation

/// A user-facing error: plain-language title and message, an optional next step,
/// and the raw technical details (tool output, errno, …) kept for the "Details" disclosure.
public struct FCError: Error, LocalizedError, Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case portBusy
        case portUnavailable
        case permissionDenied
        case noDevice
        case timeout
        case toolMissing
        case toolFailed
        case readoutProtected
        case bootloaderNotFound
        case unsupported
        case incompatible
        case checksumMismatch
        case verificationFailed
        case protocolError
        case fileError
        case cancelled
        case network
    }

    public var kind: Kind
    public var title: String
    public var message: String
    public var recovery: String?
    public var details: String?

    public init(_ kind: Kind, title: String, message: String, recovery: String? = nil, details: String? = nil) {
        self.kind = kind
        self.title = title
        self.message = message
        self.recovery = recovery
        self.details = details
    }

    public var errorDescription: String? { message }
    public var failureReason: String? { title }
    public var recoverySuggestion: String? { recovery }

    public func withDetails(_ details: String?) -> FCError {
        var copy = self
        copy.details = details
        return copy
    }

    // MARK: Common errors

    public static func portBusy(_ path: String) -> FCError {
        FCError(.portBusy,
                title: "The flight controller is busy",
                message: "Another app is using \(path). This is usually Betaflight or INAV Configurator.",
                recovery: "Disconnect in the Configurator (or quit it), then try again.")
    }

    public static func timeout(_ what: String) -> FCError {
        FCError(.timeout, title: "No answer", message: "Timed out while \(what).")
    }

    public static let cancelled = FCError(.cancelled, title: "Cancelled", message: "The operation was cancelled.")

    public static func toolMissing(_ tool: String) -> FCError {
        FCError(.toolMissing,
                title: "\(tool) is not installed",
                message: "FC Snapshot needs \(tool) to read and write the flash of this board.",
                recovery: "Install it with Homebrew: brew install \(tool)")
    }

    /// Wraps any error into an FCError so the UI only ever deals with one type.
    public static func wrap(_ error: any Error) -> FCError {
        if let fc = error as? FCError { return fc }
        if error is CancellationError { return .cancelled }
        return FCError(.protocolError, title: "Something went wrong", message: error.localizedDescription,
                       details: String(describing: error))
    }
}
