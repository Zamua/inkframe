import AudioToolbox

/// Haptics while Core NFC's scan sheet is up. They go through the system
/// sound server rather than SwiftUI's sensory feedback, which was not felt
/// under the sheet: the app is not the active one while the sheet shows.
enum SheetHaptics {
    /// The phone found the frame: a full vibration, plain in the hand.
    static func found() { AudioServicesPlaySystemSound(kSystemSoundID_Vibrate) }

    /// A short tap to say "keep still" while the picture goes. 1519 is the
    /// system's light "peek" tap: not in the SDK's constants, and silent on a
    /// phone that does not have it.
    static func keepStill() { AudioServicesPlaySystemSound(1519) }
}
