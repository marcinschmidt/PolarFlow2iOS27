// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PolarFlowCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PolarFlowCore", targets: ["PolarFlowCore"])
    ],
    targets: [
        .target(name: "PolarFlowCore"),
        .testTarget(name: "PolarFlowCoreTests", dependencies: ["PolarFlowCore"])
    ]
)
