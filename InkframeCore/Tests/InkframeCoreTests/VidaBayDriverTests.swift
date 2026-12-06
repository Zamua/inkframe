import Foundation
import Testing
@testable import InkframeCore

/// The frame as docs/protocol.md describes it: it answers the opener, asks
/// for each packet in turn and finishes a refresh on the third poll. Each
/// part can be replaced.
private final class ModelFrame: FrameLink, @unchecked Sendable {
    var status = frameReply([0x00, 0x00], data: [0x02])
    var info = infoReply()
    var lockID = frameReply([0x01, 0x09], data: Array(1...12))
    var operation = frameReply([0x09, 0x00])
    var start = asks([0x09, 0x01], for: 1)
    /// The reply to packet `index` on its `attempt`th sending (from 1).
    var packet: (_ index: Int, _ attempt: Int) -> FrameAnswer = { index, _ in asks([0x09, 0x02], for: index + 1) }
    var refresh: (_ poll: Int) -> FrameAnswer = { poll in
        poll < 3 ? frameReply([0x05, 0x00]) : frameReply([0x09, 0x03])
    }

    /// How many times each command goes unanswered before it gets its reply.
    var silentFor: [[UInt8]: Int] = [:]

    private let lock = NSLock()
    private(set) var sent: [[UInt8]] = []
    private var attempts: [Int: Int] = [:]
    private var polls = 0

    func transmit(_ command: [UInt8]) async throws -> APDUResponse {
        let answer = lock.withLock { () -> FrameAnswer in
            sent.append(command)
            if let times = silentFor[command], times > 0 {
                silentFor[command] = times - 1
                return .failure(.silent)
            }
            let function = Array(command.dropFirst(5).prefix(4))
            switch command {
            case VidaBayProtocol.statusQuery: return status
            case VidaBayProtocol.infoRead: return info
            case VidaBayProtocol.lockIDRead(session: session): return lockID
            case VidaBayProtocol.refreshScreenOperation(session: session): return operation
            case _ where function == [0x00, 0x4A, 0x09, 0x01]: return start
            case _ where function == [0x00, 0x4A, 0x09, 0x02]:
                let index = Int(command[9]) << 8 | Int(command[10])
                attempts[index, default: 0] += 1
                return packet(index, attempts[index]!)
            case _ where function == [0x00, 0x4A, 0x05, 0x00]:
                polls += 1
                return refresh(polls)
            default: return reply("", 0x6D, 0x00)
            }
        }
        return try answer.response()
    }

    var packetIndices: [Int] {
        sent.filter { $0.dropFirst(5).starts(with: [0x00, 0x4A, 0x09, 0x02]) }.map { Int($0[9]) << 8 | Int($0[10]) }
    }

    var refreshCount: Int { sent.filter { $0 == VidaBayProtocol.refresh(session: session) }.count }
}

/// Records each pause and each step, with how many commands went before it.
private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var pauses: [(Duration, sentBefore: Int)] = []
    private(set) var steps: [WriteStep] = []
    let frame: ModelFrame

    init(_ frame: ModelFrame) { self.frame = frame }

    func pause(_ duration: Duration) async { lock.withLock { pauses.append((duration, frame.sent.count)) } }
    func step(_ step: WriteStep) async { lock.withLock { steps.append(step) } }
}

private func write(_ frame: ModelFrame, application: String? = VidaBayProtocol.applicationID,
                   timeLimit: Duration = FrameSend.timeLimit) async -> (WriteOutcome, Log) {
    let log = Log(frame)
    let outcome = await FrameSend.run(patterned, application: application, link: frame, timeLimit: timeLimit,
                                         onStep: log.step, pause: log.pause)
    return (outcome, log)
}

private let lost: FrameAnswer = .failure(.lost)
private let silent: FrameAnswer = .failure(.silent)
private let opener = [VidaBayProtocol.statusQuery, VidaBayProtocol.infoRead]
/// Everything before the write start.
private let beforeStart = opener + [VidaBayProtocol.lockIDRead(session: session),
                                    VidaBayProtocol.refreshScreenOperation(session: session)]
private let writeStart = VidaBayProtocol.writeStart(packets: 223, session: session)

@Suite struct VidaBayDriverTests {
    @Test func sendsThePictureInOrderAndPollsUntilTheFrameSaysItIsDrawn() async {
        let frame = ModelFrame()
        let (outcome, log) = await write(frame)
        let packets = VidaBayProtocol.chunks(patterned.packed).enumerated().map {
            VidaBayProtocol.imagePacket(index: $0.offset + 1, chunk: $0.element)
        }
        let refresh = VidaBayProtocol.refresh(session: session)
        #expect(frame.sent == beforeStart + [writeStart] + packets + [refresh, refresh, refresh])
        #expect(outcome == .shown)
        #expect(log.pauses.map(\.0) == [.milliseconds(600), .milliseconds(100), .milliseconds(150),
                                         .milliseconds(150)])
        #expect(log.pauses.first?.sentBefore == 0)
        #expect(log.steps == (1...223).map { .sending($0, of: 223) } + [.refreshing])
    }

    @Test(arguments: ["SN3G-31-V104", "SN3H-G-31-V100", "SN3G-31-V500", "SN60-1-V104", "SN3H-W-V120", "Not a version", ""])
    func anyFirmwareWithA400By400ScreenGetsThePictureAsItIs(firmware: String) async {
        let frame = ModelFrame()
        frame.info = infoReply(firmware: firmware)
        let (outcome, _) = await write(frame)
        #expect(outcome == .shown)
        #expect(frame.sent.contains(writeStart))
        #expect(frame.packetIndices == Array(1...223))
    }

    @Test(arguments: [[UInt8]([0x00, 0xF0, 0x01, 0xA0]), [0x01, 0x90, 0x01, 0x2C], [0x00, 0x00, 0x00, 0x00]])
    func anotherScreenSizeGetsNothingPastTheInfoRead(size: [UInt8]) async {
        let frame = ModelFrame()
        frame.info = infoReply(size: size)
        let (outcome, _) = await write(frame)
        #expect(frame.sent == opener)
        guard case let .unsupported(.vidaBay(info)) = outcome else {
            Issue.record("expected the frame's info back, got \(outcome)")
            return
        }
        #expect(info.width == Int(size[0]) << 8 | Int(size[1]) && info.height == Int(size[2]) << 8 | Int(size[3]))
        #expect(info.firmware == "SN3G-31-V103")
    }

    @Test func firmwareFrom501GetsATrailingPacketOfZerosBeforeTheRefresh() async throws {
        let frame = ModelFrame()
        frame.info = infoReply(firmware: "SN3G-31-V501")
        let (outcome, log) = await write(frame)
        #expect(outcome == .shown)
        #expect(frame.packetIndices == Array(1...224))
        let trailing = try #require(frame.sent.firstIndex(of: VidaBayProtocol.trailingPacket(after: 223)))
        #expect(frame.sent[trailing - 1] == VidaBayProtocol.imagePacket(
            index: 223, chunk: VidaBayProtocol.chunks(patterned.packed)[222]))
        #expect(frame.sent[trailing + 1] == VidaBayProtocol.refresh(session: session))
        #expect(log.steps == (1...223).map { .sending($0, of: 223) } + [.refreshing])
    }

    @Test(arguments: [silent, reply("", 0x6A, 0x81), asks([0x09, 0x02], for: 1)])
    func theTrailingPacketsReplyIsNotJudged(answer: FrameAnswer) async {
        let frame = ModelFrame()
        frame.info = infoReply(firmware: "SN3G-31-V501")
        frame.packet = { index, _ in index == 224 ? answer : asks([0x09, 0x02], for: index + 1) }
        let (outcome, _) = await write(frame)
        #expect(outcome == .shown)
    }

    @Test func aLinkLostOnTheTrailingPacketStopsTheWriteWithNoRefresh() async {
        let frame = ModelFrame()
        frame.info = infoReply(firmware: "SN3G-31-V501")
        frame.packet = { index, _ in index == 224 ? lost : asks([0x09, 0x02], for: index + 1) }
        let (outcome, _) = await write(frame)
        #expect(outcome == .interrupted)
        #expect(frame.refreshCount == 0)
    }


    @Test(arguments: [nil, "A000000003"])
    func anotherApplicationGetsNothingAndNoPause(application: String?) async {
        let frame = ModelFrame()
        let (outcome, log) = await write(frame, application: application)
        #expect(frame.sent.isEmpty)
        #expect(log.pauses.isEmpty)
        #expect(outcome == .unsupported(.unknown))
    }

    @Test(arguments: [
        (reply("", 0x6D, 0x00), WriteOutcome.unsupported(.unknown)),
        (reply("50 20 90 00"), .unsupported(.unknown)),
        (reply("90 00 01 02 26 52 05 01"), .unsupported(.vidaBayHeaderless)),
        (reply("90 00 01 02 26 52"), .unsupported(.vidaBayHeaderless)),
        (lost, .interrupted),
    ])
    func aStatusReplyThisBuildCannotUseStopsTheOpener(status: FrameAnswer, outcome: WriteOutcome) async {
        let frame = ModelFrame()
        frame.status = status
        #expect(await write(frame).0 == outcome)
        #expect(frame.sent == [VidaBayProtocol.statusQuery])
    }

    @Test func aStatusReplyWithSuccessFirstIsReadLikeOneWithItLast() async {
        let frame = ModelFrame()
        frame.status = reply("90 00 01 02 12 34 05 00", 0x07, 0x08)
        #expect(await write(frame).0 == .shown)
    }

    @Test(arguments: [
        (reply("", 0x6D, 0x00), WriteOutcome.unsupported(.unknown)),
        (reply("50 20 90 00 01 00 03 00 53 4E"), .unsupported(.unknown)),
        (lost, .interrupted),
    ])
    func anInfoReplyThisBuildCannotUseStopsTheOpener(info: FrameAnswer, outcome: WriteOutcome) async {
        let frame = ModelFrame()
        frame.info = info
        #expect(await write(frame).0 == outcome)
        #expect(frame.sent == opener)
    }

    @Test(arguments: [VidaBayProtocol.statusQuery, VidaBayProtocol.infoRead])
    func aReadLeftUnansweredIsSentAgainAfterAGrowingQuietAndTheWriteGoesOn(read: [UInt8]) async {
        let frame = ModelFrame()
        frame.silentFor[read] = Unanswered.sendings - 1
        let (outcome, log) = await write(frame)
        #expect(outcome == .shown)
        #expect(frame.sent.filter { $0 == read }.count == Unanswered.sendings)
        // The quiet pause, a longer quiet before each new sending, then the write's own.
        #expect(log.pauses.map(\.0) == [.milliseconds(600), .milliseconds(500), .seconds(1), .milliseconds(1500),
                                         .milliseconds(100), .milliseconds(150), .milliseconds(150)])
    }

    @Test(arguments: [VidaBayProtocol.statusQuery, VidaBayProtocol.infoRead])
    func aReadThatStaysUnansweredInterruptsWithNothingWritten(read: [UInt8]) async {
        let frame = ModelFrame()
        frame.silentFor[read] = .max
        #expect(await write(frame).0 == .interrupted)
        #expect(frame.sent.last == read)
        #expect(frame.sent.filter { $0 == read }.count == Unanswered.sendings)
        #expect(frame.sent.allSatisfy(opener.contains))
    }

    @Test(arguments: [lost, reply("", 0x69, 0x82)])
    func aLockIDReadRefusedOrLostInterruptsBeforeAnyWrite(lockID: FrameAnswer) async {
        let frame = ModelFrame()
        frame.lockID = lockID
        #expect(await write(frame).0 == .interrupted)
        #expect(frame.sent == opener + [VidaBayProtocol.lockIDRead(session: session)])
    }

    @Test(arguments: [1, 2])
    func aLockIDReadLeftUnansweredIsSentAgainUntilItIsAnswered(silences: Int) async {
        let frame = ModelFrame()
        let read = VidaBayProtocol.lockIDRead(session: session)
        frame.silentFor[read] = silences
        let (outcome, log) = await write(frame)
        #expect(outcome == .shown)
        #expect(Array(frame.sent.prefix(3 + silences)) == opener + Array(repeating: read, count: silences + 1))
        // After the quiet before the first command, a longer quiet before each new sending.
        let quiet = log.pauses.dropFirst().prefix(silences)
        #expect(quiet.map(\.0) == Array(Unanswered.quietBeforeSendingAgain.prefix(silences)))
        #expect(quiet.map(\.sentBefore) == (1...silences).map { opener.count + $0 })
    }

    @Test func aLockIDReadThatStaysUnansweredStillLeadsToTheWrite() async {
        let frame = ModelFrame()
        let read = VidaBayProtocol.lockIDRead(session: session)
        frame.lockID = silent
        #expect(await write(frame).0 == .shown)
        #expect(frame.sent.filter { $0 == read }.count == Unanswered.sendings)
        #expect(frame.sent.prefix(opener.count + Unanswered.sendings + 2)
            .suffix(2) == [VidaBayProtocol.refreshScreenOperation(session: session), writeStart])
        #expect(frame.packetIndices == Array(1...223))
    }

    @Test(arguments: [lost, reply("", 0x6A, 0x81), reply("50 20 6A 81 09 00 01 00")])
    func anOperationFrameWithoutAnAcknowledgementStopsBeforeAnyData(operation: FrameAnswer) async {
        let frame = ModelFrame()
        frame.operation = operation
        #expect(await write(frame).0 == .interrupted)
        #expect(frame.sent == beforeStart)
    }

    @Test func theOperationFramesOwnStatusIsNotJudged() async {
        let frame = ModelFrame()
        frame.operation = frameReply([0x09, 0x00], status: 0x03)
        #expect(await write(frame).0 == .shown)
    }

    @Test func theFirstPacketIsTheOneTheWriteStartNames() async {
        let frame = ModelFrame()
        frame.start = asks([0x09, 0x01], for: 5)
        #expect(await write(frame).0 == .shown)
        #expect(frame.packetIndices == Array(5...223))
    }

    @Test(arguments: [
        asks([0x09, 0x01], for: 0), asks([0x09, 0x01], for: 224), asks([0x09, 0x01], for: 1, status: 0x01),
        reply("", 0x6A, 0x81), reply("50 20 6A 81 09 01 03 00 00 01"),
    ])
    func aStartReplyWithoutAPacketToBeginWithStopsBeforeAnyData(start: FrameAnswer) async {
        let frame = ModelFrame()
        frame.start = start
        #expect(await write(frame).0 == .interrupted)
        #expect(frame.sent == beforeStart + [writeStart])
    }

    @Test func aPacketAskedForAgainIsSentAgain() async {
        let frame = ModelFrame()
        frame.packet = { index, attempt in asks([0x09, 0x02], for: index == 10 && attempt < 5 ? 10 : index + 1) }
        let (outcome, log) = await write(frame)
        #expect(frame.packetIndices == Array(1...9) + Array(repeating: 10, count: 5) + Array(11...223))
        #expect(log.steps.filter { $0 == .sending(10, of: 223) }.count == 5)
        #expect(outcome == .shown)
    }

    @Test(arguments: [(7, Array(1...5) + Array(7...223)), (4, Array(1...5) + Array(4...223))])
    func theFrameNamesEachPacketItWants(next: Int, sent: [Int]) async {
        let frame = ModelFrame()
        frame.packet = { index, attempt in asks([0x09, 0x02], for: index == 5 && attempt == 1 ? next : index + 1) }
        #expect(await write(frame).0 == .shown)
        #expect(frame.packetIndices == sent)
    }

    @Test func aFrameThatKeepsAskingForTheSamePacketIsStopped() async {
        let frame = ModelFrame()
        frame.packet = { index, _ in asks([0x09, 0x02], for: index == 10 ? 10 : index + 1) }
        #expect(await write(frame).0 == .interrupted)
        #expect(frame.packetIndices.count == VidaBayDriver.maxSendingsPerPacket * 223)
        #expect(frame.refreshCount == 0)
    }

    @Test func aPacketReplysStatusIsNotJudged() async {
        let frame = ModelFrame()
        frame.packet = { index, _ in
            index == 100 ? reply("50 20 6A 81 09 02 03 01 00 65", 0x6A, 0x81) : asks([0x09, 0x02], for: index + 1)
        }
        #expect(await write(frame).0 == .shown)
        #expect(frame.packetIndices == Array(1...223))
    }

    @Test(arguments: [lost, reply("", 0x6A, 0x81), reply("50 20 90 00 09 02"), asks([0x09, 0x02], for: 0)])
    func aPacketWithoutAUsableReplyStopsTheWriteWithNoRefresh(answer: FrameAnswer) async {
        let frame = ModelFrame()
        frame.packet = { index, _ in index == 100 ? answer : asks([0x09, 0x02], for: index + 1) }
        let (outcome, log) = await write(frame)
        #expect(outcome == .interrupted)
        #expect(frame.packetIndices == Array(1...100))
        #expect(frame.refreshCount == 0)
        #expect(!log.steps.contains(.refreshing))
    }

    @Test func aPacketLeftUnansweredIsSentAgainAndTheFramesReplyDecidesWhatFollows() async {
        let frame = ModelFrame()
        let last = Unanswered.sendings
        frame.packet = { index, attempt in
            index == 100 && attempt < last ? silent : asks([0x09, 0x02], for: index + 1)
        }
        let (outcome, log) = await write(frame)
        #expect(outcome == .shown)
        #expect(frame.packetIndices == Array(1...100) + Array(repeating: 100, count: last - 1) + Array(101...223))
        // Sent again by the phone, not asked for by the frame: one step.
        #expect(log.steps.filter { $0 == .sending(100, of: 223) }.count == 1)
        // The quiet pause, a longer quiet before each new sending, then the refresh's own.
        #expect(log.pauses.map(\.0) == [.milliseconds(600), .milliseconds(500), .seconds(1), .milliseconds(1500),
                                         .milliseconds(100), .milliseconds(150), .milliseconds(150)])
    }

    @Test func aPacketThatStaysUnansweredStopsTheWriteWithNoRefresh() async {
        let frame = ModelFrame()
        frame.packet = { index, _ in index == 100 ? silent : asks([0x09, 0x02], for: index + 1) }
        let (outcome, log) = await write(frame)
        #expect(outcome == .interrupted)
        #expect(frame.packetIndices == Array(1...99)
            + Array(repeating: 100, count: Unanswered.sendings))
        #expect(frame.refreshCount == 0)
        #expect(!log.steps.contains(.refreshing))
    }

    @Test func anOperationFrameLeftUnansweredOnceIsSentAgain() async {
        let frame = ModelFrame()
        frame.silentFor[VidaBayProtocol.refreshScreenOperation(session: session)] = 1
        #expect(await write(frame).0 == .shown)
        #expect(frame.sent.prefix(5) == ArraySlice(beforeStart + [VidaBayProtocol.refreshScreenOperation(session: session)]))
    }

    @Test func theLastPacketMayBeAnsweredWithAnyIndexPastTheEnd() async {
        let frame = ModelFrame()
        frame.packet = { index, _ in asks([0x09, 0x02], for: index == 223 ? 0xFFFF : index + 1) }
        #expect(await write(frame).0 == .shown)
        #expect(frame.refreshCount == 3)
    }

    @Test func aRefreshDoneWithAnotherStatusIsUnconfirmed() async {
        let frame = ModelFrame()
        frame.refresh = { _ in frameReply([0x09, 0x03], status: 0x02) }
        #expect(await write(frame).0 == .unconfirmed)
    }

    @Test func shortRepliesKeepThePollGoingAndPollingStopsAtTheLimit() async {
        let frame = ModelFrame()
        frame.refresh = { poll in poll == 1 ? reply("50 20") : frameReply([0x05, 0x00]) }
        #expect(await write(frame).0 == .unconfirmed)
        #expect(frame.refreshCount == VidaBayDriver.maxRefreshPolls)
    }

    @Test func aLinkLostWhilePollingIsUnconfirmed() async {
        let frame = ModelFrame()
        frame.refresh = { poll in poll == 2 ? lost : frameReply([0x05, 0x00]) }
        #expect(await write(frame).0 == .unconfirmed)
        #expect(frame.refreshCount == 2)
    }

    @Test func anUnansweredPollIsAskedAgainWithTheSessionOpen() async {
        let frame = ModelFrame()
        frame.refresh = { poll in poll == 1 ? silent : frameReply([0x09, 0x03]) }
        let (outcome, log) = await write(frame)
        #expect(outcome == .shown)
        #expect(frame.refreshCount == 2)
        #expect(log.pauses.last?.0 == .milliseconds(150))
    }

    @Test func theRefreshAlwaysGoesButNoPollFollowsPastTheTimeLimit() async {
        let frame = ModelFrame()
        frame.refresh = { _ in silent }
        #expect(await write(frame, timeLimit: .zero).0 == .unconfirmed)
        #expect(frame.refreshCount == 1)
    }
}

@Suite struct SendLogTests {
    /// A clock that never moves, so every exchange takes 0 ms however busy
    /// the machine running the tests is.
    static let still = ContinuousClock.now

    @Test func theReportCountsReSendsAndHidesTheLockID() async {
        let frame = ModelFrame()
        frame.packet = { index, attempt in
            switch (index, attempt) {
            case (100, 1): silent
            case (150, 1): asks([0x09, 0x02], for: 150)
            default: asks([0x09, 0x02], for: index + 1)
            }
        }
        let link = RecordingLink(frame, now: { Self.still })
        let outcome = await FrameSend.run(patterned, application: VidaBayProtocol.applicationID, link: link,
                                          pause: { _ in })
        #expect(outcome == .shown)
        #expect(link.exchanges.map(\.command) == frame.sent)
        let report = SendLog.report(link.exchanges, outcome: outcome, context: ["App 1.4.1"])
        #expect(report.contains("App 1.4.1\nFrame: firmware SN3G-31-V103, 400 x 400\nOutcome: shown"))
        #expect(report.contains("Packets: 225 sent, up to packet 223; asked for again by the frame 1, "
            + "sent again after no answer 1"))
        #expect(report.contains("Unanswered: 1, link lost: 0"))
        #expect(report.contains("3. Lock ID read: 50 20 90 00 01 09 0D 00 (lock ID not shown)"))
        #expect(!report.contains("0A 0B 0C"))
        #expect(report.contains("... \(link.exchanges.count - 24) more exchanges ..."))
        #expect(report.hasSuffix("Refresh: 50 20 90 00 09 03 01 00 00 00 00 00 ... 90 00 (0 ms)"))
    }

    @Test func eachAnswerAndOutcomeHasItsOwnWords() throws {
        let exchanges = [
            SendLog.Exchange(command: VidaBayProtocol.statusQuery, answer: .reply(try reply("01 02").response()),
                             elapsed: .milliseconds(3)),
            SendLog.Exchange(command: VidaBayProtocol.infoRead, answer: .silent, elapsed: .milliseconds(1300)),
            SendLog.Exchange(command: [0x00, 0xD1, 0x00, 0x00, 0x00], answer: .unsendable, elapsed: .zero),
        ]
        let report = SendLog.report(exchanges, outcome: .unconfirmed)
        #expect(report.contains("Outcome: unconfirmed (refresh sent, never reported done)"))
        #expect(report.contains("Unanswered: 1, link lost: 0"))
        #expect(report.contains("1. Status query: 01 02 90 00 (3 ms)"))
        #expect(report.contains("2. Info read: no answer: the frame stayed connected (1300 ms)"))
        #expect(report.contains("3. 00 D1 00 00: not sent: Core NFC refused it as an APDU (0 ms)"))
        #expect(SendLog.report([], outcome: .unsupported(.vidaBayHeaderless)).contains(
            "Outcome: unsupported: VidaBay chip 26 52, frames without the APDU header (no driver yet)"))
    }

    @Test func aFrameNoDriverCanWriteGetsNoCommand() async {
        let frame = ModelFrame()
        let outcome = await VidaBayDriver().write(patterned, to: .vidaBayHeaderless, link: frame,
                                                  deadline: .now + .seconds(60), onStep: { _ in }, pause: { _ in })
        #expect(outcome == .unsupported(.vidaBayHeaderless))
        #expect(frame.sent.isEmpty)
    }

    @Test func aShortSendIsShownWhole() async {
        let frame = ModelFrame()
        frame.status = lost
        let link = RecordingLink(frame, now: { Self.still })
        let outcome = await FrameSend.run(patterned, application: VidaBayProtocol.applicationID, link: link,
                                          pause: { _ in })
        let report = SendLog.report(link.exchanges, outcome: outcome)
        #expect(report.hasSuffix("Outcome: interrupted (stopped before the refresh)\nExchanges: 1, 0 ms on the link\n"
            + "Unanswered: 0, link lost: 1\n\n1. Status query: link lost (0 ms)"))
        #expect(!report.contains("Frame:"))
    }
}
