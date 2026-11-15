// swift-tools-version:6.2
import PackageDescription
import Foundation

// A Kit checkout beside the repo wins (for working on both); otherwise the published Kit.
let localKit = Context.packageDirectory + "/../../Kit"
let useLocal = FileManager.default.fileExists(atPath: localKit + "/Package.swift")
let kit: Package.Dependency = useLocal
    ? .package(path: "../../Kit")
    : .package(url: "https://github.com/andrewneuwirth/mac-tools-kit.git", branch: "main")
let kitPackage = useLocal ? "Kit" : "mac-tools-kit"   // SwiftPM names it after the folder or the URL

let package = Package(
    name: "Halo",
    platforms: [.macOS(.v26)],
    dependencies: [kit, .package(path: "../Link"), .package(path: "../TarsCore")],
    targets: [
        .executableTarget(
            name: "Halo",
            dependencies: [.product(name: "MacToolsKit", package: kitPackage), .product(name: "HaloLink", package: "Link"),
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
