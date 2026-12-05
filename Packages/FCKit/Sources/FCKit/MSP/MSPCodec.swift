import Foundation

/// MSP command IDs used by FC Snapshot, verified against Betaflight (`src/main/msp/msp_protocol.h`,
/// `msp_protocol_v2_betaflight.h`) and INAV (`src/main/msp/msp_protocol.h`).
public enum MSPCommand: UInt16, Sendable {
    case apiVersion = 1
    case fcVariant = 2
    case fcVersion = 3
    case boardInfo = 4
    case buildInfo = 5
    case reboot = 68
    /// Betaflight 2025.12+: MCU type id + name. Not implemented by INAV.
    case mcuInfo = 0x300C
}

public enum MSPDirection: Character, Sendable {
    case request = "<"
    case response = ">"
    case error = "!"
}

public enum MSPVersion: Sendable { case v1, v2 }

public struct MSPMessage: Sendable, Equatable {
    public var command: UInt16
    public var payload: Data
    public var direction: MSPDirection
    public var version: MSPVersion

    public init(command: UInt16, payload: Data = Data(), direction: MSPDirection, version: MSPVersion) {
        self.command = command
        self.payload = payload
        self.direction = direction
        self.version = version
    }
}

public enum MSPCodec {
    /// MSP v1: `$M<` len cmd payload xor-checksum.
    public static func encodeV1(command: UInt8, payload: Data = Data(), direction: MSPDirection = .request) -> Data {
        precondition(payload.count < 255, "MSP v1 payloads must be shorter than 255 bytes; use v2")
        var frame = Data("$M".utf8)
        frame.append(UInt8(direction.rawValue.asciiValue!))
        var checksum = UInt8(payload.count) ^ command
        frame.append(UInt8(payload.count))
        frame.append(command)
        for byte in payload { checksum ^= byte }
        frame.append(payload)
        frame.append(checksum)
        return frame
    }

    /// MSP v2: `$X<` flag cmd16 len16 payload crc8-dvb-s2 (CRC over flag…payload).
    public static func encodeV2(command: UInt16, payload: Data = Data(), flags: UInt8 = 0, direction: MSPDirection = .request) -> Data {
        var body = Data()
        body.append(flags)
        body.append(UInt8(command & 0xFF))
        body.append(UInt8(command >> 8))
        body.append(UInt8(payload.count & 0xFF))
        body.append(UInt8((payload.count >> 8) & 0xFF))
        body.append(payload)
        var frame = Data("$X".utf8)
        frame.append(UInt8(direction.rawValue.asciiValue!))
        frame.append(body)
        frame.append(body.reduce(0, crc8DvbS2))
        return frame
    }

    /// Encodes a request, using v1 where possible (widest firmware compatibility) and v2 otherwise.
    public static func encodeRequest(command: UInt16, payload: Data = Data()) -> Data {
        if command < 255 && payload.count < 255 {
            return encodeV1(command: UInt8(command), payload: payload)
        }
        return encodeV2(command: command, payload: payload)
    }

    public static func encode(_ message: MSPMessage) -> Data {
        switch message.version {
        case .v1: encodeV1(command: UInt8(message.command), payload: message.payload, direction: message.direction)
        case .v2: encodeV2(command: message.command, payload: message.payload, direction: message.direction)
        }
    }

    public static func crc8DvbS2(_ crc: UInt8, _ byte: UInt8) -> UInt8 {
        var crc = crc ^ byte
        for _ in 0..<8 {
            crc = (crc & 0x80) != 0 ? (crc << 1) ^ 0xD5 : crc << 1
        }
        return crc
    }
}

/// Incremental MSP v1/v2 frame decoder. Bytes that don't form a valid frame are skipped,
/// so it resynchronises after line noise or leftover CLI text.
public struct MSPParser: Sendable {
    private enum State {
        case idle, dollar, header(MSPVersion)
        case v1Length(MSPDirection), v1Command(MSPDirection, Int), v1Payload(MSPDirection, UInt8, Int)
        case v2Header(MSPDirection, [UInt8])
        case v2Payload(MSPDirection, UInt16, Int)
        case checksum(MSPDirection, MSPVersion, UInt16)
    }

    private var state: State = .idle
    private var payload = Data()
    public private(set) var checksumErrors = 0

    public init() {}

    public mutating func feed(_ data: Data) -> [MSPMessage] {
        var messages: [MSPMessage] = []
        for byte in data {
            if let message = consume(byte) { messages.append(message) }
        }
        return messages
    }

    private mutating func consume(_ byte: UInt8) -> MSPMessage? {
        switch state {
        case .idle:
            if byte == UInt8(ascii: "$") { state = .dollar }
        case .dollar:
            if byte == UInt8(ascii: "M") { state = .header(.v1) }
            else if byte == UInt8(ascii: "X") { state = .header(.v2) }
            else { state = byte == UInt8(ascii: "$") ? .dollar : .idle }
        case .header(let version):
            guard let direction = MSPDirection(rawValue: Character(UnicodeScalar(byte))) else {
                state = byte == UInt8(ascii: "$") ? .dollar : .idle
                return nil
            }
            payload.removeAll(keepingCapacity: true)
            state = version == .v1 ? .v1Length(direction) : .v2Header(direction, [])
        case .v1Length(let direction):
            state = .v1Command(direction, Int(byte))
        case .v1Command(let direction, let length):
            state = length == 0 ? .checksum(direction, .v1, UInt16(byte)) : .v1Payload(direction, byte, length)
        case .v1Payload(let direction, let command, let length):
            payload.append(byte)
            if payload.count == length { state = .checksum(direction, .v1, UInt16(command)) }
        case .v2Header(let direction, var header):
            header.append(byte)
            if header.count == 5 {
                let command = UInt16(header[1]) | UInt16(header[2]) << 8
                let length = Int(header[3]) | Int(header[4]) << 8
                payload = Data(header)  // keep header bytes for CRC; stripped below
                state = length == 0 ? .checksum(direction, .v2, command) : .v2Payload(direction, command, length)
            } else {
                state = .v2Header(direction, header)
            }
        case .v2Payload(let direction, let command, let length):
            payload.append(byte)
            if payload.count == length + 5 { state = .checksum(direction, .v2, command) }
        case .checksum(let direction, let version, let command):
            state = .idle
            switch version {
            case .v1:
                var expected = UInt8(payload.count) ^ UInt8(command)
                for b in payload { expected ^= b }
                guard expected == byte else { checksumErrors += 1; return nil }
                return MSPMessage(command: command, payload: payload, direction: direction, version: .v1)
            case .v2:
                let expected = payload.reduce(0, MSPCodec.crc8DvbS2)
                guard expected == byte else { checksumErrors += 1; return nil }
                return MSPMessage(command: command, payload: Data(payload.dropFirst(5)), direction: direction, version: .v2)
            }
        }
        return nil
    }
}
