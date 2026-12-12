// swift-tools-version: 5.9

import PackageDescription

// Pure logic the tvOS app and the unit tests share. No AetherEngine, no UIKit,
// so GitHub Actions can run the tests on an Apple TV simulator without a device.
let package = Package(
    name: "GlassCore",
    platforms: [
        .tvOS(.v17),
        .macOS(.v13),
    ],
    products: [
        .library(name: "GlassCore", targets: ["GlassCore"]),
    ],
    targets: [
        .target(name: "GlassCore"),
        .testTarget(name: "GlassCoreTests", dependencies: ["GlassCore"]),
    ]
)
