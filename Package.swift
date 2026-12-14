// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FlashPill",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "FlashPillCore",
            targets: ["FlashPillCore"]
        ),
        .executable(
            name: "FlashPill",
            targets: ["FlashPill"]
        )
    ],
    targets: [
        .target(
            name: "FlashPillCore",
            path: "Sources/NotchReplayCore",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "FlashPill",
            dependencies: ["FlashPillCore"],
            path: "Sources/NotchReplay",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("VideoToolbox")
            ]
        ),
        .testTarget(
            name: "FlashPillTests",
            dependencies: ["FlashPillCore"],
            path: "Tests/NotchReplayTests"
        )
    ]
)
