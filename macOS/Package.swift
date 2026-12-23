// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "APTool",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "APTool", targets: ["APTool"]),
        .library(name: "APToolCore", targets: ["APToolCore"])
    ],
    targets: [
        .target(
            name: "APToolCore",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio")
            ]
        ),
        .executableTarget(
            name: "APTool",
            dependencies: ["APToolCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(name: "APToolTests", dependencies: ["APToolCore"])
    ],
    swiftLanguageModes: [.v5]
)
