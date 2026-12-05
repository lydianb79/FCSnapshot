import Foundation

/// One run of equally sized sectors in a DfuSe memory descriptor, e.g. `04*016Kg`.
public struct DfuSectorRun: Sendable, Equatable, Hashable {
    public var count: Int
    public var sectorSize: Int
    /// DfuSe attribute letter: a = readable, b = erasable, d = writable; c/e/f/g are combinations.
    public var attribute: Character
    /// The run exactly as written in the descriptor (used for layout signatures).
    public var raw: String

    private var bits: UInt8 {
        guard let ascii = attribute.asciiValue, ascii >= UInt8(ascii: "a"), ascii <= UInt8(ascii: "g") else { return 0 }
        return ascii - UInt8(ascii: "a") + 1
    }

    public var isReadable: Bool { bits & 0b001 != 0 }
    public var isErasable: Bool { bits & 0b010 != 0 }
    public var isWritable: Bool { bits & 0b100 != 0 }
    public var totalSize: Int { count * sectorSize }
}

/// One memory region of a DFU alternate setting, e.g. `@Internal Flash /0x08000000/04*016Kg,01*064Kg,07*128Kg`.
public struct DfuMemoryRegion: Sendable, Equatable, Hashable {
    public var name: String
    public var startAddress: UInt32
    public var runs: [DfuSectorRun]

    public var totalSize: Int { runs.reduce(0) { $0 + $1.totalSize } }
    public var isReadable: Bool { !runs.isEmpty && runs.allSatisfy(\.isReadable) }
    public var isWritable: Bool { runs.contains(where: \.isWritable) }
    public var runsDescription: String { runs.map(\.raw).joined(separator: ",") }
    public var isFlash: Bool { name.localizedCaseInsensitiveContains("flash") }
}

public enum DfuLayoutError: Error, Equatable, Sendable {
    case malformed(String)
}

/// Parser for DfuSe memory layout descriptors (UM0424 / AN3156). Sizes are never hardcoded per MCU:
/// they always come from the descriptor the device reports.
public enum DfuMemoryLayout {
    /// Repairs known vendor quirks (collected by Betaflight Configurator's `usbdfu.ts`).
    public static func normalize(_ descriptor: String) -> String {
        var s = descriptor.trimmingCharacters(in: .whitespacesAndNewlines)
        // Early SP Racing H7 EXST bootloader firmware reported a wrong sector list.
        if s == "@External Flash /0x90000000/1001*128Kg,3*128Kg,20*128Ka" {
            s = "@External Flash /0x90000000/998*128Kg,1*128Kg,4*128Kg,21*128Ka"
        }
        // AT32F43x: "Option byte" (singular).
        s = s.replacingOccurrences(of: "@Option byte ", with: "@Option bytes ")
        // GD32H7: "@InternalFlash" without a space.
        if s.hasPrefix("@InternalFlash") {
            s = s.replacingOccurrences(of: "@InternalFlash", with: "@Internal Flash")
        }
        return s
    }

    /// Parses a descriptor. Several regions in one string (UM32) and several address segments
    /// under one name (`/0x1FFF7800/01*048 e/0x1FFFF800/01*048 e`) are returned as separate regions.
    public static func parse(_ descriptor: String) throws -> [DfuMemoryRegion] {
        let normalized = normalize(descriptor)
        let pieces = normalized.split(separator: "@", omittingEmptySubsequences: true)
        guard !pieces.isEmpty, normalized.hasPrefix("@") else { throw DfuLayoutError.malformed(descriptor) }

        var regions: [DfuMemoryRegion] = []
        for piece in pieces {
            let parts = piece.split(separator: "/", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 3, parts.count % 2 == 1 else { throw DfuLayoutError.malformed(String(piece)) }
            let name = parts[0].split(whereSeparator: \.isWhitespace).joined(separator: " ")
            var index = 1
            while index + 1 < parts.count {
                guard let address = parseAddress(parts[index]) else { throw DfuLayoutError.malformed(parts[index]) }
                let runs = try parts[index + 1]
                    .split(separator: ",")
                    .map { try parseRun(String($0).trimmingCharacters(in: .whitespaces)) }
                guard !runs.isEmpty else { throw DfuLayoutError.malformed(parts[index + 1]) }
                regions.append(DfuMemoryRegion(name: name, startAddress: address, runs: runs))
                index += 2
            }
        }
        return regions
    }

    static func parseAddress(_ text: String) -> UInt32? {
        let hex = text.lowercased().hasPrefix("0x") ? String(text.dropFirst(2)) : text
        return UInt32(hex, radix: 16)
    }

    /// `04*016Kg`, `1000*04Kg`, `01*4096 g`, `01*048 e`.
    static func parseRun(_ text: String) throws -> DfuSectorRun {
        guard let match = text.wholeMatch(of: /(\d+)\*(\d+)\s*([KMB ]?)\s*([a-g])/) else {
            throw DfuLayoutError.malformed(text)
        }
        guard let count = Int(match.1), let size = Int(match.2) else { throw DfuLayoutError.malformed(text) }
        let multiplier: Int
        switch match.3 {
        case "K": multiplier = 1024
        case "M": multiplier = 1024 * 1024
        default: multiplier = 1
        }
        return DfuSectorRun(count: count, sectorSize: size * multiplier, attribute: Character(String(match.4)), raw: text)
    }

    /// Picks the region holding the firmware: the family's preferred region name if present,
    /// else the internal flash at 0x08000000, else the largest readable+writable flash region.
    public static func selectFirmwareRegion(_ regions: [DfuMemoryRegion], preferredName: String?) -> DfuMemoryRegion? {
        let flash = regions.filter { $0.isFlash && $0.isWritable }
        if let preferredName,
           let match = flash.first(where: { $0.name.caseInsensitiveCompare(preferredName) == .orderedSame }) {
            return match
        }
        if let main = flash.first(where: { $0.startAddress == 0x0800_0000 }) { return main }
        return flash.max { $0.totalSize < $1.totalSize }
    }
}
