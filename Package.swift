// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "HyprVox",
    platforms: [.macOS("14.4"), .iOS(.v17)],
    products: [
        .executable(name: "HyprVox", targets: ["HyprVox"]),
        // Shared by the Mac app, the iPhone app and the iPhone keyboard: model catalog and store,
        // history, keyboard link. No speech engine in it, so the keyboard (about 70 MB) can link it.
        .library(name: "HyprVoxKit", targets: ["HyprVoxKit"]),
        // The transcribe.cpp wrapper. Linked by apps only, never by the keyboard.
        .library(name: "HyprVoxEngine", targets: ["HyprVoxEngine"]),
    ],
    targets: [
        // transcribe.cpp (MIT, ggml-based speech to text), the engine Handy uses.
        // scripts/fetch-transcribe.sh downloads v0.6.0 and checks its sha256.
        .binaryTarget(name: "CTranscribe", path: "Vendor/TranscribeCpp.xcframework"),
        .executableTarget(
            name: "HyprVox",
            dependencies: ["HyprVoxKit", "CTranscribe"],
            path: "Sources/HyprVox"
        ),
        .target(name: "HyprVoxKit", path: "Sources/HyprVoxKit"),
        .target(
            name: "HyprVoxEngine",
            dependencies: ["HyprVoxKit", "CTranscribe"],
            path: "Sources/HyprVoxEngine"
        ),
        .testTarget(
            name: "HyprVoxTests",
            dependencies: ["HyprVox"],
            path: "Tests/HyprVoxTests"
        ),
        .testTarget(
            name: "HyprVoxKitTests",
            dependencies: ["HyprVoxKit", "HyprVoxEngine"],
            path: "Tests/HyprVoxKitTests",
            resources: [.copy("Resources")]
        ),
    ]
)
