// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "StreamClipper",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "StreamClipper",
            path: "Sources/StreamClipper"
        )
    ]
)
