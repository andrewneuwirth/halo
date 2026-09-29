// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AgentNotify",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "AgentNotify", path: "Sources/AgentNotify")]
)
