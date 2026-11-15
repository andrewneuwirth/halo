import AppKit
import SwiftUI

/// What Customize shows for each module. Tabs (`hasTab`) can be reordered; every module can be turned off.
struct ModuleInfo {
    let name: String, symbol: String, detail: String
    /// Must match the module's `showsTab` (the self-check compares them).
    let hasTab: Bool
    /// A self-switching module's own on/off item in its menu: the card's switch already, so not repeated under it.
    var switchTitle: String? = nil

    static let builtIn: [ModuleID: ModuleInfo] = [
        .nowPlaying: .init(name: "Now Playing", symbol: "music.note", detail: "The song playing in any app, with controls, artwork and a waveform in the wings.", hasTab: true),
        .lyrics: .init(name: "Lyrics", symbol: "quote.bubble", detail: "Synced lyrics, and the current line under the notch while music plays.", hasTab: true),
        .timer: .init(name: "Timer", symbol: "timer", detail: "A quick countdown with a ring in the wings, and your Focus status.", hasTab: true),
        .notes: .init(name: "Notes", symbol: "note.text", detail: "A notepad that opens from the notch or with Control-Option-Command-N.", hasTab: true),
        .lights: .init(name: "Lights", symbol: "lightbulb", detail: "Your keyboard backlight, and Oasis lamps if you have them.", hasTab: true),
        .devices: .init(name: "Devices", symbol: "headphones", detail: "AirPods and Mac battery, the sound output, and per-app volume.", hasTab: true),
        .tray: .init(name: "Tray", symbol: "tray", detail: "Drop files on the notch to hold them for later.", hasTab: true),
        .weather: .init(name: "Weather", symbol: "cloud.sun", detail: "Local weather, air quality, sunrise and sunset.", hasTab: true),
        .controls: .init(name: "Controls", symbol: "slider.horizontal.3", detail: "Volume and brightness sliders and every setting, inside the notch.", hasTab: true),
        .link: .init(name: "iPhone", symbol: "iphone", detail: "Send files, links and the clipboard to and from the Halo iPhone app.", hasTab: false),
        .hud: .init(name: "Volume & Brightness", symbol: "speaker.wave.2", detail: "A notch HUD for the volume and brightness keys, external monitors included.", hasTab: false,
                    switchTitle: "Volume And Brightness HUD"),
        .awake: .init(name: "Keep Awake", symbol: "cup.and.saucer", detail: "Keep your Mac awake for a while, with a cup in the wings.", hasTab: false),
        .agents: .init(name: "Agent Alerts", symbol: "sparkles", detail: "Claude Code and Codex alerts drop down from the notch.", hasTab: false,
                       switchTitle: "Agent Alerts"),
        .updates: .init(name: "Updates", symbol: "arrow.down.circle", detail: "Checks Homebrew, npm, Sparkle and App Store apps for updates once a day.", hasTab: false),
        .lockScreen: .init(name: "Lock Screen", symbol: "lock", detail: "Battery, weather, timer and Now Playing on the lock screen.", hasTab: false),
    ]
}

extension ModuleID: Identifiable {
    var id: String { rawValue }
    private var info: ModuleInfo { Self.infos[self] ?? ModuleInfo(name: rawValue, symbol: "square.dashed", detail: "", hasTab: false) }
    var name: String { info.name }
    var symbol: String { info.symbol }
    var detail: String { info.detail }
    var hasTab: Bool { info.hasTab }
    var switchTitle: String? { info.switchTitle }
}

/// The first-launch walkthrough: shown to someone new, never to anyone who used Halo before.
enum Onboarding {
    /// No `onboarded` mark, no notch ever opened, nothing migrated from a previous id.
    static func isNewUser(_ d: UserDefaults = .standard) -> Bool {
        !d.bool(forKey: "onboarded") && d.object(forKey: "lastModule") == nil && d.object(forKey: "migratedFrom") == nil
    }

    static var showsWalkthrough: Bool { isNewUser() }

    @MainActor static func selfCheck() {
        let name = "halo-selfcheck-onboarding-\(UUID().uuidString)"
        guard let d = UserDefaults(suiteName: name) else { preconditionFailure("onboarding: suite") }
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }
        precondition(isNewUser(d), "onboarding: empty settings are a new user")
        d.set("timer", forKey: "lastModule")
        precondition(!isNewUser(d), "onboarding: someone who opened the notch is not new")
        d.removeObject(forKey: "lastModule"); d.set("com.example.old", forKey: "migratedFrom")
        precondition(!isNewUser(d), "onboarding: migrated settings are not new")
        let r = ModuleRegistry([], defaults: d), returning = r.off
        precondition(returning.isEmpty, "onboarding: a returning user keeps every module")
        let fresh = "halo-selfcheck-fresh-\(UUID().uuidString)"
        guard let f = UserDefaults(suiteName: fresh) else { preconditionFailure("onboarding: suite") }
        defer { UserDefaults.standard.removePersistentDomain(forName: fresh) }
        let n = ModuleRegistry([], defaults: f), newOff = n.off, expected = ModuleRegistry.offForNewUsers
        precondition(newOff == expected && f.object(forKey: "agentAlerts") as? Bool == false,
                     "onboarding: someone new starts without Updates and agent alerts")
    }
}

/// What the Customize pages read and change: the registry, or a stand-in for --customize-preview.
@MainActor protocol CustomizeStore: AnyObject {
    var order: [ModuleID] { get }
    var revision: Int { get }
    func isOn(_ id: ModuleID) -> Bool
    func setOn(_ id: ModuleID, _ on: Bool)
    func setOrder(_ ids: [ModuleID])
    /// The module's own settings (its right-click menu items), shown on its card while it is on.
    func options(_ id: ModuleID) -> [NSMenuItem]
    func pairPhone()
}

extension ModuleRegistry: CustomizeStore {
    func options(_ id: ModuleID) -> [NSMenuItem] {
        guard isOn(id), let items = (all.first { $0.id == id } as? MenuContributor)?.menuItems() else { return [] }
        return items.filter { $0.title != id.switchTitle }
    }

    func pairPhone() { phone?.openPairing() }
}
