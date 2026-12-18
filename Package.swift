// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VideoThumbGridMaker",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "VideoThumbGridMaker",
            targets: ["VideoThumbGridMaker"]
        ),
        .executable(
            name: "video-thumbgrid-maker-cli",
            targets: ["VideoThumbGridMakerCLI"]
        )
    ],
    targets: [
        .executableTarget(
            name: "VideoThumbGridMaker",
            path: "Sources/VideoThumbGridMaker",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "VideoThumbGridMakerCLI",
            path: "Sources/VideoThumbGridMakerCLI"
        ),
        .testTarget(
            name: "VideoThumbGridMakerTests",
            dependencies: ["VideoThumbGridMaker"],
            path: "Tests/VideoThumbGridMakerTests"
        )
    ]
)
