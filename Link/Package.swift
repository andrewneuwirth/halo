// swift-tools-version:6.2
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "HaloLink",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "HaloLink", targets: ["HaloLink"])],
    targets: [
        .target(name: "HaloLink", swiftSettings: swift5),
        .executableTarget(name: "halolink-demo", dependencies: ["HaloLink"], swiftSettings: swift5),
        .testTarget(name: "HaloLinkTests", dependencies: ["HaloLink"], swiftSettings: swift5),
    ]
)
