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
        // Rear-speaker test branch only: AetherEngine 7.83.1 (83ca751) plus the `.rearsAndFront`
        // tap, put there by scripts/fetch-patched-engine.sh. main keeps
        // url: "https://github.com/superuser404notfound/AetherEngine", exact: "7.83.1".
        .package(
            name: "AetherEngine",
            path: "../../Vendor/AetherEngine",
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
