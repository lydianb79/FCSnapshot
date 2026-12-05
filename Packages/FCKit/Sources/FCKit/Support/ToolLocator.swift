import Foundation

public enum ExternalTool: String, CaseIterable, Sendable, Codable {
    case dfuUtil = "dfu-util"
    case picotool = "picotool"

    public var installCommand: String { "brew install \(rawValue)" }

    public var purpose: String {
        switch self {
        case .dfuUtil: "Reads and writes STM32, AT32, APM32, GD32 and other DFU-based flight controllers."
        case .picotool: "Reads and writes RP2350-based flight controllers in BOOTSEL mode."
        }
    }
}

/// Finds external tools in a user-chosen folder, the Homebrew locations, or `PATH`.
public struct ToolLocator: Sendable {
    public var customDirectory: URL?

    public init(customDirectory: URL? = nil) {
        self.customDirectory = customDirectory
    }

    public static let standardDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]

    public func locate(_ tool: ExternalTool) -> URL? {
        var candidates: [URL] = []
        if let customDirectory {
            candidates.append(customDirectory.appending(path: tool.rawValue))
        }
        candidates += Self.standardDirectories.map { URL(filePath: $0).appending(path: tool.rawValue) }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        candidates += path.split(separator: ":").map { URL(filePath: String($0)).appending(path: tool.rawValue) }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public func require(_ tool: ExternalTool) throws -> URL {
        guard let url = locate(tool) else { throw FCError.toolMissing(tool.rawValue) }
        return url
    }
}
