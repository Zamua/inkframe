import CoreGraphics
import InkframeCore
import Observation
import PhotosUI
import SwiftUI

/// The picture being made: the photo, its square, how its colors become the
/// panel's four, and the result, ready to send. The screen is rendered off
/// the main thread after each change; `screen` and `preview` always belong
/// together.
@MainActor @Observable
final class Studio {
    private(set) var photo: CGImage?
    private(set) var crop = PhotoCrop()
    var rendering: Rendering = .dithered {
        didSet {
            guard rendering != oldValue else { return }
            save()
            render()
        }
    }

    /// What Send writes, and how it looks on the panel.
    private(set) var screen: VidaBayScreen?
    private(set) var preview: CGImage?
    /// Whether `preview` shows the current crop and rendering. False from
    /// the first touch of a drag until the new render is in.
    private(set) var previewIsCurrent = false
    /// Counts renders, so the view can cross-fade from one to the next.
    private(set) var previewVersion = 0
    private(set) var isRendering = false
    private(set) var loading = false
    private(set) var loadFailed = false

    private let store: PhotoStore
    private var renderTask: Task<Void, Never>?
    /// Counts photo loads, so only the latest one lands.
    private var loads = 0

    init(store: PhotoStore = .standard) {
        self.store = store
        guard let photo = store.photo() else { return }
        self.photo = photo
        if let settings = store.settings() {
            crop = settings.crop
            rendering = settings.rendering
        }
        render()
    }

    var canSend: Bool { screen != nil && previewIsCurrent && !isRendering }

    /// Whether the photo has been moved or zoomed from where it started.
    var isCropped: Bool { photo != nil && crop != PhotoCrop() }

    func pick(_ item: PhotosPickerItem) async {
        await load { try? await item.loadTransferable(type: Data.self) }
    }

    /// A photo another app handed over (`InboxPhoto`).
    func open(_ url: URL) async {
        await load { await Task.detached(priority: .userInitiated) { InboxPhoto.take(url) }.value }
    }

    /// Decodes the new photo to upright pixels, which leaves its metadata
    /// behind, and frames it whole. Only the latest photo asked for lands: a
    /// slow one (a download from iCloud) that arrives after a newer pick is
    /// dropped.
    private func load(_ bytes: () async -> Data?) async {
        loads += 1
        let load = loads
        loading = true
        loadFailed = false
        defer { if load == loads { loading = false } }
        let data = await bytes()
        let image = await Task.detached(priority: .userInitiated) { data.flatMap(PhotoRenderer.upright) }.value
        guard load == loads else { return }
        guard let image else {
            loadFailed = true
            return
        }
        photo = image
        crop = PhotoCrop()
        previewIsCurrent = false
        let store = store
        Task.detached(priority: .utility) { store.save(photo: image) }
        save()
        render()
    }

    /// A drag or pinch moved the photo.
    func adjust(_ crop: PhotoCrop) {
        self.crop = crop
        previewIsCurrent = false
        renderTask?.cancel()
    }

    /// The fingers lifted: keep the crop and render it.
    func finishAdjusting() {
        save()
        render()
    }

    func resetCrop() {
        adjust(PhotoCrop())
        finishAdjusting()
    }

    private func save() {
        store.save(PhotoStore.Settings(crop: crop, rendering: rendering))
    }

    private func render() {
        renderTask?.cancel()
        guard let photo else { return }
        let (crop, rendering) = (crop, rendering)
        isRendering = true
        renderTask = Task {
            let (screen, preview) = await Task.detached(priority: .userInitiated) {
                let screen = PhotoRenderer.screenPhoto(photo, crop: crop).screen(rendering)
                return (screen, PhotoRenderer.preview(screen))
            }.value
            guard !Task.isCancelled else { return }
            self.screen = screen
            self.preview = preview
            previewVersion += 1
            previewIsCurrent = true
            isRendering = false
        }
    }
}
