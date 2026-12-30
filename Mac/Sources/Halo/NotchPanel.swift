import Carbon.HIToolbox
import SwiftUI
import MacToolsUpdates
import AppKit
import MacToolsKit

/// Whether a file drag is over the shape right now, so the drop overlay can answer it.
@MainActor @Observable
final class DragHover {
    var over = false
}

/// One notch per screen; one shared NotchController. The screen the pointer is on is the active one:
/// it shows the state, takes hover, clicks and drops. Every other screen rests as a bare notch.
/// Mouse monitors and screen watching live here once, never per screen.
@MainActor
final class NotchPanels {
    private let controller: NotchController
    private let registry: ModuleRegistry
    private let media: Media
    private var panels: [CGDirectDisplayID: NotchPanel] = [:]
    private var active: CGDirectDisplayID?
    /// Control-Shift-L put Halo away on every screen; the modules keep running.
    private var putAway = false
    private var hideKey: HotKey?
    private var monitors: [Any] = []
    private var inside = false
    private var dragBaseline = NSPasteboard(name: .drag).changeCount
    private var presentation: NSKeyValueObservation?
    /// Scroll over the notch: a two-finger sideways swipe skips a track, once per swipe.
    private var swipe = SwipeSkip()

    init(controller: NotchController, registry: ModuleRegistry, media: Media) {
        self.controller = controller
        self.registry = registry
        self.media = media

        // Mouse-only monitors need no Accessibility grant. Global sees events going to other apps,
        // local sees events going to Halo; a click in the menu bar strip may arrive by either.
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]
        let handle: (NSEvent) -> Void = { [weak self] event in
            let type = event.type
            MainActor.assumeIsolated { self?.mouse(type) }
        }
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handle) as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: mask) { handle($0); return $0 } as Any)
        // Scrolls reach Halo only while the pointer is on the shape (the window takes events then).
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.scrolled(event) }
            return event
        } as Any)

        let replace: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.place() } }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main, using: replace)
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.didActivateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main, using: replace)
        }
        // The notifications above can arrive before the system has updated this value, so watch it too.
        presentation = NSApp.observe(\.currentSystemPresentationOptions) { [weak self] _, _ in
            Task { @MainActor in self?.place() }
        }
        watchKeyboard()
        hideKey = HotKey(id: 2, key: kVK_ANSI_L, modifiers: controlKey | shiftKey) { [weak self] in self?.toggleAway() }
        if hideKey == nil { NSLog("Halo: Control-Shift-L is taken; Halo can't be hidden by shortcut") }
    }

    private func toggleAway() {
        putAway.toggle()
        place()
        for panel in panels.values { if putAway { panel.orderOut(nil) } else { panel.orderFrontRegardless() } }
    }

    // MARK: Keyboard

    /// The app whose window had the keyboard before the notepad took it.
    private var keyboardOwner: NSRunningApplication?

    /// The active panel becomes key while the notch is open on a typing page, and only then.
    private func watchKeyboard() {
        withObservationTracking {
            if case .expanded(let id) = controller.state { _ = controller.typing(id) }   // also tracks wantsKeyboard
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.updateKeyboard()
                self?.watchKeyboard()
            }
        }
    }

    private func updateKeyboard() {
        let typing: Bool = if case .expanded(let id) = controller.state { controller.typing(id) } else { false }
        guard let panel = active.flatMap({ panels[$0] }) else { return }
        if typing, !panel.isKeyWindow {
            let front = NSWorkspace.shared.frontmostApplication
            keyboardOwner = front?.processIdentifier == getpid() ? keyboardOwner : front
            panel.keyAllowed = true
            NSApp.activate()            // an accessory app must be active for its panel to take typing
            panel.makeKeyAndOrderFront(nil)
        } else if !typing, panels.values.contains(where: \.keyAllowed) {
            for panel in panels.values where panel.keyAllowed {
                panel.keyAllowed = false
                panel.resignKey()
            }
            // Hand the keyboard back to whoever had it.
            if NSApp.isActive { keyboardOwner?.activate() }
            keyboardOwner = nil
        }
    }

    /// Finds the screens and fullscreen state again: a panel per screen, the active one told to the controller.
    func place() {
        let geometries = NotchGeometry.all()
        let spaceFullscreen = NSApp.currentSystemPresentationOptions.contains(.fullScreen)
        for gone in Set(panels.keys).subtracting(geometries.map(\.display)) {
            panels.removeValue(forKey: gone)?.close()
        }
        for geometry in geometries {
            let panel = panels[geometry.display] ?? NotchPanel(controller: controller, registry: registry)
            panels[geometry.display] = panel
            panel.place(geometry, fullscreen: geometry.isFullscreen(activeSpaceFullscreen: spaceFullscreen))
            if putAway, panel.isVisible { panel.orderOut(nil) }   // a screen connected meanwhile
        }
        if active.map({ panels[$0] == nil }) ?? true { active = geometries.first?.display }
        activate(active)
        track(force: false)
    }

    // MARK: Pointer

    private func mouse(_ type: NSEvent.EventType) {
        let point = NSEvent.mouseLocation
        follow(point)
        switch type {
        case .leftMouseDown:
            // Every drag starts here, before its pasteboard write. A drag out of the tray swallows the mouse up.
            dragBaseline = NSPasteboard(name: .drag).changeCount
            if controller.hitRect.contains(point) {
                controller.click()   // click() ignores an open notch
            } else if case .expanded(let id) = controller.state, controller.typing(id) {
                controller.collapse()   // a click elsewhere puts the notepad away
            }
        case .leftMouseDragged:
            let drag = NSPasteboard(name: .drag)
            if drag.changeCount != dragBaseline, drag.types?.contains(.fileURL) == true {
                controller.dragNear(controller.guardRect.contains(point))
            }
        case .leftMouseUp:
            dragBaseline = NSPasteboard(name: .drag).changeCount
            controller.dragNear(false)
        default:
            break
        }
        // On mouse up ask again even if nothing changed: a held button had been blocking the collapse.
        track(force: type == .leftMouseUp)
    }

    /// Content follows the pointer to another screen, but never pulls an open notch out from under it.
    private func follow(_ point: NSPoint) {
        guard panels.count > 1,
              // One point taller: a pointer pushed against the top edge reports y == maxY.
              let screen = panels.first(where: { panel in
                  panel.value.geometry.map { CGRect(origin: $0.screenFrame.origin,
                                                    size: CGSize(width: $0.screenFrame.width, height: $0.screenFrame.height + 1)).contains(point) } == true
              })?.key,
              screen != active else { return }
        switch controller.state {
        case .peek, .expanded, .dropTarget: return
        case .hidden, .idle, .activity, .flash: break
        }
        withAnimation(HaloMotion.nudge) { activate(screen) }
    }

    private func activate(_ display: CGDirectDisplayID?) {
        active = display
        for (id, panel) in panels { panel.place.active = id == display }
        guard !putAway, let panel = display.flatMap({ panels[$0] }) else { controller.place(nil, fullscreen: false); return }
        controller.place(panel.geometry, fullscreen: panel.place.fullscreen)
    }

    private func track(force: Bool) {
        let now = controller.hitRect.contains(NSEvent.mouseLocation)
        if now != inside || force {
            inside = now
            controller.pointer(inside: now)
        }
        // The window must take events to receive a drop, even before the pointer reaches the shape.
        for (id, panel) in panels {
            let wanted = !(id == active && (inside || controller.state == .dropTarget))
            if panel.ignoresMouseEvents != wanted { panel.ignoresMouseEvents = wanted }
        }
    }

    private func scrolled(_ event: NSEvent) {
        guard controller.hitRect.contains(NSEvent.mouseLocation), let skip = swipe.feed(event) else { return }
        if media.track != nil { media.send(skip) }
    }
}

/// A two-finger sideways swipe on the notch: one skip per swipe, never from momentum.
struct SwipeSkip {
    private var travelled: CGFloat = 0
    private var fired = false

    /// Fingers moving left: next; right: previous. nil until a swipe has gone far enough, and after it fired.
    mutating func feed(_ event: NSEvent) -> MediaCommand? {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return nil }
        if event.phase.contains(.began) { travelled = 0; fired = false }
        // With natural scrolling the delta follows the fingers; otherwise it is reversed.
        let dx = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        return step(dx: dx, dy: event.scrollingDeltaY, ended: event.phase.contains(.ended) || event.phase.contains(.cancelled))
    }

    /// dx in finger direction (positive = right).
    mutating func step(dx: CGFloat, dy: CGFloat, ended: Bool) -> MediaCommand? {
        defer { if ended { travelled = 0; fired = false } }
        guard !fired, abs(dx) > abs(dy) else { return nil }
        travelled += dx
        guard abs(travelled) >= HaloMetrics.swipeSkip else { return nil }
        fired = true
        return travelled < 0 ? .next : .previous
    }

    static func selfCheck() {
        var swipe = SwipeSkip()
        precondition(swipe.step(dx: -20, dy: 0, ended: false) == nil)
        precondition(swipe.step(dx: -40, dy: 0, ended: false) == .next, "far enough left skips forward")
        precondition(swipe.step(dx: -80, dy: 0, ended: false) == nil, "once per swipe")
        precondition(swipe.step(dx: 0, dy: 0, ended: true) == nil)
        precondition(swipe.step(dx: 70, dy: 2, ended: false) == .previous)
        var vertical = SwipeSkip()
        precondition(vertical.step(dx: 70, dy: 90, ended: false) == nil, "a vertical scroll is not a swipe")
    }
}

/// What one screen's notch draws: the shared state when the pointer is on its screen, else rest.
@MainActor @Observable
final class PanelPlace {
    var active = false
    var metrics = HaloMetrics.fallback
    var fullscreen = false
    var fake = false

    /// The state of a screen the pointer is not on: a bare notch (hidden over fullscreen if drawn).
    var inactiveState: NotchState { fake && fullscreen ? .hidden : .idle }
}

/// One screen's window: fixed, transparent, far bigger than the shape, click-through except over it.
/// Its frame never changes with state; all motion is SwiftUI inside it.
@MainActor
final class NotchPanel: NSPanel {
    let place = PanelPlace()
    private(set) var geometry: NotchGeometry?

    init(controller: NotchController, registry: ModuleRegistry) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu      // above the menu bar and its status items
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        contentView = NotchHostView(controller: controller, registry: registry, place: place)
        orderFrontRegardless()
    }

    /// The notepad takes the keyboard while it is open; otherwise Halo never becomes key.
    override var canBecomeKey: Bool { keyAllowed }
    var keyAllowed = false

    /// Halo has no Edit menu (no menu bar at all), so ⌘A/C/V/X/Z never reach the notepad on their own.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let action: Selector? = switch (mods, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "a"): #selector(NSText.selectAll(_:))
        case (.command, "c"): #selector(NSText.copy(_:))
        case (.command, "v"): #selector(NSText.paste(_:))
        case (.command, "x"): #selector(NSText.cut(_:))
        case (.command, "z"): Selector(("undo:"))
        case ([.command, .shift], "z"): Selector(("redo:"))
        default: nil
        }
        if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// The top edge is the physical top of the screen, over the menu bar: never let AppKit nudge it down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func place(_ geometry: NotchGeometry, fullscreen: Bool) {
        self.geometry = geometry
        let metrics = HaloMetrics(geometry)
        let size = metrics.container
        let target = CGRect(x: geometry.centreX - size.width / 2, y: geometry.screenFrame.maxY - size.height,
                            width: size.width, height: size.height)
        if frame != target { setFrame(target, display: true) }
        if place.metrics != metrics { place.metrics = metrics }
        if place.fullscreen != fullscreen { place.fullscreen = fullscreen }
        if place.fake != geometry.fake { place.fake = geometry.fake }
    }
}

/// The panel's content: takes file drops for the shape and hosts the SwiftUI notch.
final class NotchHostView: NSView {
    private let controller: NotchController
    private let hover = DragHover()

    init(controller: NotchController, registry: ModuleRegistry, place: PanelPlace) {
        self.controller = controller
        super.init(frame: .zero)
        let hosting = NotchHostingView(rootView: NotchView(controller: controller, registry: registry, drag: hover, place: place))
        hosting.sizingOptions = []
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation() }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation() }
    override func draggingExited(_ sender: NSDraggingInfo?) { hover.over = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { hover.over = false }

    private func operation() -> NSDragOperation {
        hover.over = controller.hitRect.contains(NSEvent.mouseLocation)
        return hover.over ? .copy : []
    }

    /// Hands over the URLs only: the files themselves are never read.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard hover.over, !urls.isEmpty else { return false }
        controller.dropped(urls)
        return true
    }
}

final class NotchHostingView: NSHostingView<NotchView> {
    // Otherwise SwiftUI pushes the content below the notch's safe area.
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
    override var safeAreaRect: NSRect { bounds }

    // Halo is never the active app, so every click is a first click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The whole settings surface.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        // NSHostingView answers menu validation with "no" for actions it doesn't know, which greyed out every item.
        menu.autoenablesItems = false
        menu.addItem(withTitle: "Customize Halo…", action: #selector(customize), keyEquivalent: "").target = self
        menu.addItem(AppUpdater.shared.menuItem())
        menu.addItem(.separator())
        appSettings().forEach(menu.addItem)
        if let phone = rootView.registry.phone {
            menu.addItem(.separator())
            let pair = menu.addItem(withTitle: phone.isPairingOpen ? "Stop Pairing" : "Pair iPhone",
                                    action: #selector(togglePairing), keyEquivalent: "")
            pair.target = self
            if let name = phone.phoneName {
                menu.addItem(withTitle: "Connected to \(name)", action: nil, keyEquivalent: "").isEnabled = false
                menu.addItem(withTitle: "Forget \(name)", action: #selector(forgetPhone), keyEquivalent: "").target = self
            }
        }
        for items in moduleSettings(rootView.registry) {
            menu.addItem(.separator())
            items.forEach(menu.addItem)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Halo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        return menu
    }

    @objc private func togglePairing() {
        guard let phone = rootView.registry.phone else { return }
        if phone.isPairingOpen { phone.closePairing() } else { phone.openPairing() }
    }

    @objc private func customize() { CustomizeWindow.show(rootView.registry) }

    @objc private func forgetPhone() { rootView.registry.phone?.forgetPhone() }
}

/// Halo's own settings, shared by the right-click menu and the Controls page.
@MainActor func appSettings() -> [NSMenuItem] {
    [MenuAction("Open at Login", on: LoginItem.isEnabled) { if !LoginItem.set(!LoginItem.isEnabled) { NSSound.beep() } },
     MenuAction("Lock Screen Widgets", on: LockLayer.enabled) { LockLayer.enabled.toggle() }]
}

/// Each module's menu items, one group per module that has any.
@MainActor func moduleSettings(_ registry: ModuleRegistry) -> [[NSMenuItem]] {
    registry.modules.compactMap { ($0 as? MenuContributor)?.menuItems() }.filter { !$0.isEmpty }
}
