import Foundation

/// What the read-only identification learned about a frame (`FrameDetector`).
public enum FrameIdentity: Sendable, Equatable {
    /// VidaBay's `00 4A` frames carried inside APDUs, with what its info read
    /// reported.
    case vidaBay(VidaBayInfo)
    /// VidaBay's chip `26 52`, which answers the status query but takes the
    /// later frames without the APDU header.
    case vidaBayHeaderless
    /// No answer this build knows.
    case unknown
}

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
    /// No driver in this build writes to the frame identified; nothing was
    /// written.
    case unsupported(FrameIdentity)
    /// The write stopped before the refresh (most often the phone moved), so
    /// the picture did not change.
    case interrupted
}

/// Writes pictures to one kind of frame, picked by what `FrameDetector`
/// identified.
public protocol FrameDriver: Sendable {
    /// Whether this driver writes to a frame identified as `identity`.
    func canWrite(_ identity: FrameIdentity) -> Bool

    /// Writes `screen` over the link the identification used, picking up
    /// where it stopped. Polls stop at `deadline`; `onStep` reports progress.
    func write(_ screen: VidaBayScreen, to identity: FrameIdentity, link: some FrameLink,
               deadline: ContinuousClock.Instant,
               onStep: @Sendable (WriteStep) async -> Void,
               pause: @Sendable (Duration) async -> Void) async -> WriteOutcome
}

/// Sending one picture: identify the frame, then hand it to the first driver
/// that writes to it.
public enum FrameSend {
    /// Every driver this build has, in the order they are asked.
    public static let drivers: [any FrameDriver] = [VidaBayDriver()]
    /// From the frame being found to the last refresh poll. Core NFC ends a
    /// session 60 s after the scan starts, and holding the phone in place
    /// takes some of that.
    public static let timeLimit: Duration = .seconds(50)

    /// Writes `screen` to the frame behind `link`. `application` is the AID
    /// Core NFC selected: any other tag gets no command at all. `onStep`
    /// comes before `pause`, so a trailing closure is the progress callback.
    public static func run(_ screen: VidaBayScreen, application: String?, link: some FrameLink,
                           drivers: [any FrameDriver] = FrameSend.drivers,
                           timeLimit: Duration = FrameSend.timeLimit,
                           onStep: @Sendable (WriteStep) async -> Void = { _ in },
                           pause: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) })
        async -> WriteOutcome {
        guard application?.uppercased() == VidaBayProtocol.applicationID else { return .unsupported(.unknown) }
        let deadline = ContinuousClock.now + timeLimit
        let identity: FrameIdentity
        do {
            identity = try await FrameDetector.identify(link, pause: pause)
        } catch {
            // Nothing was written, and another try may well reach it.
            return .interrupted
        }
        guard let driver = drivers.first(where: { $0.canWrite(identity) }) else { return .unsupported(identity) }
        return await driver.write(screen, to: identity, link: link, deadline: deadline, onStep: onStep, pause: pause)
    }
}

/// Tells what kind of frame is behind a link, with read-only commands only: a
/// quiet pause, VidaBay's status query and, for a chip that takes APDUs, its
/// info read. Every driver starts from what it learns, so a frame never gets
/// commands meant for another kind.
///
/// A read the frame leaves unanswered (it stayed connected, but did not
/// answer in time) is sent again: a frame still powering up, or held at the
/// edge of the field, can miss one. Only a frame that answers, and not as a
/// Snap does, is identified as something else.
public enum FrameDetector {
    /// After connecting, before the first command: time for the frame, which
    /// runs on the phone's field, to charge. VidaBay's own app waits as long.
    public static let quietBeforeFirstCommand: Duration = .milliseconds(600)
    /// Sendings of one read, the first included, while the frame stays silent.
    public static let triesPerRead = 3
    /// Between two sendings of a read the frame left unanswered.
    public static let pauseBeforeAskingAgain: Duration = .milliseconds(150)

    /// The frame was not reached well enough to tell what it is: the link was
    /// lost, or a read went unanswered every time it was sent.
    public struct NoAnswer: Error {}

    public static func identify(_ link: some FrameLink, pause: @Sendable (Duration) async -> Void)
        async throws(NoAnswer) -> FrameIdentity {
        await pause(quietBeforeFirstCommand)
        let status = try await accepted(VidaBayProtocol.statusQuery, link, pause: pause)
        guard let status, takesTheInfoRead(status) else { return identity(status: status, info: nil) }
        return identity(status: status, info: try await accepted(VidaBayProtocol.infoRead, link, pause: pause))
    }

    /// Whether a status reply names a chip that takes APDUs: one with chip
    /// ID and cipher type (payload bytes 2-3 and 5), and not `26 52`.
    static func takesTheInfoRead(_ status: VidaBayReply) -> Bool {
        guard let chip = status.payload(2, 2), status.payload(5, 1) != nil else { return false }
        return chip != VidaBayProtocol.headerlessChip
    }

    /// The identity accepted status and info replies make (nil for none).
    static func identity(status: VidaBayReply?, info: VidaBayReply?) -> FrameIdentity {
        if status?.payload(2, 2) == VidaBayProtocol.headerlessChip { return .vidaBayHeaderless }
        guard let info = info.flatMap(VidaBayInfo.init) else { return .unknown }
        return .vidaBay(info)
    }

    /// A reply carrying `90 00`; nil for a refusal.
    private static func accepted(_ command: [UInt8], _ link: some FrameLink,
                                 pause: @Sendable (Duration) async -> Void) async throws(NoAnswer) -> VidaBayReply? {
        let quiet = Array(repeating: pauseBeforeAskingAgain, count: triesPerRead - 1)
        switch await link.answer(to: command, againAfter: quiet, pause: pause) {
        case .lost, .silent: throw NoAnswer()
        case .unsendable: return nil
        case let .reply(response):
            let reply = VidaBayReply(response)
            return reply.carriesSuccess ? reply : nil
        }
    }
}
