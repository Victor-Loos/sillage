// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Sillage",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SillageCore", targets: ["SillageCore"]),
        .executable(name: "Sillage", targets: ["SillageApp"])
    ],
    targets: [
        .target(name: "SillageCore"),
        .executableTarget(name: "SillageApp", dependencies: ["SillageCore"]),
        .testTarget(name: "SillageCoreTests", dependencies: ["SillageCore"]),
        .testTarget(name: "SillageAppTests", dependencies: ["SillageApp", "SillageCore"])
    ]
)
