// swift-tools-version: 6.0
import PackageDescription

// The app's domain: the photo, the frame's wire protocol and the write, free of Core NFC
// and UIKit so it builds and tests on the Mac with `swift test`.
let package = Package(
    name: "InkframeCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "InkframeCore", targets: ["InkframeCore"]),
    ],
    targets: [
        .target(name: "InkframeCore"),
        .testTarget(name: "InkframeCoreTests", dependencies: ["InkframeCore"]),
    ]
)
