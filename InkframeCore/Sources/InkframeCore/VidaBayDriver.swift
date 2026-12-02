import Foundation

/// Writes one picture to a frame that takes VidaBay's `00 4A` frames inside
/// APDUs, after `FrameDetector` has read its status and info
/// (docs/protocol.md).
///
/// 1. The lock ID read, which the protocol expects before every operation.
/// 2. The "refresh screen" operation frame and the write start. The start's
///    reply must ask for packet 1.
/// 3. The packets in order. Each reply must ask for the next packet; the frame
///    may ask for the same one again, at most twice in a row. A command the
///    frame leaves unanswered (it stayed connected, but did not answer in
///    time) is sent again, and its reply decides what comes next: a frame
///    that took the packet asks for the one after it. Anything else, or a
///    lost link, stops the write with no refresh. Firmware that takes it
///    gets a trailing packet of zeros, and firmware that repeats the middle of
///    the picture gets it repeated (`VidaBayInfo`).
/// 4. After the last packet, the refresh, sent again every 150 ms until the
///    frame reports it done (`09 03`). A frame that stays connected but does
///    not answer in time is asked again, as long as the deadline allows.
///
/// The screen cannot change before the refresh. No key, lock ID or setting is
/// ever written.
public struct VidaBayDriver: FrameDriver {
    public static let maxResendsInARow = 2
    /// Sendings of one write command, the first included, while the frame
    /// leaves it unanswered.
    public static let triesWhenUnanswered = 3
    public static let pauseBeforeSendingAgain: Duration = .milliseconds(150)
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
            guard case let .reply(lockID) = await link.answer(to: VidaBayProtocol.lockIDRead(session: info.session)),
                  VidaBayReply(lockID).carriesSuccess else { throw Interrupted() }
            let image = info.repeatsTheMiddle ? VidaBayProtocol.repeatingTheMiddle(screen.packed) : screen.packed
            try await transfer(VidaBayProtocol.chunks(image), info: info, link: link, onStep: onStep, pause: pause)
            await pause(Self.pauseBeforeRefresh)
            await onStep(.refreshing)
            return await refresh(session: info.session, link: link, deadline: deadline, pause: pause)
        } catch {
            return .interrupted
        }
    }

    /// Stops a write before the refresh.
    private struct Interrupted: Error {}

    /// Past the opener, anything but an acknowledged reply stops the write.
    private func writeReply(_ command: [UInt8], _ link: some FrameLink,
                            pause: @Sendable (Duration) async -> Void) async throws(Interrupted) -> VidaBayReply {
        let answer = await link.answer(to: command, tries: Self.triesWhenUnanswered,
                                       pausing: Self.pauseBeforeSendingAgain, pause: pause)
        guard case let .reply(response) = answer, response.status.isSuccess else { throw Interrupted() }
        let reply = VidaBayReply(response)
        guard reply.acknowledged else { throw Interrupted() }
        return reply
    }

    private func transfer(_ chunks: [[UInt8]], info: VidaBayInfo, link: some FrameLink,
                          onStep: @Sendable (WriteStep) async -> Void,
                          pause: @Sendable (Duration) async -> Void) async throws(Interrupted) {
        let session = info.session
        // The operation frame's own status is not judged: only its 90 00.
        _ = try await writeReply(VidaBayProtocol.refreshScreenOperation(session: session), link, pause: pause)
        let count = chunks.count
        let start = try await writeReply(VidaBayProtocol.writeStart(packets: count, session: session), link,
                                         pause: pause)
        guard start.status == 0x00, start.nextIndex == 1 else { throw Interrupted() }

        var index = 1
        var resendsInARow = 0
        while index <= count {
            await onStep(.sending(index, of: count))
            let packet = VidaBayProtocol.imagePacket(index: index, chunk: chunks[index - 1])
            let reply = try await writeReply(packet, link, pause: pause)
            guard let next = reply.nextIndex else { throw Interrupted() }
            // After the last packet the frame may ask for any packet past the end.
            if index == count ? next > count : next == index + 1 {
                index += 1
                resendsInARow = 0
            } else if next == index, resendsInARow < Self.maxResendsInARow {
                resendsInARow += 1
            } else {
                throw Interrupted()
            }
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
