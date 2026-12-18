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
        // Draw a Song with no UI: listening habits, Apple's charts and search, the pick. Foundation only.
        .target(
            name: "SongPickCore",
            path: "Sources/SongPickCore"
        ),
        .executableTarget(
            name: "Marble",
            dependencies: ["LyricsCore", "UpdateCore", "SongPickCore"],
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
        .testTarget(
            name: "SongPickCoreTests",
            dependencies: ["SongPickCore"],
            path: "Tests/SongPickCoreTests"
        ),
    ]
)
