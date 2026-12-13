// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PlexOpenCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(name: "PlexOpenCore", path: "Core"),
        .testTarget(name: "PlexOpenCoreTests", dependencies: ["PlexOpenCore"], path: "Tests")
    ]
)
