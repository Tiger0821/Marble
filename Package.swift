// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Marble",
    platforms: [.macOS(.v14)],
    targets: [
        // Lyrics logic with no UI: models, LRC parsing, timing, LRCLIB client. Foundation only.
        .target(
            name: "LyricsCore",
            path: "Sources/LyricsCore"
        ),
        // Self-updating with no UI: versions, GitHub releases, Ed25519 signatures. Foundation and CryptoKit only.
        .target(
            name: "UpdateCore",
            path: "Sources/UpdateCore"
        ),
        .executableTarget(
            name: "Marble",
            dependencies: ["LyricsCore", "UpdateCore"],
            path: "Sources/Marble"
        ),
        .testTarget(
            name: "LyricsCoreTests",
            dependencies: ["LyricsCore"],
            path: "Tests/LyricsCoreTests"
        ),
        .testTarget(
            name: "UpdateCoreTests",
            dependencies: ["UpdateCore"],
            path: "Tests/UpdateCoreTests"
        ),
    ]
)
