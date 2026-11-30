// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "AgentSweep",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AgentSweepCore", targets: ["AgentSweepCore"]),
        .executable(name: "agentsweep", targets: ["agentsweep"]),
        .executable(name: "AgentSweepApp", targets: ["AgentSweepApp"]),
    ],
    targets: [
        .target(
            name: "AgentSweepCore",
            resources: [.copy("Rules/agents.json")]
        ),
        .executableTarget(
            name: "agentsweep",
            dependencies: ["AgentSweepCore"]
        ),
        .executableTarget(
            name: "AgentSweepApp",
            dependencies: ["AgentSweepCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "AgentSweepCoreTests",
            dependencies: ["AgentSweepCore"]
        ),
    ]
)
