import AppKit

/// The MacBook keyboard backlight, through CoreBrightness's `KeyboardBrightnessClient` (private, looked up at run time
/// like the HUD's DisplayServices brightness; the menu bar's Keyboard Brightness uses the same client). Nil when the
/// class or selectors are missing (no backlit keyboard, or a macOS that renamed them): the row is then not shown.
@MainActor @Observable
final class KeyboardLight {
    static let shared = KeyboardLight()

    /// 0...1; nil when unavailable.
    private(set) var level: Double?
    /// The last level above zero, so the icon's tap turns it back on where it was.
    private var lastOn: Double { UserDefaults.standard.object(forKey: "keyboardLightLast") as? Double ?? 0.5 }

    private typealias Get = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias Put = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    private let client: NSObject?
    private let id: UInt64
    private let get = NSSelectorFromString("brightnessForKeyboard:")
    private let put = NSSelectorFromString("setBrightness:forKeyboard:")

    private init() {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        let made = (NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type)?.init()
        let ids = made?.responds(to: NSSelectorFromString("copyKeyboardBacklightIDs")) == true
            ? made?.perform(NSSelectorFromString("copyKeyboardBacklightIDs"))?.takeRetainedValue() as? [NSNumber] : nil
        if let made, made.responds(to: get), made.responds(to: put), let first = ids?.first {
            client = made
            id = first.uint64Value
        } else {
            client = nil
            id = 0
        }
        refresh()
    }

    var isOn: Bool { (level ?? 0) > 0.005 }

    /// Read again: macOS's automatic keyboard brightness moves it on its own.
    func refresh() {
        guard let client else { return }
        level = Double(unsafeBitCast(client.method(for: get), to: Get.self)(client, get, id))
    }

    func set(_ value: Double) {
        guard let client else { return }
        let v = min(max(value, 0), 1)
        if unsafeBitCast(client.method(for: put), to: Put.self)(client, put, Float(v), id) {
            level = v
            if v > 0.005 { UserDefaults.standard.set(v, forKey: "keyboardLightLast") }
        }
    }

    func toggle() { set(isOn ? 0 : lastOn) }
}
