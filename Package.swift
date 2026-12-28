// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ifence",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "FenceCore"),
        .executableTarget(name: "ifence", dependencies: ["FenceCore"]),
        .executableTarget(name: "FenceApp", dependencies: ["FenceCore"]),
        .executableTarget(name: "FinderAction"),
        .testTarget(name: "FenceCoreTests", dependencies: ["FenceCore", "ifence"]),
        .testTarget(name: "FenceAppTests", dependencies: ["FenceApp", "FenceCore", "FinderAction"]),
    ]
)
