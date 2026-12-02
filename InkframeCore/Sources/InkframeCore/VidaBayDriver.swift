import Foundation

/// Writes one picture to a frame that takes VidaBay's `00 4A` frames inside
/// APDUs, after `FrameDetector` has read its status and info
/// (docs/protocol.md).
///
/// 1. The lock ID read, which the protocol puts before every operation. Its
///    value is not used, so a frame that leaves it unanswered still gets
///    step 2.
/// 2. The "refresh screen" operation frame and the write start, whose reply
///    names the first packet the frame wants.
/// 3. The packets the frame asks for: each reply names the next one, again or
///    out of order as the frame likes, until it names one past the last. Its
///    status is not judged. A command the frame leaves unanswered (it stayed
///    connected, but did not answer in time) is sent again, and its reply
///    decides what comes next: a frame that took the packet asks for the one
///    after it. A lost link, a reply with no packet number, or more packets
///    than `maxSendingsPerPacket` times the picture's stops the write with no
///    refresh. Firmware that takes it then gets a trailing packet of zeros
///    (`VidaBayInfo`).
/// 4. After the last packet, the refresh, sent again every 150 ms until the
///    frame reports it done (`09 03`). A frame that stays connected but does
///    not answer in time is asked again, as long as the deadline allows.
///
/// The screen cannot change before the refresh. No key, lock ID or setting is
/// ever written.
public struct VidaBayDriver: FrameDriver {
    /// A backstop on a frame that keeps asking for packets again: at most
    /// this many sendings per packet of the picture, all told.
    public static let maxSendingsPerPacket = 3
    /// The quiet before each new sending of a command after the opener that
    /// the frame left unanswered, longer each time. A frame that lost the
    /// field for a moment (the phone slipped) gets time to come back, and is
    /// not asked again while it is still busy. With Core NFC's own wait of
    /// about 1.3 s per sending, a command gets about 8 s in all.
    public static let quietBeforeSendingAgain: [Duration] = [.milliseconds(500), .seconds(1), .milliseconds(1500)]
    /// Sendings of one command after the opener, the first included.
    public static var triesWhenUnanswered: Int { quietBeforeSendingAgain.count + 1 }
    public static let pauseBeforeRefresh: Duration = .milliseconds(100)
    public static let refreshPollInterval: Duration = .milliseconds(150)
    /// A backstop on quick polls; the deadline is what ends a slow refresh.
    public static let maxRefreshPolls = 250

    public init() {}

    /// Only the screen size matters: the picture is packed for 400 x 400,
    /// whatever the firmware.
    public func canWrite(_ identity: FrameIdentity) -> Bool {
        guard case let .vidaBay(info) = identity else { return false }
        return info.width == VidaBayScreen.width && info.height == VidaBayScreen.height
    }

    /// The refresh itself always goes; the deadline only stops further polls.
    public func write(_ screen: VidaBayScreen, to identity: FrameIdentity, link: some FrameLink,
                      deadline: ContinuousClock.Instant,
                      onStep: @Sendable (WriteStep) async -> Void,
                      pause: @Sendable (Duration) async -> Void) async -> WriteOutcome {
        guard canWrite(identity), case let .vidaBay(info) = identity else { return .unsupported(identity) }
        do throws(Interrupted) {
            try await readLockID(session: info.session, link: link, pause: pause)
            try await transfer(VidaBayProtocol.chunks(screen.packed), info: info, link: link, onStep: onStep,
                               pause: pause)
            await pause(Self.pauseBeforeRefresh)
            await onStep(.refreshing)
            return await refresh(session: info.session, link: link, deadline: deadline, pause: pause)
        } catch {
            return .interrupted
        }
    }

    /// Stops a write before the refresh.
    private struct Interrupted: Error {}

    /// The lock ID read, sent again while the frame leaves it unanswered.
    /// Nothing uses its value, so a frame still silent after the last sending
    /// gets the operation frame anyway, and its acknowledgement decides. A
    /// refusal or a lost link stops the write.
    private func readLockID(session: [UInt8], link: some FrameLink,
                            pause: @Sendable (Duration) async -> Void) async throws(Interrupted) {
        switch await link.answer(to: VidaBayProtocol.lockIDRead(session: session),
                                 againAfter: Self.quietBeforeSendingAgain, pause: pause) {
        case .silent: return
        case let .reply(response) where VidaBayReply(response).carriesSuccess: return
        case .reply, .lost, .unsendable: throw Interrupted()
        }
    }

    /// The reply to a write command, sent again while the frame leaves it
    /// unanswered. Anything but a reply stops the write.
    private func writeReply(_ command: [UInt8], _ link: some FrameLink,
                            pause: @Sendable (Duration) async -> Void) async throws(Interrupted) -> APDUResponse {
        let answer = await link.answer(to: command, againAfter: Self.quietBeforeSendingAgain, pause: pause)
        guard case let .reply(response) = answer else { throw Interrupted() }
        return response
    }

    /// Before the packets, only an acknowledged reply lets the write go on.
    private func acknowledgedReply(_ command: [UInt8], _ link: some FrameLink,
                                   pause: @Sendable (Duration) async -> Void) async throws(Interrupted)
        -> VidaBayReply {
        let response = try await writeReply(command, link, pause: pause)
        let reply = VidaBayReply(response)
        guard response.status.isSuccess, reply.acknowledged else { throw Interrupted() }
        return reply
    }

    private func transfer(_ chunks: [[UInt8]], info: VidaBayInfo, link: some FrameLink,
                          onStep: @Sendable (WriteStep) async -> Void,
                          pause: @Sendable (Duration) async -> Void) async throws(Interrupted) {
        let session = info.session
        // The operation frame's own status is not judged: only its 90 00.
        _ = try await acknowledgedReply(VidaBayProtocol.refreshScreenOperation(session: session), link, pause: pause)
        let count = chunks.count
        let start = try await acknowledgedReply(VidaBayProtocol.writeStart(packets: count, session: session), link,
                                                pause: pause)
        guard start.status == 0x00, var index = start.nextIndex, (1...count).contains(index) else {
            throw Interrupted()
        }

        var sendings = 0
        // The frame asks for the packets it wants; one past the last means done.
        while index <= count {
            sendings += 1
            guard sendings <= Self.maxSendingsPerPacket * count else { throw Interrupted() }
            await onStep(.sending(index, of: count))
            let packet = VidaBayProtocol.imagePacket(index: index, chunk: chunks[index - 1])
            guard let next = VidaBayReply(try await writeReply(packet, link, pause: pause)).nextIndex, next >= 1 else {
                throw Interrupted()
            }
            index = next
        }
        // Its reply is not judged; only a lost link stops the write.
        if info.takesATrailingPacket, case .lost = await link.answer(to: VidaBayProtocol.trailingPacket(after: count)) {
            throw Interrupted()
        }
    }

    /// Sends the refresh and sends it again until the frame says the redraw is
    /// done. A reply too short to read, or none at all from a frame busy
    /// redrawing, keeps the polls going until the deadline.
    private func refresh(session: [UInt8], link: some FrameLink, deadline: ContinuousClock.Instant,
                         pause: @Sendable (Duration) async -> Void) async -> WriteOutcome {
        let command = VidaBayProtocol.refresh(session: session)
        for number in 1...Self.maxRefreshPolls {
            if number > 1, ContinuousClock.now >= deadline { break }
            switch await link.answer(to: command) {
            case .lost, .unsendable:
                // The redraw may have started: only the frame can tell.
                return .unconfirmed
            case .silent:
                break
            case let .reply(response):
                let reply = VidaBayReply(response)
                if reply.function == [0x09, 0x03], let status = reply.status {
                    return status == 0x00 ? .shown : .unconfirmed
                }
            }
            await pause(Self.refreshPollInterval)
        }
        return .unconfirmed
    }
}
