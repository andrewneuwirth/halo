import SwiftUI
import AppKit
import MacToolsKit

/// A module's identity, saved by its raw value (tab order, which are off, the last page). The built-in ones are below;
/// a module compiled in from the optional private folder (see Package.swift) adds its own with `ModuleID.add`.
struct ModuleID: RawRepresentable, Hashable, Sendable {
    let rawValue: String
    private init(_ raw: String) { rawValue = raw }
    /// Known ids only, so an unknown saved name is skipped.
    init?(rawValue: String) {
        guard let known = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = known
    }

    static let nowPlaying = ModuleID("nowPlaying"), lyrics = ModuleID("lyrics"), timer = ModuleID("timer"),
               notes = ModuleID("notes"), lights = ModuleID("lights"), devices = ModuleID("devices"), tray = ModuleID("tray"),
               weather = ModuleID("weather"), controls = ModuleID("controls")    // tabs; this order is the tab order
    static let link = ModuleID("link"), hud = ModuleID("hud"), awake = ModuleID("awake"), agents = ModuleID("agents"),
               updates = ModuleID("updates"), lockScreen = ModuleID("lockScreen")   // no tab (showsTab false)

    /// The built-in ids, then any added ones. Set before any module or the registry reads it (at launch, in main).
    nonisolated(unsafe) private(set) static var allCases: [ModuleID] = [.nowPlaying, .lyrics, .timer, .notes, .lights, .devices,
                                                                        .tray, .weather, .controls, .link, .hud, .awake,
                                                                        .agents, .updates, .lockScreen]
    /// Modules whose flash pill grows a card (`NotchAlert`) and that show over fullscreen; the first urgent one wins.
    nonisolated(unsafe) private(set) static var cards: [ModuleID] = [.agents]
    nonisolated(unsafe) private(set) static var infos: [ModuleID: ModuleInfo] = ModuleInfo.builtIn

    /// A module from the private folder: a new id after the built-in ones. `card`: its flash grows a card, above agent alerts.
    static func add(_ raw: String, _ info: ModuleInfo, card: Bool = false) -> ModuleID {
        let id = ModuleID(raw)
        precondition(!allCases.contains(id), "module id \(raw) is taken")
        allCases.append(id)
        infos[id] = info
        if card { cards.insert(id, at: 0) }
        return id
    }
}

/// What a module wants from the collapsed notch right now.
enum HaloSignal: Equatable {
    case none       // nothing to show
    case ambient    // show my wing views while resting (music playing, timer running)
    case urgent     // hold the wide pill until I change this (timer finished)
}

/// Which collapsed slot a compact view is being drawn in. Sizes: metrics.wingSlot, metrics.flashSlot.
enum PillSlot { case wing, flash }

@MainActor
protocol HaloModule: AnyObject {
    var id: ModuleID { get }
    var title: String { get }          // Title Case; tab tooltip and accessibility label
    var symbol: String { get }         // SF Symbol name for the tab
    var priority: Int { get }          // higher wins the wings when several modules signal
    var signal: HaloSignal { get }     // must read @Observable state, so the registry sees changes
    var showsTab: Bool { get }         // false: reached only through its flash pill or expand(_:) (the strip holds six tabs)

    func start(_ halo: HaloContext)    // at launch after every module exists, and again when turned back on in Customize
    func stop()                        // at quit; must undo everything start did, so start can run again
    func disable()                     // turned off in Customize: stop, plus anything that should not resume (default: stop)

    func compactLeading(_ slot: PillSlot) -> AnyView    // left of the notch
    func compactTrailing(_ slot: PillSlot) -> AnyView   // right of the notch
    func expanded() -> AnyView                          // fills metrics.content; exists only while open on this module

    func selfCheck()                   // precondition-based checks of pure logic; no I/O, no network
}

extension HaloModule {
    var priority: Int { 0 }
    var signal: HaloSignal { .none }
    var showsTab: Bool { true }
    func stop() {}
    func disable() { stop() }
    func compactLeading(_ slot: PillSlot) -> AnyView { AnyView(EmptyView()) }
    func compactTrailing(_ slot: PillSlot) -> AnyView { AnyView(EmptyView()) }
    func selfCheck() {}
}

/// A module that keeps its own on/off setting (its key predates Customize, and other apps may read it). It always
/// runs `start`; off, it does no work. Customize turns it on and off through this instead of start/stop.
@MainActor
protocol SelfSwitching: AnyObject {
    var isOn: Bool { get }
    func setOn(_ on: Bool)
}

/// A module with settings or actions in the notch's right-click menu (the whole settings surface).
@MainActor
protocol MenuContributor: AnyObject {
    func menuItems() -> [NSMenuItem]
}

/// A menu item that runs a closure. `on` draws the checkmark.
final class MenuAction: NSMenuItem {
    private let run: () -> Void
    /// Made with `on:`: a setting (the Controls page draws it as a switch), not a one-off action.
    let isToggle: Bool
    /// A colour the Controls page draws beside the title ("#FF8000"): the last picked colour.
    var swatch: String?
    /// Kept off the Controls page (its room is for the main switches); still on the Customize card and the right-click menu.
    var offControls = false

    init(_ title: String, on: Bool? = nil, enabled: Bool = true, _ run: @escaping () -> Void) {
        self.run = run
        isToggle = on != nil
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
        isEnabled = enabled
        if let on { state = on ? .on : .off }
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc func runAction() { run() }
}

/// A module whose page takes typing (Notes). While the notch is open on it, the panel becomes key,
/// a pointer leaving does not close it (Escape, a click elsewhere or its shortcut does), and the
/// keyboard goes back to the app in front when it closes. `wantsKeyboard` (observable) limits that to while it is true:
/// the timer takes the keyboard only while its custom-time field is open.
@MainActor
protocol TypingModule: AnyObject {
    var wantsKeyboard: Bool { get }
}
extension TypingModule {
    var wantsKeyboard: Bool { true }
}

/// A line of text shown under the closed notch while something is playing (the current lyric).
@MainActor
protocol NotchCaption: AnyObject {
    /// nil: no line. Observable; change it at most a few times a second.
    var caption: String? { get }
}

/// A module whose flash pill grows into a card under the notch row (an agent alert), `HaloMetrics.alertBody` tall.
/// Only the ids in `ModuleID.cards` flash this way (the size is fixed in `HaloMetrics.shape`).
@MainActor
protocol NotchAlert: AnyObject {
    func alertBody() -> AnyView
}

/// A module that takes files dropped on the notch. The first registered conformer receives them.
@MainActor
protocol FileDropReceiver: AnyObject {
    func receive(_ urls: [URL])
}

/// A module that can start the notch countdown for another one (the iPhone's timer action).
@MainActor
protocol TimerStarter: AnyObject {
    func startTimer(seconds: Int)
}

/// The iPhone link, for the tray's "Send to iPhone" and the right-click menu. The first registered conformer.
@MainActor
protocol PhoneLink: AnyObject {
    /// The connected iPhone's name; nil while none is connected. Observable.
    var phoneName: String? { get }
    /// Whether a new iPhone may pair right now (the code shows in the notch once it asks).
    var isPairingOpen: Bool { get }
    func sendToPhone(_ urls: [URL])
    func openPairing()
    func closePairing()
    /// Unpairs the connected iPhone.
    func forgetPhone()
}

/// Every module, which of them are on (Customize), and their order. `modules` is the running ones in the saved
/// order: the tab order, and the tie-break for the wings. Saved as UserDefaults `modules.order` and `modules.off`.
@MainActor @Observable
final class ModuleRegistry {
    let all: [any HaloModule]                           // ModuleID order
    private(set) var order: [ModuleID]
    private(set) var off: Set<ModuleID>
    /// Bumped on every change, so views that also show a self-switching module's own setting redraw.
    private(set) var revision = 0

    @ObservationIgnored private var halo: HaloContext?
    @ObservationIgnored private let defaults: UserDefaults

    init(_ modules: [any HaloModule], defaults: UserDefaults = .standard) {
        all = modules
        self.defaults = defaults
        order = Self.parse(defaults.stringArray(forKey: "modules.order"))
        if let saved = defaults.stringArray(forKey: "modules.off") {
            off = Set(saved.compactMap(ModuleID.init(rawValue:)))
        } else {
            // First run of this version. Someone new starts without the modules that need the developer's own setup;
            // anyone who used Halo before keeps everything as it was.
            off = Onboarding.isNewUser(defaults) ? Self.offForNewUsers : []
            if Onboarding.isNewUser(defaults) { defaults.set(false, forKey: "agentAlerts") }
            defaults.set(off.map(\.rawValue).sorted(), forKey: "modules.off")
        }
    }

    static let offForNewUsers: Set<ModuleID> = [.updates]

    /// The saved order, read leniently: unknown names are skipped and modules missing from it go last, in ModuleID order.
    static func parse(_ names: [String]?) -> [ModuleID] {
        var seen = Set<ModuleID>()
        let saved = (names ?? []).compactMap(ModuleID.init(rawValue:)).filter { seen.insert($0).inserted }
        return saved + ModuleID.allCases.filter { !seen.contains($0) }
    }

    /// The running modules, in the saved order. Self-switching ones always run (off, they idle).
    var modules: [any HaloModule] {
        order.compactMap { id in all.first { $0.id == id } }.filter { $0 is SelfSwitching || !off.contains($0.id) }
    }

    func module(_ id: ModuleID) -> (any HaloModule)? { modules.first { $0.id == id } }

    func isOn(_ id: ModuleID) -> Bool {
        guard let m = all.first(where: { $0.id == id }) else { return false }
        return (m as? SelfSwitching)?.isOn ?? !off.contains(id)
    }

    /// Starts the running modules and the media reader if anything needs it. Once, at launch.
    func start(_ halo: HaloContext) {
        self.halo = halo
        syncMedia()
        modules.forEach { $0.start(halo) }
    }

    /// Turns a module on or off, live: off stops its work (observers, timers, helpers), on starts it again.
    func setOn(_ id: ModuleID, _ on: Bool) {
        guard let m = all.first(where: { $0.id == id }), isOn(id) != on else { return }
        if let s = m as? SelfSwitching {
            s.setOn(on)
        } else if on {
            off.remove(id)
            syncMedia()
            if let halo { m.start(halo) }
        } else {
            if case .expanded(id) = halo?.notch.state { halo?.notch.collapse() }
            off.insert(id)
            m.disable()
            syncMedia()
        }
        defaults.set(off.map(\.rawValue).sorted(), forKey: "modules.off")
        revision += 1
    }

    func setOrder(_ ids: [ModuleID]) {
        order = Self.parse(ids.map(\.rawValue))
        defaults.set(order.map(\.rawValue), forKey: "modules.order")
        revision += 1
    }

    /// The Now Playing reader (a perl child) runs only while something shows or sends what it reads.
    private func syncMedia() {
        guard let media = halo?.media else { return }
        let needed = [ModuleID.nowPlaying, .lyrics, .link, .lockScreen].contains { isOn($0) }
        needed ? media.start() : media.stop()
    }

    var phone: (any PhoneLink)? { modules.lazy.compactMap { $0 as? PhoneLink }.first }

    var caption: String? { modules.lazy.compactMap { ($0 as? NotchCaption)?.caption }.first }

    /// Modules whose signal is not .none: urgent first, then priority descending, then the saved order.
    var active: [any HaloModule] {
        modules.enumerated()
            .filter { $0.element.signal != .none }
            .sorted {
                ($0.element.signal == .urgent ? 0 : 1, -$0.element.priority, $0.offset)
                    < ($1.element.signal == .urgent ? 0 : 1, -$1.element.priority, $1.offset)
            }
            .map(\.element)
    }

    static func selfCheck() {
        precondition(parse(nil) == ModuleID.allCases, "registry: no saved order means ModuleID order")
        let mixed = parse(["weather", "nope", "timer", "weather"])
        precondition(mixed.prefix(2) == [.weather, .timer] && mixed.count == ModuleID.allCases.count, "registry: lenient order")
    }
}

/// Everything a module may reach. Handed to start(_:); keep the reference.
@MainActor
final class HaloContext {
    let notch: NotchController
    let media: Media
    let registry: ModuleRegistry

    init(notch: NotchController, media: Media, registry: ModuleRegistry) {
        self.notch = notch
        self.media = media
        self.registry = registry
    }
}

extension EnvironmentValues {
    @Entry var haloMetrics: HaloMetrics = .fallback     // set by NotchView on every module view
}
