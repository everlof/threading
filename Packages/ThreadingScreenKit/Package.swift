// swift-tools-version: 5.9

import PackageDescription

// Screen sharing's core: the screens a host offers, who may watch and touch them, and the pictures
// in between, as JPEG stills or H.264, for any viewer on the remote-access wire. It names nothing
// of the app that hosts it. The host supplies the screens, their owners and the answers only it
// can give, such as whether a viewer may drive one. See docs/feature-drafts/screen-sharing.md.
let package = Package(
    name: "ThreadingScreenKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ThreadingScreenKit", targets: ["ThreadingScreenKit"])
    ],
    dependencies: [
        .package(path: "../ThreadingRemoteKit")
    ],
    targets: [
        .target(
            name: "ThreadingScreenKit",
            dependencies: [.product(name: "ThreadingRemoteKit", package: "ThreadingRemoteKit")],
            // The app checks concurrency completely; the code it moved out keeps that check.
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ThreadingScreenKitTests",
            dependencies: [
                "ThreadingScreenKit",
                .product(name: "ThreadingRemoteKit", package: "ThreadingRemoteKit")
            ],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        )
    ]
)
