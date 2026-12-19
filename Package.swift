// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "OneVoice",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "OneVoiceCore", targets: ["OneVoiceCore"]),
    ],
    targets: [
        // Everything that decides what stays on the phone: router, privacy gate, memory, vault, cost.
        .target(name: "OneVoiceCore", path: "Sources/OneVoiceCore"),
        // Runs the judges' script and the eval cases on the Mac against the same Gemma file.
        .executableTarget(name: "onevoice-eval", dependencies: ["OneVoiceCore"], path: "Sources/onevoice-eval"),
        .testTarget(name: "OneVoiceCoreTests", dependencies: ["OneVoiceCore"]),
    ]
)
