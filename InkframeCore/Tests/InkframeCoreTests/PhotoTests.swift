import Foundation
import Testing
@testable import InkframeCore

private func photo(_ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> ScreenPhoto {
    var rgb: [UInt8] = []
    for y in 0..<ScreenPhoto.height {
        for x in 0..<ScreenPhoto.width {
            let (r, g, b) = color(x, y)
            rgb += [r, g, b]
        }
    }
    return ScreenPhoto(rgb: rgb)
}

private func count(_ color: PanelColor, in screen: VidaBayScreen) -> Int { screen.pixels.filter { $0 == color }.count }

@Suite struct PhotoCropTests {
    @Test func zoomOneIsTheLargestCenteredSquare() {
        #expect(PhotoCrop().square(width: 4000, height: 3000) == .init(x: 500, y: 0, side: 3000))
        #expect(PhotoCrop().square(width: 3000, height: 4000) == .init(x: 0, y: 500, side: 3000))
    }

    @Test func zoomShrinksTheSquareAboutItsCenterWithinLimits() {
        let crop = PhotoCrop().zoomed(by: 2, width: 4000, height: 3000)
        #expect(crop.square(width: 4000, height: 3000) == .init(x: 1250, y: 750, side: 1500))
        #expect(crop.zoomed(by: 100, width: 4000, height: 3000).zoom == PhotoCrop.maxZoom)
        #expect(crop.zoomed(by: 0.01, width: 4000, height: 3000).zoom == 1)
    }

    @Test func draggingRightMovesTheSquareLeftAndStopsAtTheEdge() {
        let crop = PhotoCrop().panned(by: 0.1, 0, width: 4000, height: 3000)
        #expect(crop.square(width: 4000, height: 3000) == .init(x: 200, y: 0, side: 3000))
        let far = crop.panned(by: 5, 5, width: 4000, height: 3000)
        #expect(far.square(width: 4000, height: 3000) == .init(x: 0, y: 0, side: 3000))
        // Settled at the edge: dragging back moves at once, with no slack to take up.
        #expect(far.panned(by: -0.1, 0, width: 4000, height: 3000).square(width: 4000, height: 3000).x == 300)
    }

    @Test func zoomingOutNearAnEdgeKeepsTheSquareInside() {
        let crop = PhotoCrop().zoomed(by: 4, width: 4000, height: 3000).panned(by: -10, -10, width: 4000, height: 3000)
        let square = crop.zoomed(by: 0.5, width: 4000, height: 3000).square(width: 4000, height: 3000)
        #expect(square.x + square.side == 4000 && square.y + square.side == 3000)
    }

    @Test func aStoredCropComesBackTheSame() throws {
        let crop = PhotoCrop().zoomed(by: 2.5, width: 4000, height: 3000).panned(by: 0.2, -0.1, width: 4000, height: 3000)
        #expect(try JSONDecoder().decode(PhotoCrop.self, from: JSONEncoder().encode(crop)) == crop)
    }

    @Test(arguments: [(0.0, 1.0), (-3, 1), (99, PhotoCrop.maxZoom)] as [(Double, Double)])
    func aStoredZoomOutsideTheLimitsIsBroughtWithinThem(stored: Double, zoom: Double) throws {
        let json = Data(#"{"zoom": \#(stored), "centerX": 0.5, "centerY": 0.5}"#.utf8)
        #expect(try JSONDecoder().decode(PhotoCrop.self, from: json).zoom == zoom)
    }
}

@Suite struct PhotoRenderingTests {
    @Test(arguments: Rendering.allCases)
    func thePanelsOwnColorsComeThroughUnchanged(rendering: Rendering) {
        let source = photo { x, y in
            let color: PanelColor = [.black, .white, .yellow, .red][(x / 100 + y / 100) % 4]
            return color.appearance
        }
        let screen = source.screen(rendering)
        let expected = VidaBayScreen { x, y in [.black, .white, .yellow, .red][(x / 100 + y / 100) % 4] }
        #expect(screen == expected)
    }

    @Test func pureWhiteAndBlackStayFlat() {
        #expect(count(.white, in: photo { _, _ in (255, 255, 255) }.screen(.dithered)) == 160_000)
        #expect(count(.black, in: photo { _, _ in (0, 0, 0) }.screen(.dithered)) == 160_000)
    }

    @Test func midGrayDithersToAboutHalfBlackHalfWhite() {
        let screen = photo { _, _ in (130, 128, 127) }.screen(.dithered)
        let white = count(.white, in: screen), black = count(.black, in: screen)
        #expect(white + black > 150_000)
        #expect(abs(white - black) < 16_000)
        #expect(photo { _, _ in (130, 128, 127) }.screen(.posterized).pixels.allSatisfy { $0 == .black || $0 == .white })
    }

    @Test func orangeMixesRedAndYellow() {
        let screen = photo { _, _ in (210, 110, 30) }.screen(.dithered)
        #expect(count(.red, in: screen) > 30_000 && count(.yellow, in: screen) > 30_000)
    }

    @Test func thePreviewDrawsEachPixelInItsPanelColor() {
        let screen = VidaBayScreen { x, _ in x == 0 ? .red : .white }
        let rgba = screen.appearanceRGBA
        #expect(rgba.count == 640_000)
        #expect(Array(rgba.prefix(8)) == [178, 34, 38, 255, 236, 233, 224, 255])
    }
}
