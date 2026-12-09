// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Marble",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Marble",
            path: "Sources/Marble"
        )
    ]
)
