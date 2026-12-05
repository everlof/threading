// swift-tools-version: 5.9

import PackageDescription

// The working parts of Threading Remote's broadcast extension, without ReplayKit: the rules the
// phone sends its own screen to the paired Mac by, the H.264 encoder, the stream that joins them,
// and the setup the extension reads from the app. Everything here runs, and is tested, on a Mac
// with `swift test`; the extension (Targets/ThreadingBroadcast) adds only ReplayKit, the Keychain
// and the socket. No UIKit, no ReplayKit and no WebRTC: the extension lives inside a memory limit
// of about 50 MB. See docs/feature-drafts/screen-sharing.md#without-the-cable.
let package = Package(
    name: "ThreadingBroadcastKit",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "ThreadingBroadcastKit", targets: ["ThreadingBroadcastKit"])
    ],
    dependencies: [
        .package(path: "../ThreadingRemoteKit")
    ],
    targets: [
        .target(
            name: "ThreadingBroadcastKit",
            dependencies: [.product(name: "ThreadingRemoteKit", package: "ThreadingRemoteKit")],
            // The extension checks concurrency completely, and so does its package.
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")],
            linkerSettings: [
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("VideoToolbox")
            ]
        ),
        .testTarget(
            name: "ThreadingBroadcastKitTests",
            dependencies: [
                "ThreadingBroadcastKit",
                .product(name: "ThreadingRemoteKit", package: "ThreadingRemoteKit")
            ],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        )
    ]
)
