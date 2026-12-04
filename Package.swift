// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KeyVault",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "VaultCore"),
        .executableTarget(name: "KeyVault", dependencies: ["VaultCore"]),
        .executableTarget(name: "TestAgent", dependencies: ["VaultCore"]),
        .executableTarget(name: "TestService", dependencies: ["VaultCore"])
    ]
)
