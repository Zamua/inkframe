import Foundation

/// A frame's reply to one command: the data, then the two status bytes.
public struct APDUResponse: Sendable, Equatable {
    public var data: Data
    public var status: StatusWord

    public init(data: Data, sw1: UInt8, sw2: UInt8) {
        self.data = data
        self.status = StatusWord(sw1: sw1, sw2: sw2)
    }
}

/// The ISO 7816 status word ending every response.
public struct StatusWord: Sendable, Equatable {
    public var sw1: UInt8
    public var sw2: UInt8

    public init(sw1: UInt8, sw2: UInt8) {
        self.sw1 = sw1
        self.sw2 = sw2
    }

    public static let success = StatusWord(sw1: 0x90, sw2: 0x00)

    public var isSuccess: Bool { self == .success }
}

/// What a link throws when the frame stayed connected but sent no reply in
/// time. A frame redrawing its screen can hold a reply this long, so a write
/// may ask again instead of giving up.
public struct NoResponse: Error, Sendable {
    public init() {}
}

/// A link to one connected frame. The Core NFC adapter implements it on the
/// phone; tests use a scripted fake.
public protocol FrameLink: Sendable {
    /// Sends one raw command APDU and returns the frame's reply. Throws
    /// `NoResponse` when the frame stayed connected but did not answer, and
    /// anything else when the link failed (the frame moved away, the session
    /// ended).
    func transmit(_ command: [UInt8]) async throws -> APDUResponse
}

/// What a link throws for a command it cannot send as it is: Core NFC sends
/// only well-formed ISO 7816 APDUs.
public struct UnsendableCommand: Error, Sendable {
    public init() {}
}

/// How the frame answered one command.
public enum LinkAnswer: Sendable, Equatable {
    case reply(APDUResponse)
    /// The link stayed up but the frame did not answer in time.
    case silent
    /// The link could not send the command at all.
    case unsendable
    /// The link failed: most often the phone moved.
    case lost
}

extension LinkAnswer {
    /// What a failed `transmit` came to.
    init(failure: any Error) {
        switch failure {
        case is NoResponse: self = .silent
        case is UnsendableCommand: self = .unsendable
        default: self = .lost
        }
    }
}

extension FrameLink {
    /// Sends `command` and sorts out what came back.
    func answer(to command: [UInt8]) async -> LinkAnswer {
        do {
            return .reply(try await transmit(command))
        } catch {
            return LinkAnswer(failure: error)
        }
    }

    /// Sends `command`, and sends it again after `pauseBetween` while the
    /// frame leaves it unanswered, up to `tries` sendings in all. Silent only
    /// when every sending was.
    func answer(to command: [UInt8], tries: Int, pausing pauseBetween: Duration,
                pause: @Sendable (Duration) async -> Void) async -> LinkAnswer {
        var answer = await answer(to: command)
        for _ in 1..<max(tries, 1) where answer == .silent {
            await pause(pauseBetween)
            answer = await self.answer(to: command)
        }
        return answer
    }
}
