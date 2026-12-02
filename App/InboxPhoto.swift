import Foundation

/// A photo another app hands to inkframe: Share → inkframe in Photos, or
/// Open in from Files. The app registers as a viewer of images, so iOS copies
/// the file into the app's Documents/Inbox and opens the app with the copy's
/// URL. Documents is backed up, so the copy is deleted as soon as it is read:
/// only the decoded pixels are kept, as with a picked photo.
enum InboxPhoto {
    static var inbox: URL { URL.documentsDirectory.appending(path: "Inbox") }

    /// The file's bytes. A copy in the inbox is deleted whether or not it
    /// could be read; a file anywhere else is only read.
    static func take(_ url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try? Data(contentsOf: url)
        if isInInbox(url) {
            let files = FileManager.default
            try? files.removeItem(at: url)
            if (try? files.contentsOfDirectory(atPath: inbox.path))?.isEmpty == true {
                try? files.removeItem(at: inbox)
            }
        }
        return data
    }

    private static func isInInbox(_ url: URL) -> Bool {
        let folder = inbox.resolvingSymlinksInPath().path + "/"
        return url.isFileURL && url.resolvingSymlinksInPath().path.hasPrefix(folder)
    }
}
