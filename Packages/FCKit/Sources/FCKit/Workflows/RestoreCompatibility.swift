import Foundation

/// What we know about the board that is about to be written.
public struct BoardState: Sendable, Equatable {
    public var identity: FirmwareIdentity?
    public var family: MCUFamily?
    public var target: BootloaderTarget?

    public init(identity: FirmwareIdentity? = nil, family: MCUFamily? = nil, target: BootloaderTarget? = nil) {
        self.identity = identity
        self.family = family
        self.target = target
    }
}

public struct CompatibilityReport: Sendable, Equatable {
    /// Reasons the restore must not happen.
    public var blockers: [String] = []
    /// Reasons that need an explicit override.
    public var warnings: [String] = []

    public var isBlocked: Bool { !blockers.isEmpty }
    public var needsOverride: Bool { !warnings.isEmpty }
    public var isClean: Bool { blockers.isEmpty && warnings.isEmpty }
}

/// How a library snapshot relates to the connected board (for list highlighting).
public enum BoardMatch: Sendable, Equatable {
    case sameBoard
    case compatible
    case incompatible(String)
    case unknown
}

public enum RestoreCompatibility {
    /// Full restore: same MCU family, same bootloader backend and USB ID, same flash region and layout.
    /// A different target/board name is a warning that needs an explicit override.
    public static func evaluate(snapshot: SnapshotSidecar, board: BoardState) -> CompatibilityReport {
        var report = CompatibilityReport()
        guard snapshot.kind == .full else {
            report.blockers.append("This is a settings-only snapshot; it has no flash image to write.")
            return report
        }
        guard let target = board.target else {
            report.blockers.append("The board's bootloader hasn't been detected yet.")
            return report
        }
        if let snapshotFamily = snapshot.mcuFamily, let boardFamily = board.family?.id, snapshotFamily != boardFamily {
            let a = SupportMatrix.shared.family(id: snapshotFamily)?.name ?? snapshotFamily
            let b = board.family?.name ?? boardFamily
            report.blockers.append("Different MCU family: the snapshot is for \(a), this board is \(b).")
        }
        if let backend = snapshot.backend, backend != target.backend {
            report.blockers.append("Different bootloader: the snapshot was read with \(backend.rawValue), this board uses \(target.backend.rawValue).")
        }
        if let bootloader = snapshot.bootloader, bootloader.usbID != target.usbID {
            report.blockers.append("Different bootloader USB ID (\(bootloader.usbID) vs \(target.usbID)): this is a different chip vendor.")
        }
        if let flash = snapshot.flash {
            if flash.startAddress != target.startAddress || flash.size != target.size {
                report.blockers.append(String(format: "Different flash layout: snapshot 0x%08X / %d bytes, board 0x%08X / %d bytes.",
                                              flash.startAddress, flash.size, target.startAddress, target.size))
            }
        } else {
            report.blockers.append("The snapshot doesn't record its flash layout.")
        }
        if let bootloader = snapshot.bootloader,
           normalizedRuns(bootloader.memoryLayout, start: snapshot.flash?.startAddress) != normalizedRuns(target.memoryLayout, start: target.startAddress) {
            report.blockers.append("The flash sector layout reported by the bootloader differs from the snapshot.")
        }

        if let identity = board.identity {
            if identity.board.caseInsensitiveCompare(snapshot.board) != .orderedSame {
                report.warnings.append("Different board: the snapshot is from \(snapshot.board), this board runs \(identity.board). Writing it will replace the firmware and pin mapping with the other board's.")
            }
        } else {
            report.warnings.append("The board is already in bootloader mode, so its name can't be checked. Make sure it's a \(snapshot.board).")
        }
        return report
    }

    /// Quick check used to highlight snapshots in the library for the connected (running) board.
    public static func match(snapshot: SnapshotSidecar, identity: FirmwareIdentity?, family: MCUFamily?) -> BoardMatch {
        guard let identity else { return .unknown }
        if let snapshotFamily = snapshot.mcuFamily, let family, snapshotFamily != family.id {
            return .incompatible("Different MCU family")
        }
        if identity.board.caseInsensitiveCompare(snapshot.board) == .orderedSame { return .sameBoard }
        if snapshot.kind == .full { return .incompatible("Different board") }
        return snapshot.variant == identity.variant ? .compatible : .incompatible("Different firmware")
    }

    /// Settings-only restore: warn about variant and version differences.
    public static func evaluateSettings(snapshot: SnapshotSidecar, identity: FirmwareIdentity) -> CompatibilityReport {
        var report = CompatibilityReport()
        if snapshot.variant != identity.variant {
            report.blockers.append("The settings are for \(snapshot.variant.displayName), but the board runs \(identity.variant.displayName).")
        }
        if snapshot.version != identity.version {
            report.warnings.append("The settings were saved on \(snapshot.version); the board runs \(identity.version). Some settings may be renamed or rejected.")
        }
        if identity.board.caseInsensitiveCompare(snapshot.board) != .orderedSame {
            report.blockers.append("The settings come from \(snapshot.board), but this board is \(identity.board). Settings only go back onto the board they came from.")
        }
        return report
    }

    /// Why the settings of `snapshot` can't be restored onto the running board, or nil if they can.
    /// Same board and same firmware type are required; a different version only warns (in the workflow).
    public static func settingsRestoreProblem(snapshot: SnapshotSidecar, identity: FirmwareIdentity) -> String? {
        if snapshot.variant == .unknown { return "This snapshot has no settings text (the firmware didn't start when it was taken)." }
        if snapshot.variant != identity.variant {
            return "The settings are for \(snapshot.variant.displayName); this board runs \(identity.variant.displayName)."
        }
        if identity.board.caseInsensitiveCompare(snapshot.board) != .orderedSame {
            return "The settings come from \(snapshot.board); this board is \(identity.board)."
        }
        return nil
    }

    /// Why `snapshot` can't be written to the board in DFU mode, or nil if it looks compatible.
    /// The full check (flash layout from the device) runs again in the restore workflow.
    public static func firmwareRestoreProblem(snapshot: SnapshotSidecar, bootloader usbID: USBID, families: [MCUFamily]) -> String? {
        guard snapshot.kind == .full else { return "This snapshot holds settings only, no firmware image." }
        if let recorded = snapshot.bootloader?.usbID, recorded != usbID {
            return "The snapshot was taken through bootloader \(recorded); this board's bootloader is \(usbID)."
        }
        if let familyID = snapshot.mcuFamily, !families.isEmpty, !families.contains(where: { $0.id == familyID }) {
            let name = SupportMatrix.shared.family(id: familyID)?.name ?? familyID
            if families.count == 1 { return "The snapshot is for \(name); this board is \(families[0].name)." }
            return "The snapshot is for \(name)."
        }
        return nil
    }

    /// The sector list of the region at `start`, so whitespace and region naming don't cause false mismatches.
    static func normalizedRuns(_ layout: String, start: UInt32?) -> String {
        guard let regions = try? DfuMemoryLayout.parse(layout) else { return layout }
        let region = regions.first { $0.startAddress == start } ?? regions.first
        return region.map { "\($0.startAddress):\($0.runs.map { "\($0.count)x\($0.sectorSize)" }.joined(separator: ","))" } ?? layout
    }
}
