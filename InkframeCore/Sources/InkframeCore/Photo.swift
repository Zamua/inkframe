import Foundation

/// Which square of a photo goes on the frame. Zoom 1 is the largest square
/// the photo holds (its short side); the center is a fraction of the photo's
/// width and height. `square(width:height:)` always lands inside the photo.
public struct PhotoCrop: Sendable, Equatable, Codable {
    public static let maxZoom = 6.0

    public private(set) var zoom: Double
    public private(set) var centerX: Double
    public private(set) var centerY: Double

    public init(zoom: Double = 1, centerX: Double = 0.5, centerY: Double = 0.5) {
        self.zoom = min(max(zoom, 1), Self.maxZoom)
        self.centerX = centerX
        self.centerY = centerY
    }

    /// Decoded through `init`, so a stored crop keeps to the same limits as a
    /// new one.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(zoom: values.decode(Double.self, forKey: .zoom),
                      centerX: values.decode(Double.self, forKey: .centerX),
                      centerY: values.decode(Double.self, forKey: .centerY))
    }

    /// The square in the photo's pixels, top-left origin.
    public struct Square: Sendable, Equatable {
        public var x: Double
        public var y: Double
        public var side: Double
    }

    public func square(width: Double, height: Double) -> Square {
        let side = min(width, height) / zoom
        let x = min(max(centerX * width, side / 2), width - side / 2) - side / 2
        let y = min(max(centerY * height, side / 2), height - side / 2) - side / 2
        return Square(x: x, y: y, side: side)
    }

    /// The crop after the photo is dragged by `dx`, `dy`, counted in widths
    /// of the visible square: the photo follows the finger, so the square
    /// moves the other way.
    public func panned(by dx: Double, _ dy: Double, width: Double, height: Double) -> PhotoCrop {
        let square = square(width: width, height: height)
        let x = square.x + square.side / 2 - dx * square.side
        let y = square.y + square.side / 2 - dy * square.side
        return PhotoCrop(zoom: zoom, centerX: x / width, centerY: y / height).settled(width: width, height: height)
    }

    /// The crop zoomed by `factor` about its center, within 1...maxZoom.
    public func zoomed(by factor: Double, width: Double, height: Double) -> PhotoCrop {
        PhotoCrop(zoom: zoom * factor, centerX: centerX, centerY: centerY).settled(width: width, height: height)
    }

    /// The same square, with its center stored where the square really is.
    func settled(width: Double, height: Double) -> PhotoCrop {
        let square = square(width: width, height: height)
        return PhotoCrop(zoom: zoom, centerX: (square.x + square.side / 2) / width,
                         centerY: (square.y + square.side / 2) / height)
    }
}

/// A photo cropped and scaled to the screen: 400 x 400 pixels, three bytes
/// each (red, green, blue, sRGB), row by row from the top-left corner.
public struct ScreenPhoto: Sendable, Equatable {
    public static let width = VidaBayScreen.width
    public static let height = VidaBayScreen.height

    public private(set) var rgb: [UInt8]

    public init(rgb: [UInt8]) {
        precondition(rgb.count == Self.width * Self.height * 3, "a screen photo is 400 x 400 RGB pixels")
        self.rgb = rgb
    }

    /// The photo in the panel's four colors.
    public func screen(_ rendering: Rendering) -> VidaBayScreen {
        switch rendering {
        case .dithered: VidaBayScreen(pixels: diffused())
        case .posterized: VidaBayScreen(pixels: stride(from: 0, to: rgb.count, by: 3).map {
            PanelColor.nearest(Float(rgb[$0]), Float(rgb[$0 + 1]), Float(rgb[$0 + 2]))
        })
        }
    }

    /// Floyd-Steinberg error diffusion, each row in the opposite direction to
    /// the last so the error does not drift one way. Plain scalars and one
    /// buffer, since this runs on 160,000 pixels at every crop change.
    private func diffused() -> [PanelColor] {
        let (width, height) = (Self.width, Self.height)
        var values = rgb.map(Float.init)
        var pixels = [PanelColor](repeating: .white, count: width * height)
        func spread(_ x: Int, _ y: Int, _ red: Float, _ green: Float, _ blue: Float, _ share: Float) {
            guard x >= 0, x < width, y < height else { return }
            let index = (y * width + x) * 3
            values[index] += red * share
            values[index + 1] += green * share
            values[index + 2] += blue * share
        }
        for y in 0..<height {
            let step = y % 2 == 0 ? 1 : -1
            for column in 0..<width {
                let x = step == 1 ? column : width - 1 - column
                let index = (y * width + x) * 3
                let red = min(max(values[index], 0), 255)
                let green = min(max(values[index + 1], 0), 255)
                let blue = min(max(values[index + 2], 0), 255)
                let color = PanelColor.nearest(red, green, blue)
                pixels[y * width + x] = color
                let shown = color.appearance
                let (er, eg, eb) = (red - Float(shown.red), green - Float(shown.green), blue - Float(shown.blue))
                spread(x + step, y, er, eg, eb, 7 / 16)
                spread(x - step, y + 1, er, eg, eb, 3 / 16)
                spread(x, y + 1, er, eg, eb, 5 / 16)
                spread(x + step, y + 1, er, eg, eb, 1 / 16)
            }
        }
        return pixels
    }
}

/// How a photo's colors become the panel's four.
public enum Rendering: String, Sendable, CaseIterable, Codable {
    /// Error diffusion: dots of the four colors that blend at a distance,
    /// best for photos.
    case dithered
    /// Each pixel to its nearest color: flat areas, best for drawings.
    case posterized
}

extension PanelColor {
    /// About how the panel shows each color, in sRGB: e-ink white is a warm
    /// paper and its ink is never quite black. Dithering matches against
    /// these, and the preview draws with them.
    public var appearance: (red: UInt8, green: UInt8, blue: UInt8) {
        switch self {
        case .black: (28, 28, 30)
        case .white: (236, 233, 224)
        case .yellow: (232, 188, 28)
        case .red: (178, 34, 38)
        }
    }

    /// The color that looks closest: distance in OKLab, with differences in
    /// hue and saturation counted `chromaWeight` times, so a gray goes to
    /// black or white rather than to red, whose lightness is closer.
    static func nearest(_ red: Float, _ green: Float, _ blue: Float) -> PanelColor {
        let lab = OKLab(red, green, blue)
        var best = PanelColor.black
        var bestDistance = Float.infinity
        for (color, shown) in paletteLab {
            let (dl, da, db) = (lab.l - shown.l, lab.a - shown.a, lab.b - shown.b)
            let distance = dl * dl + chromaWeight * (da * da + db * db)
            if distance < bestDistance { (best, bestDistance) = (color, distance) }
        }
        return best
    }

    static let chromaWeight: Float = 4

    private static let paletteLab: [(PanelColor, OKLab)] = allCases.map { color in
        let shown = color.appearance
        return (color, OKLab(Float(shown.red), Float(shown.green), Float(shown.blue)))
    }
}

/// Björn Ottosson's OKLab, from sRGB channels 0...255.
struct OKLab {
    var l: Float
    var a: Float
    var b: Float

    init(_ red: Float, _ green: Float, _ blue: Float) {
        let (r, g, b) = (Self.linear(red), Self.linear(green), Self.linear(blue))
        let lms = (cbrtf(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b),
                   cbrtf(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b),
                   cbrtf(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b))
        l = 0.2104542553 * lms.0 + 0.7936177850 * lms.1 - 0.0040720468 * lms.2
        a = 1.9779984951 * lms.0 - 2.4285922050 * lms.1 + 0.4505937099 * lms.2
        self.b = 0.0259040371 * lms.0 + 0.7827717662 * lms.1 - 0.8086757660 * lms.2
    }

    /// sRGB to linear light, looked up for each whole channel value.
    private static func linear(_ channel: Float) -> Float {
        linearTable[Int(min(max(channel, 0), 255).rounded())]
    }

    private static let linearTable: [Float] = (0...255).map { value in
        let c = Float(value) / 255
        return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }
}

extension VidaBayScreen {
    /// The picture as the panel shows it, four bytes a pixel (RGBA, opaque),
    /// for a preview.
    public var appearanceRGBA: [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(pixels.count * 4)
        for color in pixels {
            let shown = color.appearance
            bytes += [shown.red, shown.green, shown.blue, 255]
        }
        return bytes
    }
}
