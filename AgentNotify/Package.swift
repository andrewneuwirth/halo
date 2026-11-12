// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "AgentNotify",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../../Kit")],
    targets: [.executableTarget(name: "AgentNotify", dependencies: [.product(name: "MacToolsKit", package: "Kit")],
                                path: "Sources/AgentNotify", swiftSettings: [.swiftLanguageMode(.v5)])]
)
