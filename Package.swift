// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Appgarden",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Appgarden", targets: ["Appgarden"]),
        .executable(name: "AppgardenSmoke", targets: ["AppgardenSmoke"]),
        .library(name: "AppgardenCore", targets: ["AppgardenCore"]),
    ],
    targets: [
        .target(name: "AppgardenCore"),
        .executableTarget(
            name: "Appgarden",
            dependencies: ["AppgardenCore"],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "AppgardenSmoke",
            dependencies: ["AppgardenCore"]
        ),
        .testTarget(
            name: "AppgardenCoreTests",
            dependencies: ["AppgardenCore"],
            resources: [.process("Fixtures")]
        ),
    ]
)
