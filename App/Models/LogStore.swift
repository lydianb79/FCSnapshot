import Foundation
import FCKit
import Observation

/// Backing store of the log/console panel.
@MainActor @Observable
final class LogStore {
    private(set) var entries: [LogEntry] = []
    var showDebug = false
    private let limit = 3000

    /// Thread-safe sink for device code. Entries are appended on the main queue in order.
    nonisolated var activityLog: ActivityLog {
        ActivityLog { [weak self] entry in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.append(entry) }
            }
        }
    }

    func append(_ entry: LogEntry) {
        entries.append(entry)
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
    }

    func info(_ message: String, _ category: LogCategory = .app) {
        append(LogEntry(category: category, level: .info, message: message))
    }

    func clear() { entries.removeAll() }

    var visibleEntries: [LogEntry] {
        showDebug ? entries : entries.filter { $0.level >= .info }
    }

    var exportText: String {
        let formatter = ISO8601DateFormatter()
        return entries.map { "\(formatter.string(from: $0.date)) [\($0.category.rawValue)] \($0.message)" }.joined(separator: "\n")
    }
}
