import SwiftUI
import AppKit
import MacToolsKit

enum ModuleID: String, CaseIterable, Codable {
    case nowPlaying, lyrics, timer, notes, lights, devices, tray, weather, controls   // this order is the tab order
    case link, hud, awake, agents, tars, updates                     // no tab (showsTab false)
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

    func start(_ halo: HaloContext)    // called once at launch, after every module exists
    func stop()                        // called from applicationWillTerminate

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
    func compactLeading(_ slot: PillSlot) -> AnyView { AnyView(EmptyView()) }
    func compactTrailing(_ slot: PillSlot) -> AnyView { AnyView(EmptyView()) }
    func selfCheck() {}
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
/// keyboard goes back to the app in front when it closes.
@MainActor
protocol TypingModule: AnyObject {}

/// A line of text shown under the closed notch while something is playing (the current lyric).
@MainActor
protocol NotchCaption: AnyObject {
    /// nil: no line. Observable; change it at most a few times a second.
    var caption: String? { get }
}

/// A module whose flash pill grows into a card under the notch row (an agent alert), `HaloMetrics.alertBody` tall.
/// Only `.agents` and `.tars` flash this way (the size is fixed in `HaloMetrics.shape`).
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

@MainActor @Observable
final class ModuleRegistry {
    let modules: [any HaloModule]                       // tab order

    init(_ modules: [any HaloModule]) { self.modules = modules }

    func module(_ id: ModuleID) -> (any HaloModule)? { modules.first { $0.id == id } }

    var phone: (any PhoneLink)? { modules.lazy.compactMap { $0 as? PhoneLink }.first }

    var caption: String? { modules.lazy.compactMap { ($0 as? NotchCaption)?.caption }.first }

    /// Modules whose signal is not .none: urgent first, then priority descending, then tab order.
    var active: [any HaloModule] {
        modules.enumerated()
            .filter { $0.element.signal != .none }
            .sorted {
                ($0.element.signal == .urgent ? 0 : 1, -$0.element.priority, $0.offset)
                    < ($1.element.signal == .urgent ? 0 : 1, -$1.element.priority, $1.offset)
            }
            .map(\.element)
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
