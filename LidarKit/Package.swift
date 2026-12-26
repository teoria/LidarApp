// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LidarKit",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [.library(name: "LidarCore", targets: ["LidarCore"])],
    targets: [
        .target(name: "LidarCore"),
        .executableTarget(name: "lidar-replay", dependencies: ["LidarCore"]),
        .testTarget(name: "LidarCoreTests", dependencies: ["LidarCore"]),
    ]
)
