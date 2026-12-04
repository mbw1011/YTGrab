// swift-tools-version:5.7
import PackageDescription

let package = Package(
    name: "YTGrab",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "YTGrab",
            path: "Sources/YTGrab"
        )
    ]
)
