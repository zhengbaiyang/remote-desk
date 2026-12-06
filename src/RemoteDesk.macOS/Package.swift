// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "RemoteDeskMacOS",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    products: [
        .library(
            name: "RemoteDeskCore",
            targets: ["RemoteDeskCore"]
        ),
        .library(
            name: "RemoteDeskAgentLib",
            targets: ["RemoteDeskAgentLib"]
        ),
        .executable(
            name: "remotedesk-agent",
            targets: ["RemoteDeskAgent"]
        ),
        .executable(
            name: "RemoteDeskApp",
            targets: ["RemoteDeskApp"]
        ),
    ],
    targets: [
        .target(
            name: "RemoteDeskCore",
            path: "Sources/RemoteDeskCore"
        ),
        .target(
            name: "RemoteDeskAgentLib",
            dependencies: ["RemoteDeskCore"],
            path: "Sources/RemoteDeskAgentLib"
        ),
        .executableTarget(
            name: "RemoteDeskAgent",
            dependencies: ["RemoteDeskCore", "RemoteDeskAgentLib"],
            path: "Sources/RemoteDeskAgent"
        ),
        .executableTarget(
            name: "RemoteDeskApp",
            dependencies: ["RemoteDeskCore"],
            path: "Sources/RemoteDeskApp"
        ),
        .testTarget(
            name: "RemoteDeskCoreTests",
            dependencies: ["RemoteDeskCore"],
            path: "Tests/RemoteDeskCoreTests"
        ),
        .testTarget(
            name: "RemoteDeskAgentTests",
            dependencies: ["RemoteDeskCore", "RemoteDeskAgentLib"],
            path: "Tests/RemoteDeskAgentTests"
        ),
    ]
)
