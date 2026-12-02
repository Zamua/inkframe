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
