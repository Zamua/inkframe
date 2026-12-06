import InkframeCore
import SwiftUI

/// The instant-photo card's measures, in points.
enum Polaroid {
    /// Around the picture, and the strip under it.
    static let margin: CGFloat = 14
    static let strip: CGFloat = 54
    static let paper = Color(red: 0.99, green: 0.985, blue: 0.97)
}

/// A white instant-photo card around a square: thin sides, a deeper strip at
/// the bottom.
struct PolaroidCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding([.top, .horizontal], Polaroid.margin)
            .padding(.bottom, Polaroid.strip)
            .background(Polaroid.paper, in: RoundedRectangle(cornerRadius: 4))
            .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
            .shadow(color: .black.opacity(0.14), radius: 18, y: 10)
    }
}

/// The screen's pixels, square and unsmoothed, so the dots stay dots.
struct ScreenImage: View {
    let image: CGImage

    var body: some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.none)
            .aspectRatio(1, contentMode: .fit)
    }
}

/// The photo seen through a square, placed by `crop`: drag to move it, pinch
/// to zoom. `onEnd` runs once when the fingers lift, or when the system takes
/// the touch away (a call, a pull from the screen's edge), which SwiftUI
/// reports only by resetting gesture state, not through `onEnded`.
struct CropSurface: View {
    let photo: CGImage
    @Binding var crop: PhotoCrop
    var onEnd: () -> Void = {}
    /// The crop when the gesture began; nil between gestures.
    @State private var start: PhotoCrop?
    @GestureState private var touching = false

    var body: some View {
        GeometryReader { geometry in
            let side = geometry.size.width
            let (width, height) = (Double(photo.width), Double(photo.height))
            let square = crop.square(width: width, height: height)
            let scale = side / square.side
            Image(decorative: photo, scale: 1)
                .resizable()
                .frame(width: width * scale, height: height * scale)
                .offset(x: -square.x * scale, y: -square.y * scale)
                .frame(width: side, height: side, alignment: .topLeading)
                .clipped()
                .contentShape(Rectangle())
                .gesture(SimultaneousGesture(DragGesture(minimumDistance: 1), MagnifyGesture())
                    .updating($touching) { _, touching, _ in touching = true }
                    .onChanged { value in
                        let base = start ?? crop
                        start = base
                        var next = base
                        if let pinch = value.second { next = next.zoomed(by: pinch.magnification, width: width, height: height) }
                        if let drag = value.first {
                            next = next.panned(by: drag.translation.width / side, drag.translation.height / side,
                                               width: width, height: height)
                        }
                        crop = next
                    }
                    .onEnded { _ in end() })
                .onChange(of: touching) { _, touching in if !touching { end() } }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    /// The gesture is over, by either path; the second to arrive finds
    /// nothing to end.
    private func end() {
        guard start != nil else { return }
        start = nil
        onEnd()
    }
}

/// The warm paper the card lies on, darker at night.
struct Paper: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors = scheme == .dark
            ? [Color(red: 0.16, green: 0.14, blue: 0.13), Color(red: 0.1, green: 0.09, blue: 0.09)]
            : [Color(red: 0.98, green: 0.95, blue: 0.9), Color(red: 0.95, green: 0.9, blue: 0.86)]
        LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}
