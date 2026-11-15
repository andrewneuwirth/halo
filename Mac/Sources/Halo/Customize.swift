import AppKit
import SwiftUI

/// What Customize shows for each module. Tabs (`hasTab`) can be reordered; every module can be turned off.
extension ModuleID: Identifiable {
    var id: String { rawValue }

    var name: String {
        switch self {
        case .nowPlaying: "Now Playing"
        case .lyrics: "Lyrics"
        case .timer: "Timer"
        case .notes: "Notes"
        case .lights: "Lights"
        case .devices: "Devices"
        case .tray: "Tray"
        case .weather: "Weather"
        case .controls: "Controls"
        case .link: "iPhone"
        case .hud: "Volume & Brightness"
        case .awake: "Keep Awake"
        case .agents: "Agent Alerts"
        case .tars: "Tars Voice"
        case .updates: "Updates"
        case .lockScreen: "Lock Screen"
        }
    }

    var symbol: String {
        switch self {
        case .nowPlaying: "music.note"
        case .lyrics: "quote.bubble"
        case .timer: "timer"
        case .notes: "note.text"
        case .lights: "lightbulb"
        case .devices: "headphones"
        case .tray: "tray"
        case .weather: "cloud.sun"
        case .controls: "slider.horizontal.3"
        case .link: "iphone"
        case .hud: "speaker.wave.2"
        case .awake: "cup.and.saucer"
        case .agents: "sparkles"
        case .tars: "waveform"
        case .updates: "arrow.down.circle"
        case .lockScreen: "lock"
        }
    }

    var detail: String {
        switch self {
        case .nowPlaying: "The song playing in any app, with controls, artwork and a waveform in the wings."
        case .lyrics: "Synced lyrics, and the current line under the notch while music plays."
        case .timer: "A quick countdown with a ring in the wings, and your Focus status."
        case .notes: "A notepad that opens from the notch or with Control-Option-Command-N."
        case .lights: "Your keyboard backlight, and Oasis lamps if you have them."
        case .devices: "AirPods and Mac battery, the sound output, and per-app volume."
        case .tray: "Drop files on the notch to hold them for later."
        case .weather: "Local weather, air quality, sunrise and sunset."
        case .controls: "Volume and brightness sliders and every setting, inside the notch."
        case .link: "Send files, links and the clipboard to and from the Halo iPhone app."
        case .hud: "A notch HUD for the volume and brightness keys, external monitors included."
        case .awake: "Keep your Mac awake for a while, with a cup in the wings."
        case .agents: "Claude Code and Codex alerts drop down from the notch."
        case .tars: "A voice assistant with a wake word. Needs the Tars setup from the repo."
        case .updates: "Checks Homebrew, npm, Sparkle and App Store apps for updates once a day."
        case .lockScreen: "Battery, weather, timer and Now Playing on the lock screen."
        }
    }

    /// Must match each module's `showsTab` (the self-check compares them).
    var hasTab: Bool {
        switch self {
        case .nowPlaying, .lyrics, .timer, .notes, .lights, .devices, .tray, .weather, .controls: true
        case .link, .hud, .awake, .agents, .tars, .updates, .lockScreen: false
        }
    }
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
        // A self-switching module's own on/off item is the card's switch already.
        let same: Set<String> = ["Agent Alerts", "Volume And Brightness HUD", "Tars Wake Word"]
        return items.filter { !same.contains($0.title) }
    }

    func pairPhone() { phone?.openPairing() }
}
