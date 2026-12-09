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
        .executableTarget(
            name: "Marble",
            dependencies: ["LyricsCore"],
            path: "Sources/Marble"
        ),
        .testTarget(
            name: "LyricsCoreTests",
            dependencies: ["LyricsCore"],
            path: "Tests/LyricsCoreTests"
        ),
    ]
)
