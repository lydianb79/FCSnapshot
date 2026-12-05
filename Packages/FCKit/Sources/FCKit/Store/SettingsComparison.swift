import Foundation

/// One setting read from CLI text: `set gyro_lpf1_static_hz = 250` in section "profile 0", a feature, a serial port line, …
public struct SettingEntry: Sendable, Equatable {
    /// Where the setting lives: "main", "profile 0", "rateprofile 1", …
    public var section: String
    /// What identifies it within the section: "gyro_lpf1_static_hz", "feature GPS", "serial 1", "aux 0", …
    public var name: String
    public var value: String
}

/// The difference of one setting between snapshot A (older/left) and B (newer/right).
public struct SettingChange: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable { case changed, onlyInA, onlyInB }
    public var section: String
    public var name: String
    public var a: String?
    public var b: String?
    public var kind: Kind
    public var id: String { "\(section)|\(name)" }
}

/// Compares two CLI settings texts (`diff all` / `dump all`) by setting, not by line.
public enum SettingsComparison {
    /// Commands whose second word (third for `resource`) identifies the entry, e.g. `serial 1 …`, `aux 0 …`.
    static let indexedCommands: Set<String> = [
        "serial", "aux", "adjrange", "rxrange", "servo", "smix", "mmix", "resource", "timer", "dma", "led", "color",
        "mode_color", "vtxtable", "logic", "gvar", "pid", "osd_layout", "beeper", "beacon", "map", "rxfail",
        "safehome", "fwapproach", "geozone", "temp_sensor", "osd_custom_elements", "programming", "vtx",
    ]

    /// Lines that carry no setting.
    static func isIgnored(_ line: String) -> Bool {
        line.isEmpty || line.hasPrefix("#") || ["batch start", "batch end", "save", "defaults nosave", "exit"].contains(line)
    }

    public static func parse(_ text: String) -> [SettingEntry] {
        var section = "main"
        var entries: [SettingEntry] = []
        for rawLine in text.replacingOccurrences(of: "\r", with: "").split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !isIgnored(line) else { continue }
            let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard let command = words.first else { continue }

            switch command {
            case "profile", "rateprofile", "battery_profile", "mixer_profile", "control_profile":
                // `profile 1` switches the section the following `set` lines belong to.
                section = words.count >= 2 ? "\(command) \(words[1])" : command
            case "set":
                // set <name> = <value>
                let body = line.dropFirst(4)
                let parts = body.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard let name = parts.first, !name.isEmpty else { continue }
                entries.append(SettingEntry(section: section, name: name, value: parts.count > 1 ? parts[1] : ""))
            case "feature":
                guard words.count >= 2 else { continue }
                let feature = words[1]
                let off = feature.hasPrefix("-")
                entries.append(SettingEntry(section: "main", name: "feature \(off ? String(feature.dropFirst()) : feature)",
                                            value: off ? "off" : "on"))
            default:
                if indexedCommands.contains(command), words.count >= 2 {
                    let keyWords = command == "resource" && words.count >= 3 ? 3 : 2
                    let name = words.prefix(keyWords).joined(separator: " ")
                    let value = words.dropFirst(keyWords).joined(separator: " ")
                    entries.append(SettingEntry(section: "main", name: name, value: value))
                } else if words.count >= 2 {
                    // e.g. "board_name X", "mixer QUADX", "name MyQuad": command is the name.
                    entries.append(SettingEntry(section: "main", name: command, value: words.dropFirst().joined(separator: " ")))
                } else {
                    entries.append(SettingEntry(section: "main", name: command, value: ""))
                }
            }
        }
        return entries
    }

    /// Settings that differ, in the order they appear (A's order, then additions from B).
    public static func compare(_ a: String, _ b: String) -> [SettingChange] {
        let entriesA = parse(a)
        let entriesB = parse(b)
        func key(_ e: SettingEntry) -> String { "\(e.section)|\(e.name)" }
        var valuesA: [String: String] = [:]
        for e in entriesA { valuesA[key(e)] = e.value }
        var valuesB: [String: String] = [:]
        for e in entriesB { valuesB[key(e)] = e.value }

        var changes: [SettingChange] = []
        var seen = Set<String>()
        for e in entriesA where seen.insert(key(e)).inserted {
            let va = valuesA[key(e)]!
            if let vb = valuesB[key(e)] {
                if va != vb { changes.append(SettingChange(section: e.section, name: e.name, a: va, b: vb, kind: .changed)) }
            } else {
                changes.append(SettingChange(section: e.section, name: e.name, a: va, b: nil, kind: .onlyInA))
            }
        }
        for e in entriesB where seen.insert(key(e)).inserted {
            changes.append(SettingChange(section: e.section, name: e.name, a: nil, b: valuesB[key(e)]!, kind: .onlyInB))
        }
        return changes
    }

    /// One line of a plain text comparison.
    public struct TextLine: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Equatable { case same, removed, added }
        public var id: Int
        public var text: String
        public var kind: Kind
    }

    /// Line-by-line comparison (unified view), ignoring blank lines.
    public static func textDiff(_ a: String, _ b: String) -> [TextLine] {
        func lines(_ s: String) -> [String] {
            s.replacingOccurrences(of: "\r", with: "").split(separator: "\n").map { String($0) }
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        let la = lines(a), lb = lines(b)
        let diff = lb.difference(from: la)
        var removedAt = Set<Int>(), insertedAt = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removedAt.insert(offset)
            case .insert(let offset, _, _): insertedAt.insert(offset)
            }
        }
        var result: [TextLine] = []
        var i = 0, j = 0
        while i < la.count || j < lb.count {
            if i < la.count, removedAt.contains(i) {
                result.append(TextLine(id: result.count, text: la[i], kind: .removed)); i += 1
            } else if j < lb.count, insertedAt.contains(j) {
                result.append(TextLine(id: result.count, text: lb[j], kind: .added)); j += 1
            } else {
                if j < lb.count { result.append(TextLine(id: result.count, text: lb[j], kind: .same)) }
                i += 1; j += 1
            }
        }
        return result
    }
}
