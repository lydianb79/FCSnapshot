import Foundation

public enum LogCategory: String, Sendable, Codable, CaseIterable {
    case app = "App"
    case msp = "MSP"
    case cli = "CLI"
    case bootloader = "Bootloader"
    case tool = "Tool"
    case device = "USB"
}

public enum LogLevel: Int, Sendable, Codable, Comparable {
    case debug, info, warning, error
    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct LogEntry: Sendable, Identifiable, Equatable {
    public let id = UUID()
    public let date: Date
    public let category: LogCategory
    public let level: LogLevel
    public let message: String

    public init(date: Date = Date(), category: LogCategory, level: LogLevel, message: String) {
        self.date = date
        self.category = category
        self.level = level
        self.message = message
    }
}

/// A thread-safe log sink passed down into device I/O code. The app forwards entries to the console panel.
public struct ActivityLog: Sendable {
    private let sink: @Sendable (LogEntry) -> Void

    public init(_ sink: @escaping @Sendable (LogEntry) -> Void) {
        self.sink = sink
    }

    public static let silent = ActivityLog { _ in }

    public func callAsFunction(_ category: LogCategory, _ message: String, level: LogLevel = .info) {
        sink(LogEntry(category: category, level: level, message: message))
    }
}

extension Data {
    /// Short hex preview used in MSP logging.
    var hexPreview: String {
        let bytes = prefix(24).map { String(format: "%02x", $0) }.joined(separator: " ")
        return count > 24 ? bytes + " … (\(count) bytes)" : bytes
    }
}
