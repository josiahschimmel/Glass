// swift-tools-version: 6.1

import PackageDescription

// Local wrapper so the app enables AetherEngine traits in one place.
// Xcode's pbxproj has no reliable trait syntax; this package's dependency does.
// Do not also link the TrueHD product — AetherEngine links it when TrueHDObjectAudio is on.
let package = Package(
    name: "GlassPlayback",
    platforms: [
        .tvOS("17.4"),
    ],
    products: [
        .library(name: "GlassPlayback", targets: ["GlassPlayback"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/superuser404notfound/AetherEngine",
            exact: "7.83.0",
            traits: [.defaults, "TrueHDObjectAudio", "DolbyVisionFelCurves"]
        ),
    ],
    targets: [
        .target(
            name: "GlassPlayback",
            dependencies: [
                .product(name: "AetherEngine", package: "AetherEngine"),
            ]
        ),
    ]
)
