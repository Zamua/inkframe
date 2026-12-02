import Foundation

/// Where a write is, for the progress the app shows.
public enum WriteStep: Sendable, Equatable {
    /// Packet `index` of `count` is going out (counted from 1). A packet the
    /// frame asks for again is reported again.
    case sending(Int, of: Int)
    /// Every packet went in and the redraw was asked for.
    case refreshing
}

/// What a write came to.
public enum WriteOutcome: Sendable, Equatable {
    /// The frame reported the new picture drawn.
    case shown
    /// Every packet went in and the refresh was sent, but the frame did not
    /// report it done: the picture may or may not have changed.
    case unconfirmed
    /// Nothing was written: the frame did not answer the opener as a Snap
    /// does (`screen` nil), or it reported a screen size this build cannot
    /// draw for, given here as the frame reported it.
    case unsupported(screen: String?)
    /// The write stopped before the refresh (most often the phone moved), so
    /// the picture did not change.
    case interrupted
}

/// Writes one picture to the frame and redraws it (docs/protocol.md).
///
/// 1. Only a tag that selected the frame's application gets any command.
/// 2. The opener: a quiet pause, the status query and the info read. Nothing
///    more unless the info read reports a 400 x 400 screen; the firmware is
///    not checked. Then the lock ID read, which the protocol expects before
///    every operation.
/// 3. The "refresh screen" operation frame and the write start. The start's
///    reply must ask for packet 1.
/// 4. The packets in order. Each reply must ask for the next packet; the frame
///    may ask for the same one again, at most twice in a row. Anything else,
///    or a lost link, stops the write with no refresh. Firmware that takes it
///    gets a trailing packet of zeros, and firmware that repeats the middle of
///    the picture gets it repeated (`VidaBayInfo`).
/// 5. After the last packet, the refresh, sent again every 150 ms until the
///    frame reports it done (`09 03`). A frame that stays connected but does
///    not answer in time is asked again, as long as the time limit allows.
///
/// The screen cannot change before the refresh. No key, lock ID or setting is
/// ever written.
public enum VidaBayWrite {
    /// After connecting, before the first command.
    public static let quietBeforeFirstCommand: Duration = .milliseconds(100)
    public static let maxResendsInARow = 2
    public static let pauseBeforeRefresh: Duration = .milliseconds(100)
    public static let refreshPollInterval: Duration = .milliseconds(150)
    /// A backstop on quick polls; the time limit is what ends a slow refresh.
    public static let maxRefreshPolls = 250
    /// From the frame being found to the last refresh poll. Core NFC ends a
    /// session 60 s after the scan starts, and holding the phone in place
    /// takes some of that.
    public static let timeLimit: Duration = .seconds(50)

    /// Whether this build writes to a frame that reports `info`: only the
    /// screen size matters, since the picture is packed for 400 x 400.
    public static func supports(_ info: VidaBayInfo) -> Bool {
        info.width == VidaBayScreen.width && info.height == VidaBayScreen.height
    }

    /// Writes `screen` to the frame behind `link`. `application` is the AID
    /// Core NFC selected. `onStep` comes before `pause`, so a trailing closure
    /// is the progress callback, never the pause. The refresh itself always
    /// goes; `timeLimit` only stops further polls.
    public static func run(_ screen: VidaBayScreen, application: String?, link: some FrameLink,
                           timeLimit: Duration = VidaBayWrite.timeLimit,
                           onStep: @Sendable (WriteStep) async -> Void = { _ in },
                           pause: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) })
        async -> WriteOutcome {
        guard application?.uppercased() == VidaBayProtocol.applicationID else { return Stop.notTheFrame.outcome }
        let deadline = ContinuousClock.now + timeLimit
        do throws(Stop) {
            let info = try await open(link, pause: pause)
            let image = info.repeatsTheMiddle ? VidaBayProtocol.repeatingTheMiddle(screen.packed) : screen.packed
            try await transfer(VidaBayProtocol.chunks(image), info: info, link: link, onStep: onStep)
            await pause(pauseBeforeRefresh)
            await onStep(.refreshing)
            return await refresh(session: info.session, link: link, deadline: deadline, pause: pause)
        } catch {
            return error.outcome
        }
    }

    /// Ends a write early.
    private struct Stop: Error {
        let outcome: WriteOutcome

        static let interrupted = Stop(outcome: .interrupted)
        /// A frame that does not speak this protocol, or not as expected.
        static let notTheFrame = Stop(outcome: .unsupported(screen: nil))
    }

    private enum Answer {
        case reply(APDUResponse)
        /// The link stayed up but the frame did not answer in time.
        case silent
        case lost
    }

    private static func exchange(_ command: [UInt8], _ link: some FrameLink) async -> Answer {
        do {
            return .reply(try await link.transmit(command))
        } catch is NoResponse {
            return .silent
        } catch {
            return .lost
        }
    }

    /// The opener, then the lock ID read; returns what the info read reported.
    private static func open(_ link: some FrameLink, pause: @Sendable (Duration) async -> Void)
        async throws(Stop) -> VidaBayInfo {
        await pause(quietBeforeFirstCommand)
        let status = try await openerReply(VidaBayProtocol.statusQuery, link)
        // Chip ID (payload bytes 2 and 3) and cipher type (byte 5). The
        // headerless variant cannot be reached from Core NFC.
        guard let chip = status.payload(2, 2), status.payload(5, 1) != nil, chip != VidaBayProtocol.headerlessChip
        else { throw .notTheFrame }

        guard let info = VidaBayInfo(try await openerReply(VidaBayProtocol.infoRead, link)) else {
            throw .notTheFrame
        }
        guard supports(info) else {
            throw Stop(outcome: .unsupported(screen: info.screen))
        }

        guard case let .reply(lockID) = await exchange(VidaBayProtocol.lockIDRead(session: info.session), link),
              VidaBayReply(lockID).carriesSuccess else { throw .interrupted }
        return info
    }

    /// A lost link is an interruption; silence or a reply without `90 00` is a
    /// frame this build does not know.
    private static func openerReply(_ command: [UInt8], _ link: some FrameLink) async throws(Stop) -> VidaBayReply {
        switch await exchange(command, link) {
        case .lost: throw .interrupted
        case .silent: throw .notTheFrame
        case let .reply(response):
            let reply = VidaBayReply(response)
            guard reply.carriesSuccess else { throw .notTheFrame }
            return reply
        }
    }

    /// Past the opener, anything but an acknowledged reply stops the write.
    private static func writeReply(_ command: [UInt8], _ link: some FrameLink) async throws(Stop) -> VidaBayReply {
        guard case let .reply(response) = await exchange(command, link), response.status.isSuccess else {
            throw .interrupted
        }
        let reply = VidaBayReply(response)
        guard reply.acknowledged else { throw .interrupted }
        return reply
    }

    private static func transfer(_ chunks: [[UInt8]], info: VidaBayInfo, link: some FrameLink,
                                 onStep: @Sendable (WriteStep) async -> Void) async throws(Stop) {
        let session = info.session
        // The operation frame's own status is not judged: only its 90 00.
        _ = try await writeReply(VidaBayProtocol.refreshScreenOperation(session: session), link)
        let count = chunks.count
        let start = try await writeReply(VidaBayProtocol.writeStart(packets: count, session: session), link)
        guard start.status == 0x00, start.nextIndex == 1 else { throw .interrupted }

        var index = 1
        var resendsInARow = 0
        while index <= count {
            await onStep(.sending(index, of: count))
            let reply = try await writeReply(VidaBayProtocol.imagePacket(index: index, chunk: chunks[index - 1]), link)
            guard let next = reply.nextIndex else { throw .interrupted }
            // After the last packet the frame may ask for any packet past the end.
            if index == count ? next > count : next == index + 1 {
                index += 1
                resendsInARow = 0
            } else if next == index, resendsInARow < maxResendsInARow {
                resendsInARow += 1
            } else {
                throw .interrupted
            }
        }
        // Its reply is not judged; only a lost link stops the write.
        if info.takesATrailingPacket,
           case .lost = await exchange(VidaBayProtocol.trailingPacket(after: count), link) {
            throw .interrupted
        }
    }

    /// Sends the refresh and sends it again until the frame says the redraw is
    /// done. A reply too short to read, or none at all from a frame busy
    /// redrawing, keeps the polls going until the time limit.
    private static func refresh(session: [UInt8], link: some FrameLink, deadline: ContinuousClock.Instant,
                                pause: @Sendable (Duration) async -> Void) async -> WriteOutcome {
        let command = VidaBayProtocol.refresh(session: session)
        for number in 1...maxRefreshPolls {
            if number > 1, ContinuousClock.now >= deadline { break }
            switch await exchange(command, link) {
            case .lost:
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
            await pause(refreshPollInterval)
        }
        return .unconfirmed
    }
}
