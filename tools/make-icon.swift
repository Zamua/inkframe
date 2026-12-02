// Draws App/Assets.xcassets/AppIcon.appiconset/AppIcon.png: an instant-film
// card on a dark ground, its picture a dithered sun and hills in the panel's
// four inks. Opaque, 1024 px. Run: swift tools/make-icon.swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func fill(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ rect: CGRect) {
    ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1)); ctx.fill(rect)
}
// CoreGraphics' origin is bottom-left; work in top-left terms.
func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> CGRect { CGRect(x: x, y: size - y - h, width: w, height: h) }

fill(0.13, 0.12, 0.11, rect(0, 0, size, size))
fill(0.96, 0.95, 0.92, rect(212, 132, 600, 760))          // the card

// Picture: 520 x 520 at (252, 172), drawn as 20 px dither cells.
let inks: [(CGFloat, CGFloat, CGFloat)] = [(0.08, 0.08, 0.08), (0.96, 0.95, 0.92), (0.98, 0.78, 0.0), (0.80, 0.07, 0.07)]
let bayer = [[0, 2], [3, 1]]
let cell = 20, cells = 26
for cy in 0..<cells {
    for cx in 0..<cells {
        let x = Double(cx) + 0.5, y = Double(cy) + 0.5
        let sun = hypot(x - 17, y - 9) < 5.5
        let hill = y > 17 + 3 * sin(x / 4)
        let farHill = y > 14 + 2 * cos(x / 3 + 1)
        var ink = 1
        if sun { ink = 2 }
        else if hill { ink = (y > 22 || bayer[cy % 2][cx % 2] < 2) ? 0 : 3 }
        else if farHill { ink = bayer[cy % 2][cx % 2] < 3 ? 3 : 1 }
        else if y < 6 && bayer[cy % 2][cx % 2] == 0 { ink = 2 }
        let c = inks[ink]
        fill(c.0, c.1, c.2, rect(252 + cx * cell, 172 + cy * cell, cell, cell))
    }
}

let url = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1]
              : "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
precondition(CGImageDestinationFinalize(dest))
print("wrote \(url.path)")
