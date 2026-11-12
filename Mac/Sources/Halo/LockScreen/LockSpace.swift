import AppKit
import CoreGraphics

/// Where the lock layer stands. `unavailable` carries the reason, for the log.
public enum LockLayerState: Equatable, Sendable {
    case unavailable(String)
    case ready
    case shown
    case hidden
}

/// The private SkyLight calls, looked up at runtime so a missing one turns the layer off instead of crashing.
/// Signatures follow yabai's headers. Every call is declared Void: their return values are not reliable
/// (SLSShowSpaces handed back 0xB0000000 on success here), so success is checked by reading state back.
struct SkyLight {
    typealias Connection = @convention(c) () -> Int32
    typealias SpaceCreate = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    typealias SpaceDestroy = @convention(c) (Int32, UInt64) -> Void
    typealias SpaceSetLevel = @convention(c) (Int32, UInt64, Int32) -> Void
    typealias Spaces = @convention(c) (Int32, CFArray) -> Void
    typealias MoveWindows = @convention(c) (Int32, UInt64, CFArray, Int32) -> Void
    typealias RemoveWindows = @convention(c) (Int32, CFArray, CFArray) -> Void
    typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    struct Missing: Error { let names: [String] }

    let connection: Int32
    let spaceCreate: SpaceCreate
    let spaceDestroy: SpaceDestroy
    let setLevel: SpaceSetLevel
    let showSpaces: Spaces
    let hideSpaces: Spaces
    let moveWindows: MoveWindows
    let removeWindows: RemoveWindows
    let spacesForWindows: SpacesForWindows?   // diagnostics only

    static func load() throws(Missing) -> SkyLight {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else {
            throw Missing(names: ["SkyLight.framework"])
        }
        var missing: [String] = []
        // SLS is the current name; older systems only export the CGS alias.
        func resolve<T>(_ name: String, _: T.Type) -> T? {
            guard let pointer = dlsym(handle, "SLS" + name) ?? dlsym(handle, "CGS" + name) else { return nil }
            return unsafeBitCast(pointer, to: T.self)
        }
        func require<T>(_ name: String, _ type: T.Type) -> T? {
            let fn = resolve(name, type)
            if fn == nil { missing.append("SLS" + name) }
            return fn
        }
        let connection = require("MainConnectionID", Connection.self)
        let create = require("SpaceCreate", SpaceCreate.self)
        let destroy = require("SpaceDestroy", SpaceDestroy.self)
        let level = require("SpaceSetAbsoluteLevel", SpaceSetLevel.self)
        let show = require("ShowSpaces", Spaces.self)
        let hide = require("HideSpaces", Spaces.self)
        let move = require("SpaceAddWindowsAndRemoveFromSpaces", MoveWindows.self)
        let remove = require("RemoveWindowsFromSpaces", RemoveWindows.self)
        guard let connection, let create, let destroy, let level, let show, let hide, let move, let remove else {
            throw Missing(names: missing)
        }
        return SkyLight(connection: connection(), spaceCreate: create, spaceDestroy: destroy, setLevel: level,
                        showSpaces: show, hideSpaces: hide, moveWindows: move, removeWindows: remove,
                        spacesForWindows: resolve("CopySpacesForWindows", SpacesForWindows.self))
    }
}

/// A private Space that floats above the lock screen while `shown`, and sinks to level 0 otherwise.
/// One per process; create it at start, `teardown()` before quitting.
@MainActor
public final class LockSpace {
    /// The lock screen's Space sits at 300; 400 is the slot macOS uses for notifications over it.
    public static let lockLevel: Int32 = 400
    /// Mask for "remove from every other Space" in SLSSpaceAddWindowsAndRemoveFromSpaces.
    private static let allSpaces: Int32 = 7

    public private(set) var state: LockLayerState
    public let spaceID: UInt64
    private let sky: SkyLight?

    public init() {
        let sky: SkyLight
        do { sky = try SkyLight.load() } catch {
            self.sky = nil; spaceID = 0; state = .unavailable("missing " + error.names.joined(separator: ", "))
            return
        }
        let id = sky.spaceCreate(sky.connection, 1, nil)
        guard id != 0 else {
            self.sky = nil; spaceID = 0; state = .unavailable("SLSSpaceCreate returned 0")
            return
        }
        // Sits at level 0 until a lock, so an empty shown Space never matters on the desktop.
        sky.setLevel(sky.connection, id, 0)
        sky.showSpaces(sky.connection, [NSNumber(value: id)] as CFArray)
        self.sky = sky; spaceID = id; state = .ready
    }

    /// Raises the Space above the lock screen and moves the windows into it. They must already have server ids.
    public func show(_ windows: [NSWindow]) {
        guard let sky, state == .ready || state == .hidden, !windows.isEmpty else { return }
        // Drawn before ordering in, so the first frame on the lock screen has content.
        windows.forEach { $0.displayIfNeeded() }
        sky.setLevel(sky.connection, spaceID, Self.lockLevel)
        windows.forEach { $0.orderFrontRegardless() }
        sky.moveWindows(sky.connection, spaceID, Self.ids(windows), Self.allSpaces)
        state = .shown
    }

    public func show(_ window: NSWindow) { show([window]) }

    /// Orders the windows out first, so nothing can flash on the desktop, then takes them out of the Space and sinks it.
    public func hide(_ windows: [NSWindow]) {
        guard let sky, state == .shown else { return }
        windows.forEach { $0.orderOut(nil) }
        sky.removeWindows(sky.connection, Self.ids(windows), [NSNumber(value: spaceID)] as CFArray)
        sky.setLevel(sky.connection, spaceID, 0)
        state = .hidden
    }

    public func hide(_ window: NSWindow) { hide([window]) }

    private static func ids(_ windows: [NSWindow]) -> CFArray { windows.map { NSNumber(value: $0.windowNumber) } as CFArray }

    /// Destroys the Space. Hide the window first. The layer is unavailable afterwards.
    public func teardown() {
        guard let sky, state != .unavailable("torn down") else { return }
        let ids = [NSNumber(value: spaceID)] as CFArray
        sky.hideSpaces(sky.connection, ids)
        sky.spaceDestroy(sky.connection, spaceID)
        state = .unavailable("torn down")
    }

    /// The Spaces the window server has `window` in, for checks and logs. Empty when the call is missing.
    public func spaces(of window: NSWindow) -> [UInt64] {
        guard let sky, let copy = sky.spacesForWindows else { return [] }
        let list = copy(sky.connection, Self.allSpaces, [NSNumber(value: window.windowNumber)] as CFArray)
        return (list?.takeRetainedValue() as? [NSNumber])?.map(\.uint64Value) ?? []
    }
}

/// Lock and unlock, from the distributed notifications, with the session dictionary as the source of truth at start.
@MainActor
public final class LockMonitor {
    public enum Screen: Sendable { case locked, unlocked }

    /// Public CoreGraphics; the key is undocumented but has been stable since 10.x.
    public static var current: Screen {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true ? .locked : .unlocked
    }

    private var observers: [NSObjectProtocol] = []

    /// Notifications can repeat; `onChange` must be idempotent (LockSpace's show and hide are).
    public init(onChange: @escaping @MainActor (Screen) -> Void) {
        let center = DistributedNotificationCenter.default()
        for (name, screen) in [("com.apple.screenIsLocked", Screen.locked), ("com.apple.screenIsUnlocked", .unlocked)] {
            observers.append(center.addObserver(forName: .init(name), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onChange(screen) }
            })
        }
    }

    public func stop() {
        observers.forEach(DistributedNotificationCenter.default().removeObserver)
        observers = []
    }
}
