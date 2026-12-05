import Foundation
import Testing
@testable import FCKit

@Suite("MSP frame encoding and decoding")
struct MSPCodecTests {
    @Test func encodesV1Request() {
        // MSP_API_VERSION: $M< len=0 cmd=1 checksum=0^1
        #expect(MSPCodec.encodeV1(command: 1) == Data([0x24, 0x4D, 0x3C, 0x00, 0x01, 0x01]))
    }

    @Test func encodesV1WithPayload() {
        // MSP_REBOOT with payload [1]: checksum = 1 ^ 68 ^ 1 = 68
        #expect(MSPCodec.encodeV1(command: 68, payload: Data([1])) == Data([0x24, 0x4D, 0x3C, 0x01, 0x44, 0x01, 0x44]))
    }

    @Test func crc8DvbS2KnownValue() {
        // CRC-8/DVB-S2 check value for "123456789" is 0xBC.
        #expect(Data("123456789".utf8).reduce(0, MSPCodec.crc8DvbS2) == 0xBC)
    }

    @Test func encodesV2Request() {
        let frame = MSPCodec.encodeV2(command: 0x300C)
        #expect(Array(frame.prefix(8)) == [0x24, 0x58, 0x3C, 0x00, 0x0C, 0x30, 0x00, 0x00])
        #expect(frame.last == [0x00, 0x0C, 0x30, 0x00, 0x00].reduce(0, MSPCodec.crc8DvbS2))
    }

    @Test func requestUsesV1BelowCommand255AndV2Above() {
        #expect(MSPCodec.encodeRequest(command: 2).starts(with: Data("$M<".utf8)))
        #expect(MSPCodec.encodeRequest(command: 0x300C).starts(with: Data("$X<".utf8)))
    }

    @Test(arguments: [MSPVersion.v1, .v2])
    func roundTripsThroughParser(version: MSPVersion) {
        let message = MSPMessage(command: 4, payload: Data("S405hello".utf8), direction: .response, version: version)
        var parser = MSPParser()
        #expect(parser.feed(MSPCodec.encode(message)) == [message])
    }

    @Test func parserResyncsAfterGarbageAndSplitInput() {
        let frame = MSPCodec.encode(MSPMessage(command: 2, payload: Data("BTFL".utf8), direction: .response, version: .v1))
        var parser = MSPParser()
        var stream = Data("# garbage $$M".utf8) + frame
        var messages: [MSPMessage] = []
        while !stream.isEmpty {
            let chunk = stream.prefix(3)
            stream.removeFirst(chunk.count)
            messages += parser.feed(Data(chunk))
        }
        #expect(messages.map(\.payload) == [Data("BTFL".utf8)])
    }

    @Test func parserRejectsBadChecksum() {
        var frame = MSPCodec.encode(MSPMessage(command: 3, payload: Data([4, 5, 1]), direction: .response, version: .v1))
        frame[frame.count - 1] ^= 0xFF
        var parser = MSPParser()
        #expect(parser.feed(frame).isEmpty)
        #expect(parser.checksumErrors == 1)
    }

    @Test func parsesErrorDirection() {
        var parser = MSPParser()
        let messages = parser.feed(MSPCodec.encodeV2(command: 0x300C, direction: .error))
        #expect(messages.first?.direction == .error)
    }

    @Test func parsesEmptyV1Payload() {
        var parser = MSPParser()
        #expect(parser.feed(MSPCodec.encodeV1(command: 68, direction: .response)).first?.payload == Data())
    }
}

@Suite("MSP payload decoding")
struct MSPPayloadTests {
    @Test func betaflightCalendarVersionUsesString() {
        var payload = Data([26, 12, 1, 9])
        payload.append(Data("2026.12.1".utf8))
        #expect(MSPPayload.version(payload) == "2026.12.1")
    }

    @Test func betaflightCalendarVersionWithoutString() {
        #expect(MSPPayload.version(Data([25, 12, 5])) == "2025.12.5")
    }

    @Test func classicVersion() {
        #expect(MSPPayload.version(Data([4, 5, 1])) == "4.5.1")
        #expect(MSPPayload.version(Data([7, 1, 2])) == "7.1.2")
    }

    @Test func apiVersion() {
        #expect(MSPPayload.apiVersion(Data([0, 1, 46])) == "1.46")
    }

    @Test func betaflightBoardInfo() {
        var p = Data("S405".utf8) + Data([0, 0, 2, 0b1001])
        p.append(9); p.append(Data("STM32F405".utf8))
        p.append(15); p.append(Data("SPEEDYBEEF405V4".utf8))
        p.append(4); p.append(Data("SPBE".utf8))
        p.append(Data(repeating: 0, count: 32))
        let info = MSPPayload.boardInfo(p)
        #expect(info?.boardIdentifier == "S405")
        #expect(info?.targetName == "STM32F405")
        #expect(info?.boardName == "SPEEDYBEEF405V4")
        #expect(info?.manufacturerId == "SPBE")
        #expect(info?.hasFlashBootloader == true)
    }

    @Test func inavBoardInfo() {
        var p = Data("MKF4".utf8) + Data([0, 0, 2, 0b11])
        p.append(9); p.append(Data("MATEKF405".utf8))
        let info = MSPPayload.boardInfo(p)
        #expect(info?.targetName == "MATEKF405")
        #expect(info?.boardName == "")
        #expect(info?.hasFlashBootloader == false)
    }

    @Test func buildInfoGitLengthDiffersPerVariant() {
        let bf = Data("Dec  5 2026".utf8) + Data("20:58:00".utf8) + Data("a1b2c3d".utf8) + Data([0, 0])
        #expect(MSPPayload.buildInfo(bf, variant: .betaflight)?.gitHash == "a1b2c3d")
        let inav = Data("Dec  5 2026".utf8) + Data("20:58:00".utf8) + Data("1a2b3c4d".utf8)
        #expect(MSPPayload.buildInfo(inav, variant: .inav)?.gitHash == "1a2b3c4d")
        #expect(MSPPayload.buildInfo(inav, variant: .inav)?.date == "Dec  5 2026")
    }

    @Test func mcuInfo() {
        #expect(MSPPayload.mcuInfo(Data([254, 9]) + Data("STM32H743".utf8)) == "STM32H743")
    }

    @Test func betaflightCLIVersionLine() {
        let line = "# Betaflight / STM32F405 (S405) 4.5.1 Oct  1 2024 / 12:34:56 (77d01ba) MSP API: 1.46"
        #expect(MSPPayload.betaflightCLITarget(line) == "STM32F405")
    }

    @Test func cliCleanStripsEchoAndPrompt() {
        let raw = "diff all\r\n# version\r\nset a = 1\r\n\r\n# "
        #expect(FCCLI.clean(raw, command: "diff all") == "# version\nset a = 1\n")
    }
}

@Suite("Byte queue")
struct ByteQueueTests {
    @Test func preservesOrderAndTimesOut() async throws {
        let queue = ByteQueue()
        queue.push(Data([1, 2]))
        queue.push(Data([3]))
        #expect(try await queue.pop(timeout: .milliseconds(10)) == Data([1, 2, 3]))
        await #expect(throws: SerialError.timeout) { try await queue.pop(timeout: .milliseconds(20)) }
    }

    @Test func wakesWaiterOnPush() async throws {
        let queue = ByteQueue()
        Task {
            try await Task.sleep(for: .milliseconds(20))
            queue.push(Data([42]))
        }
        #expect(try await queue.pop(timeout: .seconds(2)) == Data([42]))
    }

    @Test func throwsWhenClosed() async {
        let queue = ByteQueue()
        queue.close()
        await #expect(throws: SerialError.closed) { try await queue.pop(timeout: .seconds(1)) }
    }
}
