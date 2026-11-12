import SwiftUI
import AppKit
import MacToolsKit

enum NotchState: Equatable {
    case hidden                 // no usable screen, or fullscreen on a notchless screen
    case idle                   // exactly the notch; nothing drawn outside it
    case activity(ModuleID)     // resting with wings: the top signalling module (a second one is derived)
    case flash(ModuleID)        // short wide pill: something just happened, or a module is urgent
    case peek                   // pointer is on the shape; resting content, slightly grown
    case expanded(ModuleID)     // open on one module
    case dropTarget             // a file drag is near; open and waiting for the drop
}

enum NotchLogic {
    /// The state Halo returns to when nothing is happening. `active` is already sorted (ModuleRegistry.active).
    nonisolated static func rest(active: [(id: ModuleID, signal: HaloSignal)],
                                 fullscreen: Bool, hasNotch: Bool, hasGeometry: Bool) -> NotchState {
        guard hasGeometry else { return .hidden }
        // An agent alert shows over fullscreen too, like the banner it replaced (it is a window, not a notification).
        // Tars too: he asked, so the answer shows wherever he is.
        if fullscreen, let card = [ModuleID.tars, .agents].first(where: { id in active.contains { $0.id == id && $0.signal == .urgent } }) {
            return .flash(card)
        }
        guard hasNotch || !fullscreen else { return .hidden }
        guard !fullscreen, let first = active.first else { return .idle }
        return first.signal == .urgent ? .flash(first.id) : .activity(first.id)
    }

    /// A shape hung from the top of the screen, in screen coordinates. One point taller than the
    /// screen: a pointer pushed against the top edge reports y == top, which CGRect.contains leaves out.
    nonisolated static func screenRect(size: CGSize, centreX: CGFloat, top: CGFloat, topOffset: CGFloat,
                                       extraBottom: CGFloat) -> CGRect {
        let height = topOffset + size.height + extraBottom
        return CGRect(x: centreX - size.width / 2, y: top - height, width: size.width, height: height + 1)
    }

    static func selfCheck() {
        let edge = screenRect(size: CGSize(width: 185, height: 32), centreX: 700, top: 900, topOffset: 0, extraBottom: 1)
        precondition(edge.contains(CGPoint(x: 700, y: 900)), "the top row of the screen is inside")
        precondition(edge.minY == 867 && !edge.contains(CGPoint(x: 700, y: 866)))
        let music = (id: ModuleID.nowPlaying, signal: HaloSignal.ambient)
        let done = (id: ModuleID.timer, signal: HaloSignal.urgent)
        func rest(_ active: [(id: ModuleID, signal: HaloSignal)], fullscreen: Bool = false,
                  hasNotch: Bool = true, hasGeometry: Bool = true) -> NotchState {
            NotchLogic.rest(active: active, fullscreen: fullscreen, hasNotch: hasNotch, hasGeometry: hasGeometry)
        }
        precondition(rest([]) == .idle)
        precondition(rest([music]) == .activity(.nowPlaying))
        precondition(rest([done, music]) == .flash(.timer))
        precondition(rest([done, music], fullscreen: true) == .idle)
        precondition(rest([music], fullscreen: true, hasNotch: false) == .hidden)
        precondition(rest([music], hasNotch: false) == .activity(.nowPlaying))
        precondition(rest([music], hasGeometry: false) == .hidden)
        let alert = (id: ModuleID.agents, signal: HaloSignal.urgent)
        precondition(rest([alert, music]) == .flash(.agents))
        precondition(rest([music, alert], fullscreen: true) == .flash(.agents), "an agent alert shows over fullscreen")
        precondition(rest([alert], fullscreen: true, hasNotch: false) == .flash(.agents))
        precondition(rest([alert], hasGeometry: false) == .hidden)
        let tars = (id: ModuleID.tars, signal: HaloSignal.urgent)
        precondition(rest([tars, alert]) == .flash(.tars), "Tars sits above agent alerts")
        precondition(rest([music, alert, tars], fullscreen: true) == .flash(.tars), "Tars shows over fullscreen")
    }
}

@MainActor @Observable
final class NotchController {
    private(set) var state: NotchState = .hidden
    private(set) var metrics: HaloMetrics = .fallback

    // Where the notch is, as last told by place(_:fullscreen:): the screen the pointer is on.
    private(set) var geometry: NotchGeometry?
    private var fullscreen = false

    /// Every delayed transition (hover dwell, exit grace, flash hold, drop settle). Each new input
    /// cancels it, and that cancellation is what drops a stale transition. nil = nothing waiting.
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var lastHaptic = ContinuousClock.now - HaloMotion.hapticGap
    @ObservationIgnored private let registry: ModuleRegistry

    init(registry: ModuleRegistry) {
        self.registry = registry
        watchSignals()
    }

    /// A lyric line is showing under the wings.
    var captioned: Bool { registry.caption != nil }

    /// What Halo goes back to when nothing is happening. Peek content and size follow it.
    var resting: NotchState {
        NotchLogic.rest(active: registry.active.map { (id: $0.id, signal: $0.signal) },
                        fullscreen: fullscreen, hasNotch: geometry.map { !$0.fake } ?? metrics.hasNotch,
                        hasGeometry: geometry != nil)
    }

    // MARK: For modules

    /// Wide pill for `hold`. Ignored while open, hidden, hovered or in fullscreen; the HUD alone
    /// shows over fullscreen, since a key the owner just pressed must answer.
    /// `force`: show even over an open or peeking notch (a picked colour must always be seen); never over a drop.
    func flash(_ id: ModuleID, hold: Duration = HaloMotion.flashHold, force: Bool = false) {
        guard canFlash(id) || (force && state != .dropTarget) else { return }
        apply(.flash(id))
        // An urgent module holds the pill with no timer, until its signal changes.
        if registry.module(id)?.signal != .urgent {
            after(hold) { $0.apply($0.resting) }
        }
    }

    /// Whether flash(id) would show now.
    func canFlash(_ id: ModuleID) -> Bool {
        guard !fullscreen || id == .hud else { return false }
        switch state {
        case .idle, .activity, .flash: return true
        case .hidden, .peek, .expanded, .dropTarget: return false
        }
    }

    /// Open on a module.
    func expand(_ id: ModuleID) {
        if state != .hidden, state != .dropTarget { apply(.expanded(id)) }
    }

    /// Back to rest.
    func collapse() {
        switch state {
        case .peek, .expanded: apply(resting)
        case .hidden, .idle, .activity, .flash, .dropTarget: break
        }
    }

    // MARK: For NotchPanel only

    func pointer(inside: Bool) {
        switch (state, inside) {
        case (.idle, true), (.activity, true):
            haptic()
            apply(.peek)
            dwell()
        case (.peek, true):
            dwell()     // came back during the exit grace
        case (.flash(let id), true):
            apply(.expanded(id))
        case (.peek, false):
            after(HaloMotion.exitGrace) { $0.apply($0.resting) }
        case (.expanded, true):
            cancelPending()
        case (.expanded(let id), false) where typing(id):
            break   // the notepad stays open while the owner types; Escape or a click elsewhere closes it
        case (.expanded, false):
            // A held button means a scrub or a drag out of the tray: the panel asks again on mouse up.
            guard NSEvent.pressedMouseButtons == 0 else { return }
            after(HaloMotion.exitGrace) { $0.apply($0.resting) }
        default:
            break
        }
    }

    func click() {
        switch state {
        case .idle, .activity, .flash, .peek: apply(.expanded(openTarget()))
        case .hidden, .expanded, .dropTarget: break
        }
    }

    func dragNear(_ near: Bool) {
        switch (state, near) {
        case (.idle, true), (.activity, true), (.flash, true), (.peek, true):
            apply(.dropTarget)
        case (.dropTarget, true):
            cancelPending()
        case (.dropTarget, false) where pending == nil:
            // The drop itself can arrive just after the mouse up, so wait a moment before closing.
            after(HaloMotion.dropSettle) { if $0.state == .dropTarget { $0.apply($0.resting) } }
        default:
            break
        }
    }

    func dropped(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty, state != .hidden else { return }
        registry.modules.compactMap { $0 as? FileDropReceiver }.first?.receive(files)
        apply(.expanded(.tray))
        haptic()
    }

    func place(_ geometry: NotchGeometry?, fullscreen: Bool) {
        self.geometry = geometry
        self.fullscreen = fullscreen
        if let geometry, HaloMetrics(geometry) != metrics { metrics = HaloMetrics(geometry) }
        settle()
    }

    /// Screen coordinates, for the current state's target shape (not the mid-animation one).
    var hitRect: CGRect {
        guard state != .hidden else { return .zero }
        var rect = screenRect(of: state, extraBottom: 1)
        if case .expanded = state {
            // A small overshoot of the hand should not close it.
            rect = CGRect(x: rect.minX - MT.Space.s10, y: rect.minY - MT.Space.s10,
                          width: rect.width + 2 * MT.Space.s10, height: rect.height + MT.Space.s10)
        }
        return rect
    }

    /// A file drag inside this opens the drop target.
    var guardRect: CGRect {
        let rect = screenRect(of: .idle, extraBottom: HaloMetrics.dragGuard.height)
        return rect.insetBy(dx: -HaloMetrics.dragGuard.width, dy: 0)
    }

    // MARK: Private

    /// The shape's rect on screen, reaching the very top of the screen even on a notchless one.
    private func screenRect(of state: NotchState, extraBottom: CGFloat) -> CGRect {
        guard let geometry else { return .zero }
        return NotchLogic.screenRect(size: metrics.shape(for: state, resting: resting, caption: captioned).size, centreX: geometry.centreX,
                                     top: geometry.screenFrame.maxY, topOffset: geometry.topOffset,
                                     extraBottom: extraBottom)
    }

    /// The one place state changes. Growing uses the lively spring, shrinking the no-bounce settle,
    /// and a same-size change (tab switch, wings swap, hidden fade) the quick nudge.
    private func apply(_ new: NotchState) {
        cancelPending()
        guard new != state else { return }
        let old = metrics.shape(for: state, resting: resting, caption: captioned).size
        let size = metrics.shape(for: new, resting: resting, caption: captioned).size
        let animation: Animation?
        if state == .hidden || new == .hidden || size == old {
            animation = HaloMotion.nudge
        } else {
            animation = size.width > old.width || size.height > old.height ? HaloMotion.open : HaloMotion.close
        }
        withAnimation(animation) { state = new }
        if case .expanded(let id) = new { UserDefaults.standard.set(id.rawValue, forKey: "lastModule") }
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
    }

    private func after(_ delay: Duration, _ work: @escaping @MainActor (NotchController) -> Void) {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            work(self)
        }
    }

    private func dwell() {
        after(HaloMotion.hoverDwell) { $0.apply(.expanded($0.openTarget())) }
    }

    /// The open page takes the keyboard.
    func typing(_ id: ModuleID) -> Bool { registry.module(id) is TypingModule }

    /// The module a hover or click opens.
    private func openTarget() -> ModuleID {
        if case .flash(let id) = state { return id }
        if let first = registry.active.first { return first.id }
        if let last = UserDefaults.standard.string(forKey: "lastModule").flatMap(ModuleID.init(rawValue:)),
           registry.module(last)?.showsTab == true { return last }   // not a page with no tab (an emptied alert list)
        return registry.modules.first?.id ?? .nowPlaying
    }

    /// Re-applies rest after the signals, the screen or fullscreen changed.
    private func settle() {
        let rest = resting
        switch state {
        case .hidden, .idle, .activity:
            apply(rest)
        case .flash:
            // A timed flash finishes its hold unless something turned urgent or the notch must clear.
            if pending != nil, !fullscreen, rest == .idle { return }
            if pending != nil, !fullscreen, case .activity = rest { return }
            if pending != nil, state == .flash(.hud), rest != .hidden { return }   // a key press over fullscreen
            apply(rest)
        case .peek, .expanded, .dropTarget:
            if rest == .hidden { apply(.hidden) }   // otherwise the next return to rest picks it up
        }
    }

    private func watchSignals() {
        withObservationTracking {
            _ = registry.active.map { ($0.id, $0.signal) }
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.settle()
                self?.watchSignals()
            }
        }
    }

    private func haptic() {
        let now = ContinuousClock.now
        guard now - lastHaptic >= HaloMotion.hapticGap else { return }
        lastHaptic = now
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
}
