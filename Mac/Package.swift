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

// Optional, gitignored: Sources/Halo/Private, a symlink to a folder inside another local package (the developer's own
// modules). When it is there, its files compile into Halo with HALO_PRIVATE defined, and Halo links that package's
// product of the same name as its folder; `privateModules()` in it returns the extra modules. Without it Halo builds
// as published.
let privateLink = Context.packageDirectory + "/Sources/Halo/Private"
let privatePackage = URL(fileURLWithPath: privateLink).resolvingSymlinksInPath().deletingLastPathComponent()
let hasPrivate = FileManager.default.fileExists(atPath: privateLink)
    && FileManager.default.fileExists(atPath: privatePackage.path + "/Package.swift")

let package = Package(
    name: "Halo",
    platforms: [.macOS(.v26)],
    dependencies: [kit, .package(path: "../Link")] + (hasPrivate ? [.package(path: privatePackage.path)] : []),
    targets: [
        .executableTarget(
            name: "Halo",
            dependencies: [.product(name: "MacToolsKit", package: kitPackage), .product(name: "MacToolsUpdates", package: kitPackage),
                           .product(name: "HaloLink", package: "Link"), "HaloLockScreen"]
                + (hasPrivate ? [.product(name: privatePackage.lastPathComponent, package: privatePackage.lastPathComponent)] : []),
            path: "Sources/Halo",
            // LockScreen: its own target below, shared with the probe. bundle.sh: the private folder's build.sh step.
            exclude: ["LockScreen"] + (hasPrivate ? ["Private/bundle.sh"] : []),
            swiftSettings: [.swiftLanguageMode(.v5)] + (hasPrivate ? [.define("HALO_PRIVATE")] : [])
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
