import SwiftUI
import UIKit

/// The app's one accent, warm ink: a near-black brown by day, a warm
/// off-white at night. It fills the one prominent button on a screen and
/// draws the send stage's lines, so the picture stays the only color.
enum Accent {
    static let ink = dynamic(light: (0.24, 0.2, 0.19), dark: (0.93, 0.9, 0.86))
    /// Text and symbols on an ink fill.
    static let onInk = dynamic(light: (0.99, 0.97, 0.94), dark: (0.17, 0.14, 0.13))

    /// Send before there is a photo: it looks off, though a long press still
    /// works.
    static let offFill = Color(.systemGray5)
    static let onOffFill = Color(.tertiaryLabel)

    private static func dynamic(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(UIColor { traits in
            let (red, green, blue) = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: red, green: green, blue: blue, alpha: 1)
        })
    }
}
