import CoreGraphics
import Foundation
import ImageIO
import InkframeCore

/// The last photo and how it was framed, kept so the app opens where it was
/// left. They live in the app's own Application Support folder, encrypted
/// until the phone is first unlocked after a restart (iOS may start the app
/// early, before the person opens it) and left out of backups, so the photo
/// stays on this phone.
struct PhotoStore: Sendable {
    struct Settings: Codable, Equatable {
        var crop: PhotoCrop
        var rendering: Rendering
    }

    let folder: URL

    static let standard = PhotoStore(folder: .applicationSupportDirectory.appending(path: "Last photo"))

    private var photoURL: URL { folder.appending(path: "photo.jpg") }
    private var settingsURL: URL { folder.appending(path: "settings.json") }

    func photo() -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(photoURL as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    func settings() -> Settings? {
        guard let data = try? Data(contentsOf: settingsURL) else { return nil }
        return try? JSONDecoder().decode(Settings.self, from: data)
    }

    func save(photo: CGImage) {
        guard let data = PhotoRenderer.jpeg(photo) else { return }
        write(data, to: photoURL)
    }

    func save(_ settings: Settings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        write(data, to: settingsURL)
    }

    /// Best effort: a failed write loses only where the app reopens, never
    /// the photo in the library or a send, so errors are dropped.
    private func write(_ data: Data, to url: URL) {
        var folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
