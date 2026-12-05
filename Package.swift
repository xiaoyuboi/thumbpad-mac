// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ThumbPad",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(name: "ThumbPadCore", targets: ["ThumbPadCore"]),
        .executable(name: "ThumbPadApp", targets: ["ThumbPadApp"])
    ],
    targets: [
        .target(
            name: "ThumbPadCore",
            dependencies: []
        ),
        .executableTarget(
            name: "ThumbPadApp",
            dependencies: ["ThumbPadCore"],
            resources: [
                .copy("Resources/Web")
            ]
        ),
        .testTarget(
            name: "ThumbPadCoreTests",
            dependencies: ["ThumbPadCore"]
        )
    ]
)
