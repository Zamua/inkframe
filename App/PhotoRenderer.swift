import CoreGraphics
import ImageIO
import InkframeCore
import UniformTypeIdentifiers

/// Turns a picked photo into what the frame shows: upright and bounded in
/// size on load, then cropped and scaled to the screen, then drawn in the
/// panel's colors for the preview. Everything stays in memory on the phone.
enum PhotoRenderer {
    /// Photos are scaled to at most this many pixels on the long side when
    /// picked: plenty for a 400-pixel screen and any zoom the crop allows.
    static let maxPixels = 2400

    /// The photo drawn upright (camera orientation applied) and bounded in
    /// size, or nil when it cannot be decoded. Metadata, location included,
    /// is not carried over.
    static func upright(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The photo as JPEG, for keeping on the phone between launches.
    static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// The crop's square scaled to the screen's 400 x 400 pixels.
    static func screenPhoto(_ image: CGImage, crop: PhotoCrop) -> ScreenPhoto {
        let (width, height) = (ScreenPhoto.width, ScreenPhoto.height)
        let square = crop.square(width: Double(image.width), height: Double(image.height))
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            context.interpolationQuality = .high
            // Core Graphics counts y from the bottom: place the photo so the
            // square's top edge meets the context's top edge.
            let scale = Double(width) / square.side
            context.draw(image, in: CGRect(x: -square.x * scale,
                                           y: -(Double(image.height) - square.y - square.side) * scale,
                                           width: Double(image.width) * scale, height: Double(image.height) * scale))
        }
        var rgb = [UInt8]()
        rgb.reserveCapacity(width * height * 3)
        for index in stride(from: 0, to: rgba.count, by: 4) { rgb += rgba[index..<index + 3] }
        return ScreenPhoto(rgb: rgb)
    }

    /// The screen as the panel would show it.
    static func preview(_ screen: VidaBayScreen) -> CGImage? {
        let bytes = screen.appearanceRGBA
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: VidaBayScreen.width, height: VidaBayScreen.height, bitsPerComponent: 8,
                       bitsPerPixel: 32, bytesPerRow: VidaBayScreen.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
