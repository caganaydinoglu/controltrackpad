// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ControlTrackpad",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        .executableTarget(
            name: "ControlTrackpad",
            path: "Sources/ControlTrackpad",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
