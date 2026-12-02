import Foundation

/// A read-only look at a frame for the hidden "Identify frame" diagnostic:
/// which identification commands it answers, and how.
///
/// 1. A quiet pause, then VidaBay's status query.
/// 2. A chip that takes APDUs gets the info read, as `FrameDetector` sends it.
/// 3. Chip `26 52` gets the info read in each form a phone can send: inside
///    an APDU; as the bare 32-byte frame (Core NFC refuses what is not a
///    well-formed APDU, and then nothing is sent); with its fifth byte turned
///    into a length so it is one; and as its first five bytes alone, the only
///    part of the bare frame that is a well-formed APDU as it stands.
/// 4. Last, Good Display's device-info read, `00 D1`, which some Snap
///    firmware answers and other firmware leaves unanswered for over a second.
///
/// Every command is a read. A lost link ends the probe.
public enum FrameProbe {
    /// One command and how the frame answered it.
    public struct Step: Sendable, Equatable {
        public var name: String
        public var command: [UInt8]
        public var answer: LinkAnswer
        public var elapsed: Duration
    }

    /// The info read's 32-byte frame without the APDU header.
    static let bareInfoRead = Array(VidaBayProtocol.infoRead.dropFirst(VidaBayProtocol.instruction.count + 1))
    /// The bare frame as a short APDU: its fifth byte, a zero, becomes the
    /// length of the 27 bytes after it.
    static let infoReadWithLength = Array(bareInfoRead.prefix(4)) + [0x1B] + Array(bareInfoRead.dropFirst(5))
    static let infoReadPrefix = Array(bareInfoRead.prefix(5))
    static let deviceInfo: [UInt8] = [0x00, 0xD1, 0x00, 0x00, 0x00]

    public static func run(_ link: some FrameLink,
                           pause: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) })
        async -> [Step] {
        var steps: [Step] = []
        /// Sends one command; false once the link is lost.
        func send(_ name: String, _ command: [UInt8]) async -> Bool {
            let started = ContinuousClock.now
            let answer = await link.answer(to: command)
            steps.append(Step(name: name, command: command, answer: answer, elapsed: .now - started))
            return answer != .lost
        }

        await pause(FrameDetector.quietBeforeFirstCommand)
        guard await send("Status query", VidaBayProtocol.statusQuery) else { return steps }
        let status = accepted(steps.last)
        if let status, FrameDetector.takesTheInfoRead(status) {
            guard await send("Info read", VidaBayProtocol.infoRead) else { return steps }
        } else if status?.payload(2, 2) == VidaBayProtocol.headerlessChip {
            for (name, command) in [("Info read in an APDU", VidaBayProtocol.infoRead),
                                    ("Info read, bare frame", bareInfoRead),
                                    ("Info read, bare frame with a length byte", infoReadWithLength),
                                    ("Info read, first 5 bytes", infoReadPrefix)] {
                guard await send(name, command) else { return steps }
            }
        }
        _ = await send("Device info (00 D1)", deviceInfo)
        return steps
    }

    /// What the probe found, as plain text to read on the phone and copy.
    /// `context` lines (app version, the tag Core NFC reported) go first.
    public static func report(_ steps: [Step], context: [String] = []) -> String {
        var lines = ["Inkframe: identify frame (read-only)"] + context + [""]
        for (number, step) in steps.enumerated() {
            lines.append("\(number + 1). \(step.name)")
            lines.append("   > \(hex(step.command))")
            let ms = Int(step.elapsed / .milliseconds(1))
            switch step.answer {
            case let .reply(response):
                lines.append("   < \(hex(VidaBayReply(response).raw)) (\(ms) ms)")
                lines += notes(on: step, reply: VidaBayReply(response)).map { "   \($0)" }
            case .silent: lines.append("   < no answer: the frame stayed connected (\(ms) ms)")
            case .unsendable: lines.append("   < not sent: Core NFC refused it as an APDU")
            case .lost: lines.append("   < link lost (\(ms) ms)")
            }
        }
        let status = steps.first { $0.command == VidaBayProtocol.statusQuery }.flatMap(accepted)
        let info = steps.first { $0.command == VidaBayProtocol.infoRead }.flatMap(accepted)
        lines += ["", "Identified as: \(describe(FrameDetector.identity(status: status, info: info)))"]
        return lines.joined(separator: "\n")
    }

    static func describe(_ identity: FrameIdentity) -> String {
        switch identity {
        case let .vidaBay(info):
            let writes = VidaBayDriver().canWrite(identity) ? "Inkframe writes to it" : "Inkframe does not write to it"
            return "VidaBay, APDU frames, firmware \(info.firmware), \(info.screen) (\(writes))"
        case .vidaBayHeaderless: return "VidaBay chip 26 52, frames without the APDU header (no driver yet)"
        case .unknown: return "unknown (no driver)"
        }
    }

    private static func accepted(_ step: Step?) -> VidaBayReply? {
        guard case let .reply(response) = step?.answer else { return nil }
        let reply = VidaBayReply(response)
        return reply.carriesSuccess ? reply : nil
    }

    private static func notes(on step: Step, reply: VidaBayReply) -> [String] {
        guard reply.carriesSuccess else { return ["(no 90 00)"] }
        if step.command == VidaBayProtocol.statusQuery {
            return ["chip \(reply.payload(2, 2).map(hex) ?? "?"), cipher \(reply.payload(5, 1).map(hex) ?? "?")"]
        }
        if let info = VidaBayInfo(reply), step.command != deviceInfo {
            return ["firmware \"\(info.firmware)\", screen \(info.screen), version \(info.version.map(String.init) ?? "?")"]
        }
        return []
    }

    public static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }
}
