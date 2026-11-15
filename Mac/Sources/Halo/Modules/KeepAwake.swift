import SwiftUI
import AppKit
import IOKit.pwr_mgt
import IOKit.ps
import MacToolsKit

enum AwakeState: Equatable {
    case off
    case on(until: Date?, display: Bool)    // until nil: until turned off
}

/// Keeps the Mac from idle sleep with an IOKit power assertion (the same thing `caffeinate` does),
/// optionally the display too. Idle sleep only: closing the lid still sleeps a Mac with no external
/// display, and a low battery still wins. A small cup sits in the wings while it is on.
/// Closed Lid (`ClosedLid.swift`) adds `pmset disablesleep 1` while it is on, so a closed lid does not sleep either;
/// the cup then wears a lid badge.
@MainActor @Observable
final class KeepAwakeModule: HaloModule, MenuContributor {
    let id = ModuleID.awake
    let title = "Keep Awake"
    let symbol = "cup.and.saucer"
    let priority = 10
    let showsTab = false

    private(set) var state = AwakeState.off
    /// The Closed Lid option (persisted); applies whenever Keep Awake is on.
    private(set) var closedLid = UserDefaults.standard.bool(forKey: "awakeClosedLid")
    /// Halo holds `disablesleep 1` right now (the command succeeded).
    private(set) var lidHeld = false
    /// `sudo -n` refused the command: the sudoers rule is missing.
    private(set) var needsSetup = false
    /// `pmset -g` SleepDisabled, read after every change; nil until read.
    private(set) var sleepDisabled: Bool?
    /// One line for the flash pill ("Closed Lid Off: Low Battery").
    private(set) var notice: String?

    @ObservationIgnored private var halo: HaloContext?
    @ObservationIgnored private var powerSource: CFRunLoopSource?

    @ObservationIgnored private var assertion: IOPMAssertionID?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var wake: NSObjectProtocol?

    init() {}

    var signal: HaloSignal { state == .off ? .none : .ambient }

    func start(_ halo: HaloContext) {
        self.halo = halo
        ClosedLid.queue.async { ClosedLid.reconcile() }     // before restore() can hold again
        restore()
        watchBattery()
        // A timed end that passed while asleep ends at once on wake.
        wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.arm()
                self?.checkBattery()
            }
        }
    }

    /// Turned off in Customize: Keep Awake ends now rather than coming back when the module does.
    func disable() {
        turnOff()
        stop()
    }

    func stop() {
        expiry?.cancel()
        release()
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
        if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        // Quitting always gives sleep back, waiting for any hold still queued. The next launch holds again if still on.
        ClosedLid.queue.sync { ClosedLid.release() }
    }

    // MARK: Actions

    func keepAwake(for duration: TimeInterval?, display: Bool? = nil) {
        set(.on(until: duration.map { Date.now.addingTimeInterval($0) }, display: display ?? keepsDisplay))
    }

    func keepAwake(until date: Date) { set(.on(until: date, display: keepsDisplay)) }

    func setDisplay(_ display: Bool) {
        if case .on(let until, _) = state { set(.on(until: until, display: display)) }
        UserDefaults.standard.set(display, forKey: "awakeDisplay")
    }

    func turnOff() { set(.off) }

    func setClosedLid(_ on: Bool) {
        needsSetup = false
        closedLid = on
        UserDefaults.standard.set(on, forKey: "awakeClosedLid")
        applyClosedLid()
    }

    /// The setup guide (the sudoers rule Closed Lid needs). Its button turns Closed Lid on, with Keep Awake if it is off.
    func showSetup() {
        ClosedLidGuide.show { [weak self] in
            guard let self else { return }
            self.setClosedLid(true)
            if case .off = self.state { self.keepAwake(for: nil) }
        }
    }

    private var keepsDisplay: Bool {
        if case .on(_, let display) = state { return display }
        return UserDefaults.standard.bool(forKey: "awakeDisplay")
    }

    // MARK: State

    private func set(_ new: AwakeState) {
        state = new
        release()
        if case .on(_, let display) = new {
            var id = IOPMAssertionID(0)
            let type = display ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
            if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "Halo Keep Awake" as CFString, &id) == kIOReturnSuccess {
                assertion = id
            }
        }
        persist()
        arm()
        notice = nil
        applyClosedLid()
    }

    /// Holds or releases `disablesleep` to match the state, off the main thread, in order.
    private func applyClosedLid() {
        var until: Date?? = nil                       // .some: hold, with this end
        if case .on(let end, _) = state, closedLid { until = .some(end) }
        if until != nil, ClosedLid.batteryTooLow() { return lowBattery() }
        ClosedLid.queue.async {
            let held = until.map { ClosedLid.hold(until: $0) } ?? { ClosedLid.release(); return false }()
            let real = ClosedLid.sleepDisabled()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.closedLidApplied(wanted: until != nil, held: held, real: real) }
            }
        }
    }

    private func closedLidApplied(wanted: Bool, held: Bool, real: Bool?) {
        lidHeld = held
        sleepDisabled = real
        guard wanted, !held, closedLid else { return }
        closedLid = false
        UserDefaults.standard.set(false, forKey: "awakeClosedLid")
        needsSetup = true
        say("Closed Lid Needs Setup")
    }

    private func say(_ text: String) {
        notice = text
        halo?.notch.flash(id)
    }

    // MARK: Battery guard

    private func watchBattery() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let module = Unmanaged<KeepAwakeModule>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { module.checkBattery() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerSource = source
        }
    }

    private func checkBattery() {
        if lidHeld, closedLid, ClosedLid.batteryTooLow() { lowBattery() }
    }

    private func lowBattery() {
        closedLid = false
        UserDefaults.standard.set(false, forKey: "awakeClosedLid")
        HaloLog.write("KeepAwake", "battery below \(ClosedLid.batteryFloor)%: closed lid off")
        applyClosedLid()
        say("Closed Lid Off: Low Battery")
    }

    private func release() {
        if let assertion { IOPMAssertionRelease(assertion) }
        assertion = nil
    }

    /// One sleep until the end, never a tick. The cancelled task is the stale token.
    private func arm() {
        expiry?.cancel()
        guard case .on(let until?, _) = state else { return }
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.set(.off)
        }
    }

    private func persist() {
        let defaults = UserDefaults.standard
        switch state {
        case .off: defaults.removeObject(forKey: "awakeUntil")
        case .on(let until, let display):
            defaults.set(until?.timeIntervalSince1970 ?? 0, forKey: "awakeUntil")   // 0: until turned off
            defaults.set(display, forKey: "awakeDisplay")
        }
    }

    private func restore() {
        guard let until = UserDefaults.standard.object(forKey: "awakeUntil") as? Double else { return }
        let end = until > 0 ? Date(timeIntervalSince1970: until) : nil
        if let end, end <= .now { set(.off); return }
        set(.on(until: end, display: UserDefaults.standard.bool(forKey: "awakeDisplay")))
    }

    /// The next whole hours, for "Until".
    nonisolated static func hours(after now: Date, count: Int = 12, calendar: Calendar = .current) -> [Date] {
        guard let next = calendar.nextDate(after: now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) else { return [] }
        return (0..<count).compactMap { calendar.date(byAdding: .hour, value: $0, to: next) }
    }

    /// What `pmset -g` says, and whose it is: Halo's, or another app's (Insomnia).
    nonisolated static func sleepLine(real: Bool?, held: Bool) -> String? {
        guard let real else { return nil }
        return !real ? "Mac Sleep: Normal" : held ? "Mac Sleep: Blocked, Even With Lid Closed" : "Mac Sleep: Blocked By Another App"
    }

    nonisolated static func label(_ until: Date?) -> String {
        until.map { "Until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Indefinitely"
    }

    // MARK: Menu

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(title: "Keep Awake", action: nil, keyEquivalent: "")
        let menu = NSMenu()
        menu.autoenablesItems = false
        if case .on(let until, _) = state {
            item.state = .on
            menu.addItem(withTitle: "On " + Self.label(until), action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(MenuAction("Turn Off") { [weak self] in self?.turnOff() })
            menu.addItem(.separator())
        }
        menu.addItem(MenuAction("Indefinitely") { [weak self] in self?.keepAwake(for: nil) })
        menu.addItem(MenuAction("For 1 Hour") { [weak self] in self?.keepAwake(for: 3600) })
        menu.addItem(MenuAction("For 3 Hours") { [weak self] in self?.keepAwake(for: 3 * 3600) })
        let until = NSMenuItem(title: "Until", action: nil, keyEquivalent: "")
        let hours = NSMenu()
        hours.autoenablesItems = false
        for date in Self.hours(after: .now) {
            hours.addItem(MenuAction(date.formatted(date: .omitted, time: .shortened)) { [weak self] in self?.keepAwake(until: date) })
        }
        until.submenu = hours
        menu.addItem(until)
        menu.addItem(.separator())
        menu.addItem(MenuAction("Keep Screen On Too", on: keepsDisplay) { [weak self] in
            guard let self else { return }
            self.setDisplay(!self.keepsDisplay)
        })
        menu.addItem(MenuAction(needsSetup ? "Closed Lid Needs Setup…" : "Stay Awake With Lid Closed", on: closedLid) { [weak self] in
            guard let self else { return }
            self.needsSetup ? self.showSetup() : self.setClosedLid(!self.closedLid)
        })
        menu.addItem(MenuAction("Closed Lid Setup…") { [weak self] in self?.showSetup() })
        if let line = Self.sleepLine(real: sleepDisabled, held: lidHeld) {
            menu.addItem(withTitle: line, action: nil, keyEquivalent: "").isEnabled = false
        }
        item.submenu = menu
        return [item]
    }

    // MARK: Views

    func compactLeading(_ slot: PillSlot) -> AnyView {
        AnyView(Image(systemName: "cup.and.saucer.fill").foregroundStyle(Color.mtInk)
            .overlay(alignment: .bottomTrailing) {
                if lidHeld {
                    Image(systemName: "laptopcomputer").font(HaloType.label).foregroundStyle(Color.mtInk)
                        .offset(x: MT.Space.s6, y: MT.Space.s4)
                }
            }
            .accessibilityLabel(lidHeld ? "Keep Awake Is On, Lid Closed Too" : "Keep Awake Is On"))
    }

    /// The end time, drawn once: no tick while collapsed.
    func compactTrailing(_ slot: PillSlot) -> AnyView {
        if slot == .flash, let notice { return AnyView(Text(notice).lineLimit(1).minimumScaleFactor(HaloType.microMinScale)) }
        guard case .on(let until, _) = state else { return AnyView(EmptyView()) }
        return AnyView(Text(until.map { $0.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()) } ?? "On"))
    }

    func expanded() -> AnyView { AnyView(AwakePage(module: self)) }

    func selfCheck() {
        ClosedLidGuide.selfCheck()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 3600 * 10 + 125)          // 10:02:05
        let hours = Self.hours(after: now, count: 3, calendar: calendar)
        precondition(hours.map { $0.timeIntervalSince1970 } == [3600 * 11, 3600 * 12, 3600 * 13], "the next whole hours")
        precondition(Self.label(nil) == "Indefinitely")
        precondition(Self.sleepLine(real: nil, held: false) == nil)
        precondition(Self.sleepLine(real: true, held: false) == "Mac Sleep: Blocked By Another App")
        precondition(Self.sleepLine(real: false, held: true) == "Mac Sleep: Normal", "pmset wins over Halo's belief")
        ClosedLid.selfCheck()
    }
}

private struct AwakePage: View {
    let module: KeepAwakeModule

    var body: some View {
        let on: Bool = if case .on = module.state { true } else { false }
        let display: Bool = if case .on(_, let display) = module.state { display } else { UserDefaults.standard.bool(forKey: "awakeDisplay") }
        VStack(spacing: MT.Space.s10) {
            HStack(spacing: MT.Space.s6) {
                Image(systemName: on ? "cup.and.saucer.fill" : "cup.and.saucer")
                Text(statusText).lineLimit(1)
            }
            .font(HaloType.title).foregroundStyle(on ? Color.mtInk : Color.mtInkMuted)
            HStack(spacing: MT.Space.s4) {
                HaloChip("Indefinitely") { module.keepAwake(for: nil) }
                HaloChip("1 Hour") { module.keepAwake(for: 3600) }
                HaloChip("3 Hours") { module.keepAwake(for: 3 * 3600) }
                Menu {
                    ForEach(KeepAwakeModule.hours(after: .now), id: \.self) { date in
                        Button(date.formatted(date: .omitted, time: .shortened)) { module.keepAwake(until: date) }
                    }
                } label: {
                    Text("Until").font(HaloType.caption)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .padding(.horizontal, MT.Space.s10)
                .padding(.vertical, MT.Space.s4)
                .background(Capsule().fill(Color.mtFillInset))
                .fixedSize()
            }
            HStack(spacing: MT.Space.s4) {
                HaloChip(display ? "Screen: Stays On" : "Screen: Can Sleep", symbol: display ? "display" : "moon") {
                    module.setDisplay(!display)
                }
                HaloChip(module.needsSetup ? "Set Up Closed Lid…" : module.closedLid ? "Lid Closed: Stays Awake" : "Lid Closed: Sleeps",
                         symbol: "laptopcomputer") { module.needsSetup ? module.showSetup() : module.setClosedLid(!module.closedLid) }
                if on { HaloChip("Turn Off", symbol: "xmark") { module.turnOff() } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(HaloMotion.nudge, value: module.state)
    }

    private var statusText: String {
        switch module.state {
        case .off: "Keep Awake Is Off"
        case .on(let until, _): "Awake " + KeepAwakeModule.label(until)
        }
    }
}
