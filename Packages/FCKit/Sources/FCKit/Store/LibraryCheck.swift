import Foundation

/// One problem found while checking the library.
public struct LibraryIssue: Sendable, Identifiable, Equatable {
    public enum Severity: Sendable, Equatable { case error, warning }
    public let id = UUID()
    public var name: String
    public var location: URL
    public var severity: Severity
    public var message: String

    public static func == (lhs: LibraryIssue, rhs: LibraryIssue) -> Bool {
        lhs.name == rhs.name && lhs.location == rhs.location && lhs.severity == rhs.severity && lhs.message == rhs.message
    }
}

public struct LibraryCheckReport: Sendable {
    public var checked: Int
    public var issues: [LibraryIssue]
    public var isHealthy: Bool { issues.isEmpty }
}

extension SnapshotStore {
    /// Re-checks every snapshot: readable sidecar, settings files present, and for firmware backups
    /// that the image exists, has the recorded size and still matches its SHA-256.
    public func check(progress: @Sendable (Double) -> Void = { _ in }) throws -> LibraryCheckReport {
        let fm = FileManager.default
        var issues: [LibraryIssue] = []

        // Sidecars that can't be read at all (loadAll skips them).
        let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        for case let url as URL in enumerator ?? FileManager.DirectoryEnumerator() where url.pathExtension == "json" {
            if (try? SnapshotSidecar.decode(Data(contentsOf: url))) == nil {
                issues.append(LibraryIssue(name: url.deletingPathExtension().lastPathComponent, location: url, severity: .error,
                                           message: "The snapshot's .json file can't be read, so it doesn't show up in the library."))
            }
        }

        let snapshots = try loadAll()
        for (index, snapshot) in snapshots.enumerated() {
            let name = snapshot.baseName
            if !fm.fileExists(atPath: snapshot.settingsURL.path) {
                issues.append(LibraryIssue(name: name, location: snapshot.sidecarURL, severity: snapshot.isFull ? .warning : .error,
                                           message: "The settings file (\(snapshot.settingsURL.lastPathComponent)) is missing."))
            }
            if snapshot.isFull {
                if let image = snapshot.imageURL, fm.fileExists(atPath: image.path) {
                    let size = (try? fm.attributesOfItem(atPath: image.path)[.size] as? Int) ?? -1
                    if let expected = snapshot.sidecar.flash?.size, size != expected {
                        issues.append(LibraryIssue(name: name, location: image, severity: .error,
                                                   message: "The firmware image is \(max(size, 0)) bytes, but should be \(expected). It is incomplete — don't restore it."))
                    } else if let expected = snapshot.sidecar.sha256, (try? FlashImage.sha256(of: image)) != expected {
                        issues.append(LibraryIssue(name: name, location: image, severity: .error,
                                                   message: "The firmware image no longer matches its SHA-256. It is damaged — don't restore it."))
                    }
                } else {
                    issues.append(LibraryIssue(name: name, location: snapshot.sidecarURL, severity: .error,
                                               message: "The firmware image (.bin) is missing. Restoring firmware from this backup isn't possible."))
                }
            }
            progress(Double(index + 1) / Double(max(snapshots.count, 1)))
        }
        return LibraryCheckReport(checked: snapshots.count, issues: issues)
    }
}
