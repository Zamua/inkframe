import Foundation
@testable import InkframeCore

/// Parses hex with optional spaces; traps on anything else.
func bytes(_ hex: String) -> [UInt8] {
    let digits = Array(hex.filter { $0 != " " })
    precondition(digits.count.isMultiple(of: 2), "whole bytes")
    return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! }
}

func zeros(_ count: Int) -> [UInt8] { [UInt8](repeating: 0, count: count) }

/// How a made-up frame fails to answer.
enum Failure: Error {
    /// The link drops.
    case lost
    /// The frame stays connected but does not answer in time.
    case silent
    /// The phone cannot send the command (Core NFC refuses it as an APDU).
    case unsendable
}

extension FrameAnswer {
    /// Returns the reply, or throws what a link throws for this failure.
    func response() throws -> APDUResponse {
        switch self {
        case let .success(response): return response
        case .failure(.silent): throw NoResponse()
        case .failure(.unsendable): throw UnsendableCommand()
        case .failure(.lost): throw Failure.lost
        }
    }
}

/// A frame that answers each command from a script, and every other one with
/// `6D 00`. Records what it was sent.
final class ScriptedLink: FrameLink, @unchecked Sendable {
    private let lock = NSLock()
    private let script: [[UInt8]: FrameAnswer]
    private(set) var sent: [[UInt8]] = []

    init(_ script: [[UInt8]: FrameAnswer]) { self.script = script }

    func transmit(_ command: [UInt8]) async throws -> APDUResponse {
        let answer = lock.withLock { () -> FrameAnswer in
            sent.append(command)
            return script[command] ?? reply("", 0x6D, 0x00)
        }
        return try answer.response()
    }
}

typealias FrameAnswer = Result<APDUResponse, Failure>

/// A reply with `hex` as its data.
func reply(_ hex: String = "", _ sw1: UInt8 = 0x90, _ sw2: UInt8 = 0x00) -> FrameAnswer {
    .success(APDUResponse(data: Data(bytes(hex)), sw1: sw1, sw2: sw2))
}

/// A reply shaped like the frame's: `50 20`, a 32-byte frame that starts
/// `90 00`, then SW `90 00`.
func frameReply(_ function: [UInt8], status: UInt8 = 0x00, data: [UInt8] = []) -> FrameAnswer {
    let frame = [0x90, 0x00] + function + [UInt8(data.count + 1), status] + data
    return .success(APDUResponse(data: Data([0x50, 0x20] + frame + zeros(32 - frame.count)), sw1: 0x90, sw2: 0x00))
}

/// A write reply asking for packet `index`.
func asks(_ function: [UInt8], for index: Int, status: UInt8 = 0x00) -> FrameAnswer {
    frameReply(function, status: status, data: VidaBayProtocol.bigEndian(index))
}

/// The session value in `infoReply`: its last four bytes, status word included.
let session: [UInt8] = [0x00, 0x00, 0x90, 0x00]

/// An info reply in the frame's layout: firmware at payload bytes 6 to 19,
/// padded with spaces, then width and height at 21 to 24.
func infoReply(firmware: String = "SN3G-31-V103", size: [UInt8] = [0x01, 0x90, 0x01, 0x90]) -> FrameAnswer {
    let name = Array(firmware.utf8.prefix(14)) + [UInt8](repeating: 0x20, count: max(0, 14 - firmware.utf8.count))
    let frame: [UInt8] = [0x90, 0x00, 0x01, 0x00, 0x03, 0x00] + name + [0x02] + size + zeros(7)
    return .success(APDUResponse(data: Data([0x50, 0x20] + frame), sw1: 0x90, sw2: 0x00))
}

/// A picture with every color in every row, so packing errors show.
let patterned = VidaBayScreen { x, y in PanelColor(rawValue: UInt8((x * 3 + y * 5 + x / 7) % 4))! }
