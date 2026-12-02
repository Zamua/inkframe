import Foundation
import Testing
@testable import InkframeCore

private let apduStatus = frameReply([0x00, 0x00], data: [0x02])
private let headerlessStatus = reply("90 00 01 02 26 52 05 01")
private let deviceInfo: [UInt8] = [0x00, 0xD1, 0x00, 0x00, 0x00]

/// A driver for whatever it is told to accept; it records what it was given.
private final class StubDriver: FrameDriver, @unchecked Sendable {
    let accepts: FrameIdentity
    private(set) var given: [FrameIdentity] = []

    init(accepts: FrameIdentity) { self.accepts = accepts }

    func canWrite(_ identity: FrameIdentity) -> Bool { identity == accepts }

    func write(_ screen: VidaBayScreen, to identity: FrameIdentity, link: some FrameLink,
               deadline: ContinuousClock.Instant, onStep: @Sendable (WriteStep) async -> Void,
               pause: @Sendable (Duration) async -> Void) async -> WriteOutcome {
        given.append(identity)
        return .shown
    }
}

@Suite struct FrameSendTests {
    @Test func aHeaderlessChipGoesToTheDriverThatTakesItAfterTheStatusQueryAlone() async {
        let link = ScriptedLink([VidaBayProtocol.statusQuery: headerlessStatus])
        let headerless = StubDriver(accepts: .vidaBayHeaderless)
        let outcome = await FrameSend.run(patterned, application: VidaBayProtocol.applicationID, link: link,
                                          drivers: [VidaBayDriver(), headerless], pause: { _ in })
        #expect(outcome == .shown)
        #expect(headerless.given == [.vidaBayHeaderless])
        #expect(link.sent == [VidaBayProtocol.statusQuery])
    }

    @Test func onlyTheFirstDriverThatCanWriteGetsTheFrame() async throws {
        let link = ScriptedLink([VidaBayProtocol.statusQuery: apduStatus, VidaBayProtocol.infoRead: infoReply()])
        let info = try #require(VidaBayInfo(VidaBayReply(try infoReply().response())))
        let first = StubDriver(accepts: .vidaBay(info))
        let second = StubDriver(accepts: .vidaBay(info))
        let outcome = await FrameSend.run(patterned, application: VidaBayProtocol.applicationID, link: link,
                                          drivers: [StubDriver(accepts: .unknown), first, second], pause: { _ in })
        #expect(outcome == .shown)
        #expect(first.given == [.vidaBay(info)])
        #expect(second.given.isEmpty)
        #expect(link.sent == [VidaBayProtocol.statusQuery, VidaBayProtocol.infoRead])
    }

    @Test func withNoDriverForItTheFrameIsUnsupportedAsIdentified() async {
        let link = ScriptedLink([VidaBayProtocol.statusQuery: headerlessStatus])
        let outcome = await FrameSend.run(patterned, application: VidaBayProtocol.applicationID, link: link,
                                          pause: { _ in })
        #expect(outcome == .unsupported(.vidaBayHeaderless))
    }
}

@Suite struct FrameProbeTests {
    @Test func aFrameThatTakesAPDUsGetsTheStatusQueryTheInfoReadAndTheDeviceInfo() async {
        let link = ScriptedLink([VidaBayProtocol.statusQuery: apduStatus, VidaBayProtocol.infoRead: infoReply()])
        let steps = await FrameProbe.run(link, pause: { _ in })
        #expect(steps.map(\.command) == [VidaBayProtocol.statusQuery, VidaBayProtocol.infoRead, deviceInfo])
        #expect(link.sent == steps.map(\.command))
        let report = FrameProbe.report(steps, context: ["App 1.4.0"])
        #expect(report.contains("App 1.4.0"))
        #expect(report.contains("chip 00 00, cipher 00"))
        #expect(report.contains("firmware \"SN3G-31-V103\", screen 400 x 400, version 103"))
        #expect(report.contains("< no 90 00") == false)
        #expect(report.hasSuffix(
            "Identified as: VidaBay, APDU frames, firmware SN3G-31-V103, 400 x 400 (inkframe writes to it)"))
    }

    @Test func chip2652GetsTheInfoReadInEveryFormAPhoneCanSend() async {
        let bare = [0x00, 0x4A, 0x01, 0x00] + zeros(28)
        let link = ScriptedLink([VidaBayProtocol.statusQuery: headerlessStatus, bare: .failure(.unsendable)])
        let steps = await FrameProbe.run(link, pause: { _ in })
        #expect(steps.map(\.command) == [
            VidaBayProtocol.statusQuery,
            VidaBayProtocol.infoRead,
            bare,
            [0x00, 0x4A, 0x01, 0x00, 0x1B] + zeros(27),
            [0x00, 0x4A, 0x01, 0x00, 0x00],
            deviceInfo,
        ])
        #expect(steps[2].answer == .unsendable)
        let report = FrameProbe.report(steps)
        #expect(report.contains("chip 26 52, cipher 01"))
        #expect(report.contains("< not sent: Core NFC refused it as an APDU"))
        #expect(report.contains("(no 90 00)"))
        #expect(report.hasSuffix("Identified as: VidaBay chip 26 52, frames without the APDU header (no driver yet)"))
    }

    @Test func aStatusQueryWithoutAnAnswerStillGetsTheDeviceInfo() async {
        let link = ScriptedLink([VidaBayProtocol.statusQuery: .failure(.silent)])
        let steps = await FrameProbe.run(link, pause: { _ in })
        #expect(steps.map(\.command) == [VidaBayProtocol.statusQuery, deviceInfo])
        #expect(steps[0].answer == .silent)
        #expect(FrameProbe.report(steps).hasSuffix("Identified as: unknown (no driver)"))
    }

    @Test(arguments: [0, 2])
    func aLostLinkEndsTheProbe(at step: Int) async {
        let bare = [0x00, 0x4A, 0x01, 0x00] + zeros(28)
        let lostAt = [VidaBayProtocol.statusQuery, VidaBayProtocol.infoRead, bare][step]
        var script: [[UInt8]: FrameAnswer] = [VidaBayProtocol.statusQuery: headerlessStatus]
        script[lostAt] = .failure(.lost)
        let steps = await FrameProbe.run(ScriptedLink(script), pause: { _ in })
        #expect(steps.count == step + 1)
        #expect(steps.last?.answer == .lost)
    }

    @Test func aScreenOfAnotherSizeIsReportedAsNotWritten() {
        let info = VidaBayInfo(VidaBayReply(try! infoReply(size: [0x00, 0xF0, 0x01, 0xA0]).response()))!
        #expect(FrameProbe.describe(.vidaBay(info))
            == "VidaBay, APDU frames, firmware SN3G-31-V103, 240 x 416 (inkframe does not write to it)")
    }
}
