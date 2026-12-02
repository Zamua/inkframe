import Foundation

/// The frame's command family: one instruction, `00 4A 00 00`, carrying a
/// body that starts with its function bytes. Most bodies are 32-byte frames
/// that, after the opener, end with a 4-byte session value; image packets are
/// longer. See docs/protocol.md.
public enum VidaBayProtocol {
    /// The application Core NFC selects before the app sees the frame (it is
    /// listed in Info.plist): the NFC Forum Type 4 NDEF application.
    public static let applicationID = "D2760000850101"
    public static let instruction: [UInt8] = [0x00, 0x4A, 0x00, 0x00]
    public static let frameLength = 32
    public static let sessionLength = 4
    /// The chip ID of a variant that drops the APDU header, which Core NFC
    /// cannot send.
    public static let headerlessChip: [UInt8] = [0x26, 0x52]

    /// The first command of every operation: chip ID and cipher type.
    public static let statusQuery = command([0x00, 0x00, 0x00, 0x00, 0x01])
    /// Version, panel fields and, in its last 4 bytes, the session value.
    public static let infoRead = command([0x00, 0x4A, 0x01, 0x00])

    /// The ID the frame is registered under. VidaBay's app reads it before
    /// every operation; this app only reads it, in the same place.
    public static func lockIDRead(session: [UInt8]) -> [UInt8] {
        command([0x00, 0x4A, 0x01, 0x09, 0x00], session: session)
    }

    // MARK: Image write ("refresh screen")

    /// Image bytes per packet, before the checksum.
    public static let chunkSize = 180

    /// Names the operation to come, "refresh screen": sent after the lock ID
    /// read and before the write start.
    public static func refreshScreenOperation(session: [UInt8]) -> [UInt8] {
        command([0x00, 0x4A, 0x09, 0x00, 0x00, 0xFF], session: session)
    }

    /// Opens an image write of `packets` packets. The `02` marks an ISO-DEP
    /// frame.
    public static func writeStart(packets: Int, session: [UInt8]) -> [UInt8] {
        command([0x00, 0x4A, 0x09, 0x01, 0x02] + bigEndian(packets), session: session)
    }

    /// Packet `index` (counted from 1) carrying one of `chunks(_:)`, then one
    /// zero byte. It has no session value.
    public static func imagePacket(index: Int, chunk: [UInt8]) -> [UInt8] {
        apdu([0x00, 0x4A, 0x09, 0x02] + bigEndian(index) + chunk + [0x00])
    }

    /// The packet some firmware takes after the last of `packets`
    /// (`VidaBayInfo.takesATrailingPacket`): the next number and all zeros.
    public static func trailingPacket(after packets: Int) -> [UInt8] {
        imagePacket(index: packets + 1, chunk: [UInt8](repeating: 0, count: chunkSize + 1))
    }

    /// The image bytes with the 12,000 around their middle sent twice: the
    /// first half, then the 6,000 bytes either side of the middle, then the
    /// second half (`VidaBayInfo.repeatsTheMiddle`). Smaller images go as
    /// they are.
    public static func repeatingTheMiddle(_ bytes: [UInt8]) -> [UInt8] {
        let half = bytes.count / 2
        guard bytes.count > 12_000 else { return bytes }
        return Array(bytes[..<half] + bytes[(half - 6_000)..<(half + 6_000)] + bytes[half...])
    }

    /// Starts the redraw, and is sent again as a status poll until the reply's
    /// function bytes are `09 03`.
    public static func refresh(session: [UInt8]) -> [UInt8] {
        command([0x00, 0x4A, 0x05, 0x00], session: session)
    }

    /// The image cut into packets: 180-byte chunks, each followed by the 8-bit
    /// sum of its bytes. The last chunk goes as zeros (its data is dropped),
    /// padded with FF to 180 bytes and summed; a last chunk of exactly 180
    /// bytes goes as 180 zeros with no sum. Odd, but it is what the frame's
    /// firmware is known to accept, so it is kept byte for byte.
    public static func chunks(_ image: [UInt8]) -> [[UInt8]] {
        let starts = Array(stride(from: 0, to: image.count, by: chunkSize))
        return starts.enumerated().map { number, start in
            let data = Array(image[start..<min(start + chunkSize, image.count)])
            guard number == starts.count - 1 else { return data + [checksum(data)] }
            let zeros = [UInt8](repeating: 0, count: data.count)
            guard zeros.count < chunkSize else { return zeros }
            let padded = zeros + [UInt8](repeating: 0xFF, count: chunkSize - zeros.count)
            return padded + [checksum(padded)]
        }
    }

    static func checksum(_ bytes: [UInt8]) -> UInt8 { bytes.reduce(0, &+) }

    // MARK: Framing

    /// The instruction, the body's length, then the body.
    static func apdu(_ body: [UInt8]) -> [UInt8] {
        precondition(body.count <= 0xFF, "a short APDU body is at most 255 bytes")
        return instruction + [UInt8(body.count)] + body
    }

    /// A 32-byte frame: `function`, zeros, and `session` at the end.
    static func command(_ function: [UInt8], session: [UInt8] = []) -> [UInt8] {
        precondition(function.count + session.count <= frameLength, "a frame is \(frameLength) bytes")
        let zeros = [UInt8](repeating: 0, count: frameLength - function.count - session.count)
        return apdu(function + zeros + session)
    }

    static func bigEndian(_ value: Int) -> [UInt8] {
        precondition((0...0xFFFF).contains(value), "a 2-byte field")
        return [UInt8(value >> 8), UInt8(value & 0xFF)]
    }
}

/// A reply read at the offsets the frame's protocol uses. On Android a reply
/// arrives whole, status word last, and the protocol's offsets count from its
/// third byte. Core NFC splits the last two bytes off as the status word, so
/// they are joined back here.
public struct VidaBayReply: Sendable, Equatable {
    /// The whole reply, status word last.
    public var raw: [UInt8]

    public init(_ response: APDUResponse) {
        raw = Array(response.data) + [response.status.sw1, response.status.sw2]
    }

    /// Whether the reply carries `90 00`, first (where the protocol expects
    /// it) or last (where ISO 7816 puts it).
    public var carriesSuccess: Bool {
        raw.starts(with: [0x90, 0x00]) || (raw.count >= 2 && raw.suffix(2).elementsEqual([0x90, 0x00]))
    }

    /// The bytes the protocol's offsets count: all but the first two.
    public var payload: [UInt8] { Array(raw.dropFirst(2)) }

    /// `count` payload bytes from `offset`, or nil when the reply is shorter.
    public func payload(_ offset: Int, _ count: Int) -> [UInt8]? {
        let payload = payload
        guard offset >= 0, count >= 0, offset + count <= payload.count else { return nil }
        return Array(payload[offset..<offset + count])
    }

    /// The session value: the reply's last 4 bytes.
    public var session: [UInt8]? {
        raw.count >= VidaBayProtocol.sessionLength + 2 ? Array(raw.suffix(VidaBayProtocol.sessionLength)) : nil
    }

    /// Whether the payload starts with `90 00`, as every write reply from the
    /// frame does.
    public var acknowledged: Bool { payload(0, 2) == [0x90, 0x00] }

    /// Payload bytes 2 and 3: the function the reply answers (`09 03` once a
    /// refresh is done).
    public var function: [UInt8]? { payload(2, 2) }

    /// Payload byte 5: 00 is success.
    public var status: UInt8? { payload(5, 1)?.first }

    /// Payload bytes 6 and 7, big-endian: in a write, the packet the frame
    /// wants next.
    public var nextIndex: Int? { payload(6, 2).map { Int($0[0]) << 8 | Int($0[1]) } }
}

/// What the info read reports about the frame.
public struct VidaBayInfo: Sendable, Equatable {
    /// Payload bytes 6 to 19, without the spaces they are padded with.
    public var firmware: String
    /// Payload bytes 21-22 and 23-24, big-endian.
    public var width: Int
    public var height: Int
    /// The value every later command of the operation ends with.
    public var session: [UInt8]

    public init(firmware: String, width: Int, height: Int, session: [UInt8]) {
        self.firmware = firmware
        self.width = width
        self.height = height
        self.session = session
    }

    /// Nil when the reply is too short for any of them.
    public init?(_ reply: VidaBayReply) {
        guard let firmware = reply.payload(6, 14), let size = reply.payload(21, 4), let session = reply.session else {
            return nil
        }
        self.init(firmware: String(decoding: firmware, as: UTF8.self).trimmingCharacters(in: .whitespaces),
                  width: Int(size[0]) << 8 | Int(size[1]), height: Int(size[2]) << 8 | Int(size[3]),
                  session: session)
    }

    /// The screen as the frame reports it, e.g. "400 x 400".
    public var screen: String { "\(width) x \(height)" }

    /// The number after the firmware name's last hyphen, without its `V`:
    /// 103 for `SN3G-31-V103`. When that is not a number, the same is tried
    /// on the name's first 12 characters. Nil when neither is.
    public var version: Int? {
        func number(_ name: Substring) -> Int? {
            name.split(separator: "-").last.flatMap { Int($0.filter { !"Vv ".contains($0) }) }
        }
        return number(firmware[...]) ?? number(firmware.prefix(12))
    }

    /// Firmware that takes one more packet, all zeros, after the picture's
    /// last: version 501 and up.
    public var takesATrailingPacket: Bool { (version ?? 0) > 500 }

    /// Firmware that takes 12,000 bytes from the middle of the picture twice
    /// (`VidaBayProtocol.repeatingTheMiddle(_:)`): `SN60` and `SN3H-W`
    /// firmware from version 104.
    public var repeatsTheMiddle: Bool {
        (firmware.hasPrefix("SN60") || firmware.hasPrefix("SN3H-W")) && (version ?? 0) >= 104
    }
}
