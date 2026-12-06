import Foundation

/// A link that passes every command through unchanged and keeps an account
/// of each exchange, for the hidden "Last send details".
public final class RecordingLink<Link: FrameLink>: FrameLink, @unchecked Sendable {
    private let link: Link
    private let lock = NSLock()
    private let now: @Sendable () -> ContinuousClock.Instant
    private var recorded: [SendLog.Exchange] = []

    /// `now` times each exchange; tests pass a still clock.
    public init(_ link: Link, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.link = link
        self.now = now
    }

    /// Every exchange so far, in order.
    public var exchanges: [SendLog.Exchange] { lock.withLock { recorded } }

    public func transmit(_ command: [UInt8]) async throws -> APDUResponse {
        let started = now()
        do {
            let response = try await link.transmit(command)
            record(command, .reply(response), since: started)
            return response
        } catch {
            record(command, LinkAnswer(failure: error), since: started)
            throw error
        }
    }

    private func record(_ command: [UInt8], _ answer: LinkAnswer, since started: ContinuousClock.Instant) {
        let exchange = SendLog.Exchange(command: command, answer: answer, elapsed: now() - started)
        lock.withLock { recorded.append(exchange) }
    }
}

/// The text of "Last send details": how a send went, exchange by exchange.
/// Packets are named, not shown, and the lock ID read's reply keeps only its
/// function and status bytes.
public enum SendLog {
    /// One command and how the frame answered it.
    public struct Exchange: Sendable, Equatable {
        public var command: [UInt8]
        public var answer: LinkAnswer
        public var elapsed: Duration

        public init(command: [UInt8], answer: LinkAnswer, elapsed: Duration) {
            self.command = command
            self.answer = answer
            self.elapsed = elapsed
        }
    }

    /// Exchanges shown in full at the start and at the end; the ones between
    /// are counted.
    static let shownFirst = 8
    static let shownLast = 16

    public static func report(_ exchanges: [Exchange], outcome: WriteOutcome, context: [String] = []) -> String {
        var lines = ["inkframe: last send"] + context
        if let frame = frame(in: exchanges) { lines.append("Frame: firmware \(frame.firmware), \(frame.screen)") }
        lines.append("Outcome: \(describe(outcome))")
        lines += summary(exchanges)
        lines.append("")
        let numbered = Array(exchanges.enumerated())
        if numbered.count <= shownFirst + shownLast {
            lines += numbered.map(line)
        } else {
            lines += numbered.prefix(shownFirst).map(line)
            lines.append("   ... \(numbered.count - shownFirst - shownLast) more exchanges ...")
            lines += numbered.suffix(shownLast).map(line)
        }
        return lines.joined(separator: "\n")
    }

    /// What the frame's info read reported, if it answered.
    private static func frame(in exchanges: [Exchange]) -> VidaBayInfo? {
        exchanges.lazy.filter { $0.command == VidaBayProtocol.infoRead }
            .compactMap { $0.answer.accepted.flatMap(VidaBayInfo.init) }.first
    }

    static func describe(_ outcome: WriteOutcome) -> String {
        switch outcome {
        case .shown: "shown (the frame reported it drawn)"
        case .unconfirmed: "unconfirmed (refresh sent, never reported done)"
        case .interrupted: "interrupted (stopped before the refresh)"
        case let .unsupported(identity): "unsupported: \(FrameProbe.describe(identity))"
        }
    }

    private static func summary(_ exchanges: [Exchange]) -> [String] {
        let packets = exchanges.compactMap { exchange in
            VidaBayProtocol.packetIndex(of: exchange.command).map { ($0, exchange) }
        }
        var askedAgain = 0
        var sentAgain = 0
        for (previous, next) in zip(packets, packets.dropFirst()) where previous.0 == next.0 {
            if previous.1.answer == .silent { sentAgain += 1 } else { askedAgain += 1 }
        }
        let total = exchanges.reduce(Duration.zero) { $0 + $1.elapsed }
        var lines = [
            "Exchanges: \(exchanges.count), \(ms(total)) on the link",
            "Unanswered: \(exchanges.filter { $0.answer == .silent }.count), link lost: "
                + "\(exchanges.filter { $0.answer == .lost }.count)",
        ]
        if let highest = packets.map(\.0).max() {
            lines.append("Packets: \(packets.count) sent, up to packet \(highest); asked for again by the frame "
                + "\(askedAgain), sent again after no answer \(sentAgain)")
            let answered = packets.filter { if case .reply = $0.1.answer { true } else { false } }
            if let slowest = answered.max(by: { $0.1.elapsed < $1.1.elapsed }) {
                let times = answered.map(\.1.elapsed).sorted()
                lines.append("Packet replies: median \(ms(times[times.count / 2])), slowest packet \(slowest.0) "
                    + "at \(ms(slowest.1.elapsed))")
            }
        }
        return lines
    }

    private static func line(_ numbered: (offset: Int, element: Exchange)) -> String {
        let exchange = numbered.element
        let answer = switch exchange.answer {
        case let .reply(response): shown(VidaBayReply(response).raw, for: exchange.command)
        case .silent: "no answer: the frame stayed connected"
        case .unsendable: "not sent: Core NFC refused it as an APDU"
        case .lost: "link lost"
        }
        return "\(numbered.offset + 1). \(name(exchange.command)): \(answer) (\(ms(exchange.elapsed)))"
    }

    /// The reply as shown: the lock ID read's without its data, a long one
    /// cut short.
    private static func shown(_ raw: [UInt8], for command: [UInt8]) -> String {
        if VidaBayProtocol.function(of: command) == .lockIDRead {
            return FrameProbe.hex(Array(raw.prefix(8))) + " (lock ID not shown)"
        }
        let head = 12
        guard raw.count > head + 2 else { return FrameProbe.hex(raw) }
        return FrameProbe.hex(Array(raw.prefix(head))) + " ... " + FrameProbe.hex(Array(raw.suffix(2)))
    }

    private static func name(_ command: [UInt8]) -> String {
        if let index = VidaBayProtocol.packetIndex(of: command) { return "Packet \(index)" }
        return switch VidaBayProtocol.function(of: command) {
        case .statusQuery: "Status query"
        case .infoRead: "Info read"
        case .lockIDRead: "Lock ID read"
        case .operation: "Operation"
        case .writeStart: "Write start"
        case .imagePacket: "Packet"
        case .refresh: "Refresh"
        case nil: FrameProbe.hex(Array(VidaBayProtocol.body(of: command).prefix(4)))
        }
    }

    private static func ms(_ duration: Duration) -> String { "\(Int(duration / .milliseconds(1))) ms" }
}
