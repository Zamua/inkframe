import Foundation
import Testing
@testable import InkframeCore

@Suite struct VidaBayProtocolTests {
    private let header: [UInt8] = [0x00, 0x4A, 0x00, 0x00, 0x20]

    @Test func openerCommandsAreByteForByte() {
        #expect(VidaBayProtocol.statusQuery == header + [0, 0, 0, 0, 1] + zeros(27))
        #expect(VidaBayProtocol.infoRead == header + [0x00, 0x4A, 0x01, 0x00] + zeros(28))
        #expect(VidaBayProtocol.lockIDRead(session: [0xAA, 0xBB, 0xCC, 0xDD])
            == header + [0x00, 0x4A, 0x01, 0x09, 0x00] + zeros(23) + [0xAA, 0xBB, 0xCC, 0xDD])
    }

    @Test func writeCommandsAreByteForByte() {
        #expect(VidaBayProtocol.refreshScreenOperation(session: session)
            == header + [0x00, 0x4A, 0x09, 0x00, 0x00, 0xFF] + zeros(22) + session)
        #expect(VidaBayProtocol.writeStart(packets: 223, session: session)
            == header + [0x00, 0x4A, 0x09, 0x01, 0x02, 0x00, 0xDF] + zeros(21) + session)
        let chunk = [UInt8](repeating: 0xAB, count: 181)
        let packet = VidaBayProtocol.imagePacket(index: 0x0102, chunk: chunk)
        #expect(packet == [0x00, 0x4A, 0x00, 0x00, 0xBC, 0x00, 0x4A, 0x09, 0x02, 0x01, 0x02] + chunk + [0x00])
        #expect(packet.count == 193)
        #expect(VidaBayProtocol.refresh(session: session)
            == header + [0x00, 0x4A, 0x05, 0x00] + zeros(24) + session)
    }

    @Test func everyCommandIsKnownAgainByItsFunction() {
        let chunk = zeros(181)
        let sent: [(VidaBayProtocol.Function, [UInt8])] = [
            (.statusQuery, VidaBayProtocol.statusQuery),
            (.infoRead, VidaBayProtocol.infoRead),
            (.lockIDRead, VidaBayProtocol.lockIDRead(session: session)),
            (.operation, VidaBayProtocol.refreshScreenOperation(session: session)),
            (.writeStart, VidaBayProtocol.writeStart(packets: 223, session: session)),
            (.imagePacket, VidaBayProtocol.imagePacket(index: 7, chunk: chunk)),
            (.imagePacket, VidaBayProtocol.trailingPacket(after: 223)),
            (.refresh, VidaBayProtocol.refresh(session: session)),
        ]
        for (function, command) in sent { #expect(VidaBayProtocol.function(of: command) == function) }
        #expect(Set(sent.map(\.0)) == Set(VidaBayProtocol.Function.allCases))
    }

    @Test func onlyImagePacketsHaveANumber() {
        #expect(VidaBayProtocol.packetIndex(of: VidaBayProtocol.imagePacket(index: 0x0102, chunk: zeros(181))) == 0x0102)
        #expect(VidaBayProtocol.packetIndex(of: VidaBayProtocol.trailingPacket(after: 223)) == 224)
        #expect(VidaBayProtocol.packetIndex(of: VidaBayProtocol.writeStart(packets: 223, session: session)) == nil)
    }

    @Test func otherBytesAreNoneOfOurCommands() {
        #expect(VidaBayProtocol.function(of: [0x00, 0xD1, 0x00, 0x00, 0x00]) == nil)
        #expect(VidaBayProtocol.function(of: VidaBayProtocol.body(of: VidaBayProtocol.infoRead)) == nil)
        #expect(VidaBayProtocol.function(of: []) == nil)
        #expect(VidaBayProtocol.body(of: [0x00, 0xD1, 0x00, 0x00, 0x00]) == [0x00, 0xD1, 0x00, 0x00, 0x00])
    }

    @Test func chunksCarryTheirSumAndTheLastGoesAsZerosPaddedWithFF() {
        let image = (0..<40_000).map { UInt8(truncatingIfNeeded: $0 * 7 + $0 / 251) }
        let chunks = VidaBayProtocol.chunks(image)
        #expect(chunks.count == 223)
        #expect(chunks.allSatisfy { $0.count == 181 })
        for (number, chunk) in chunks.dropLast().enumerated() {
            let data = Array(image[number * 180..<(number + 1) * 180])
            #expect(Array(chunk.prefix(180)) == data)
            #expect(chunk[180] == data.reduce(0, &+))
        }
        #expect(chunks.last == zeros(40) + [UInt8](repeating: 0xFF, count: 140) + [0x74])
    }

    @Test func aLastChunkOfExactly180BytesGoesAsZerosWithoutASum() {
        let image = [UInt8](repeating: 0x01, count: 360)
        #expect(VidaBayProtocol.chunks(image) == [[UInt8](repeating: 0x01, count: 180) + [0xB4], zeros(180)])
    }
}

@Suite struct VidaBayReplyTests {
    @Test func theStatusWordIsJoinedBackAndOffsetsSkipTwoBytes() {
        let reply = VidaBayReply(APDUResponse(data: Data([0x90, 0x00, 0x01, 0x02, 0x03, 0x04]), sw1: 0x05, sw2: 0x06))
        #expect(reply.raw == [0x90, 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06])
        #expect(reply.payload == [0x01, 0x02, 0x03, 0x04, 0x05, 0x06])
        #expect(reply.session == [0x03, 0x04, 0x05, 0x06])
        #expect(reply.payload(4, 3) == nil)
        #expect(VidaBayReply(APDUResponse(data: Data([0x01, 0x02]), sw1: 0x90, sw2: 0x00)).session == nil)
    }

    @Test(arguments: [
        ("90 00 01 02", UInt8(0x05), UInt8(0x06), true),
        ("01 02", 0x90, 0x00, true),
        ("01 90 00 02", 0x6A, 0x81, false),
        ("", 0x6D, 0x00, false),
    ])
    func successMayComeFirstOrLast(data: String, sw1: UInt8, sw2: UInt8, carries: Bool) throws {
        #expect(VidaBayReply(try reply(data, sw1, sw2).get()).carriesSuccess == carries)
    }

    @Test func writeRepliesAreReadAtTheProtocolsOffsets() throws {
        let packet = VidaBayReply(try asks([0x09, 0x02], for: 0x0123, status: 0x05).get())
        #expect(packet.acknowledged)
        #expect(packet.function == [0x09, 0x02])
        #expect(packet.status == 0x05)
        #expect(packet.nextIndex == 0x0123)
        #expect(VidaBayReply(try reply("50 20 90").get()).nextIndex == nil)
        #expect(!VidaBayReply(try reply("50 20 6A 81 09 02").get()).acknowledged)
    }

    @Test func theInfoReadGivesFirmwareScreenAndSession() throws {
        let info = try #require(VidaBayInfo(VidaBayReply(try infoReply(size: [0x00, 0xF0, 0x01, 0xA0]).get())))
        #expect(info.firmware == "SN3G-31-V103")
        #expect(info.width == 240 && info.height == 416)
        #expect(info.screen == "240 x 416")
        #expect(info.session == session)
        #expect(VidaBayInfo(VidaBayReply(try reply("50 20 90 00 01 00 03 00 53 4E").get())) == nil)
    }

    @Test(arguments: [
        ("SN3G-31-V103", 103, false),
        ("SN3H-G-31-V100", 100, false),
        ("SN3G-31-V500", 500, false),
        ("SN3G-31-V501", 501, true),
        ("SN3G-31-v 612", 612, true),
        ("SN3G-31-V601\u{0}?", 601, true),
        ("SN3G-31-V601-X", 601, true),
        ("SN60-1-V9999", 9999, true),
        ("SN3G-31-Vxyz", nil, false),
        ("", nil, false),
    ] as [(String, Int?, Bool)])
    func theFirmwareVersionDecidesTheTrailingPacket(firmware: String, version: Int?, trailing: Bool) throws {
        let info = try #require(VidaBayInfo(VidaBayReply(try infoReply(firmware: firmware).get())))
        #expect(info.version == version)
        #expect(info.takesATrailingPacket == trailing)
    }

    @Test func theTrailingPacketIsTheNextNumberAndZeros() {
        #expect(VidaBayProtocol.trailingPacket(after: 223)
            == [0x00, 0x4A, 0x00, 0x00, 0xBC, 0x00, 0x4A, 0x09, 0x02, 0x00, 0xE0] + zeros(182))
    }

}

@Suite struct VidaBayScreenTests {
    /// The packing done literally: turn 270 degrees clockwise, then walk the
    /// turned picture column by column.
    private func turnedAndWalked(_ screen: VidaBayScreen) -> [UInt8] {
        let (width, height) = (VidaBayScreen.width, VidaBayScreen.height)
        // Turned 270 degrees clockwise: (x', y') shows the picture's (width - 1 - y', x').
        let turnedWidth = height, turnedHeight = width
        var codes: [UInt8] = []
        for column in 0..<turnedWidth {
            for row in 0..<turnedHeight {
                codes.append(screen.pixels[column * width + (width - 1 - row)].rawValue)
            }
        }
        return stride(from: 0, to: codes.count, by: 4).map {
            codes[$0] << 6 | codes[$0 + 1] << 4 | codes[$0 + 2] << 2 | codes[$0 + 3]
        }
    }

    @Test func packingIsATurnAndAColumnWalk() {
        #expect(patterned.packed == turnedAndWalked(patterned))
        #expect(patterned.packed.count == 40_000)
    }

    @Test func eachRowGoesFromRightToLeftWithTheFirstPixelHigh() {
        let marked = { (mx: Int, my: Int) in VidaBayScreen { x, y in x == mx && y == my ? .red : .white } }
        #expect(marked(399, 0).packed[0] == 0b11_01_01_01)
        #expect(marked(0, 0).packed[99] == 0b01_01_01_11)
        #expect(marked(0, 0).packed[0] == 0x55)
        #expect(marked(0, 399).packed[39_999] == 0b01_01_01_11)
    }
}
