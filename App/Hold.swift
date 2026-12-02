import SwiftUI

/// A Snap frame in the real world, in millimetres, measured from photos of
/// one: a white card around a square picture, with a deeper strip at the
/// bottom.
enum SnapFrame {
    static let size = CGSize(width: 89, height: 107)
    /// Left of, above and right of the picture.
    static let margin: CGFloat = 11.5
    static let picture: CGFloat = 66
    static let cornerRadius: CGFloat = 3
}

/// The hold that writes, seen from the phone's screen: the frame behind the
/// phone's top-left corner, tilted, its bottom-left corner touching near the
/// phone's left edge and its bottom edge cutting diagonally across the
/// phone's corner (where the reader is, the top-right corner of the phone's
/// back). Places the frame on screen at its real size, so the parts of the
/// real frame showing around the phone line up with it.
struct Hold {
    /// From the phone's edge to the screen's edge.
    static let bezel: CGFloat = 2.5
    /// The frame's tilt, anticlockwise.
    static let tilt: CGFloat = 45
    /// Where the frame's bottom-left corner touches, from the phone's
    /// top-left corner: in from the left edge, down from the top.
    static let tip = CGSize(width: 6, height: 28)
    /// The reader's spot, just inside the frame's corner.
    static let spotDepth: CGFloat = 6

    let pointsPerMillimetre: CGFloat

    /// iPhones drawn at 3x have 458 to 476 pixels per inch, those at 2x 326:
    /// close enough to line a frame up by.
    init(displayScale: CGFloat) {
        let pixelsPerInch: CGFloat = displayScale >= 3 ? 460 : 326
        pointsPerMillimetre = pixelsPerInch / max(displayScale, 1) / 25.4
    }

    /// The frame's bottom-left corner, from the screen's top-left corner.
    var corner: CGPoint {
        CGPoint(x: (Self.tip.width - Self.bezel) * pointsPerMillimetre,
                y: (Self.tip.height - Self.bezel) * pointsPerMillimetre)
    }

    /// From the frame's own millimetres (origin top-left, picture upright)
    /// to the screen.
    var placement: CGAffineTransform {
        Self.placement(corner: corner, scale: pointsPerMillimetre)
    }

    static func placement(corner: CGPoint, scale: CGFloat) -> CGAffineTransform {
        CGAffineTransform.identity
            .translatedBy(x: corner.x, y: corner.y)
            .rotated(by: -tilt * .pi / 180)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: 0, y: -SnapFrame.size.height)
    }

    /// The frame's outline at its real size, mostly off the screen.
    var outline: Path { Self.outline(placement) }

    /// The picture's outline inside it.
    var picture: Path { Self.picture(placement) }

    static func outline(_ placement: CGAffineTransform) -> Path {
        Path(roundedRect: CGRect(origin: .zero, size: SnapFrame.size), cornerRadius: SnapFrame.cornerRadius)
            .applying(placement)
    }

    static func picture(_ placement: CGAffineTransform) -> Path {
        Path(CGRect(x: SnapFrame.margin, y: SnapFrame.margin, width: SnapFrame.picture, height: SnapFrame.picture))
            .applying(placement)
    }

    /// Just inside the frame's corner, along its bisector.
    var spot: CGPoint {
        let inset = Self.spotDepth / 2.squareRoot()
        return CGPoint(x: inset, y: SnapFrame.size.height - inset).applying(placement)
    }
}
