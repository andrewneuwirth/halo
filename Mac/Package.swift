// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Halo",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../../Kit"), .package(path: "../Link"), .package(path: "../TarsCore")],
    targets: [
        .executableTarget(
            name: "Halo",
            dependencies: [.product(name: "MacToolsKit", package: "Kit"), .product(name: "HaloLink", package: "Link"),
                           .product(name: "TarsCore", package: "TarsCore"), "HaloLockScreen"],
            path: "Sources/Halo",
            exclude: ["LockScreen"],   // its own target below, shared with the probe
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Private-API lock screen layer (docs/LOCKSCREEN.md): the Space only. Halo's widgets are in LockLayer.swift.
        .target(
            name: "HaloLockScreen",
            path: "Sources/Halo/LockScreen",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "HaloLockProbe",
            dependencies: ["HaloLockScreen"],
            path: "Sources/HaloLockProbe",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
