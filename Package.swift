// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "JacaAddonStudio",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "JacaCore"),
        .executableTarget(name: "JacaAddonStudio", dependencies: ["JacaCore"]),
        .testTarget(name: "JacaCoreTests", dependencies: ["JacaCore"]),
    ]
)
