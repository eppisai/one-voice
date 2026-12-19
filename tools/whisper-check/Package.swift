// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "whisper-check",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", exact: "1.2.0"),
    ],
    targets: [
        .executableTarget(
            name: "whisper-check",
            dependencies: [.product(name: "WhisperKit", package: "WhisperKit")],
            path: "Sources/whisper-check"
        ),
    ]
)
