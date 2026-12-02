/// A color the 4-color panel shows, with its 2-bit code.
public enum PanelColor: UInt8, Sendable, CaseIterable {
    case black = 0b00
    case white = 0b01
    case yellow = 0b10
    case red = 0b11
}

/// A full picture for the frame (400 x 400, as its info read reports), row by
/// row from the top-left corner.
public struct VidaBayScreen: Sendable, Equatable {
    public static let width = 400
    public static let height = 400

    public private(set) var pixels: [PanelColor]

    public init(pixels: [PanelColor]) {
        precondition(pixels.count == Self.width * Self.height, "a screen is 400 x 400 pixels")
        self.pixels = pixels
    }

    /// Each pixel from its position: `x` from the left, `y` from the top.
    public init(_ color: (_ x: Int, _ y: Int) -> PanelColor) {
        pixels = (0..<Self.height).flatMap { y in (0..<Self.width).map { x in color(x, y) } }
    }

    /// The bytes the frame expects: the picture turned 270 degrees clockwise
    /// (no mirror), then packed column by column, top to bottom, 4 pixels per
    /// byte with the first in the high bits. For the picture itself that is
    /// row by row from the top, each row from right to left.
    public var packed: [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(Self.width * Self.height / 4)
        var byte: UInt8 = 0
        for y in 0..<Self.height {
            for x in (0..<Self.width).reversed() {
                byte = byte << 2 | pixels[y * Self.width + x].rawValue
                if x % 4 == 0 {
                    bytes.append(byte)
                    byte = 0
                }
            }
        }
        return bytes
    }
}
