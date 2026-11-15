import SwiftUI
import AppKit
import CoreAudio
import AudioToolbox
import Darwin
import MacToolsKit

/// What the HUD pill shows: the key just pressed, or the colour just picked.
enum HUDEvent: Hashable {
    case volume(level: Double, muted: Bool, device: String)
    /// level nil: that display's brightness cannot be set (a monitor without DDC/CI).
    case brightness(level: Double?, display: String)
    case colour(hex: String)
}

/// The volume and brightness keys show Halo's HUD in the notch instead of the system's.
///
/// How: with Accessibility granted, an event tap on the system-defined key events swallows the
/// volume, mute and brightness keys and Halo does what the system would (CoreAudio volume,
/// DisplayServices brightness on the MacBook, DDC/CI on an external monitor: the display under the pointer),
/// then flashes the notch. A swallowed key never reaches the system, so
/// its HUD never draws. Backstop: if the system's HUD helper (OSDUIHelper) is running when Halo
/// handles a key, it is paused (SIGSTOP) so a late system HUD cannot draw over Halo's, and it is
/// always resumed: on quit, on a crash signal, by a watchdog process if Halo is killed outright,
/// when the Mac sleeps or locks, when the setting goes off, and when Accessibility is taken away.
/// Without Accessibility nothing here runs and the system HUD is left alone.
@MainActor @Observable
final class HUDModule: HaloModule, MenuContributor {
    let id = ModuleID.hud
    let title = "Volume"
    let symbol = "speaker.wave.2"
    let showsTab = false

    private(set) var event: HUDEvent?
    /// The setting: on by default once Accessibility is granted.
    private(set) var enabled = UserDefaults.standard.object(forKey: "hudKeys") as? Bool ?? true
    private(set) var trusted = AXIsProcessTrusted()
    /// The last picked colour's hex, kept across launches (`lastColour`) for the Controls page.
    private(set) var lastColour = UserDefaults.standard.string(forKey: "lastColour")

    @ObservationIgnored private var halo: HaloContext?
    @ObservationIgnored private var tap: MediaKeyTap?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// The output whose volume and mute are watched, and the listener on it.
    @ObservationIgnored private var watched: (device: AudioObjectID, listener: AudioObjectPropertyListenerBlock)?
    /// When Halo itself last showed a volume, so the listener does not show the same change twice.
    @ObservationIgnored private var shownAt = Date.distantPast

    init() {}

    func start(_ halo: HaloContext) {
        self.halo = halo
        OSDGuard.installCrashHandlers()
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        // The system HUD comes back whenever the owner might need it without Halo in front.
        for (center, name) in [(workspace, NSWorkspace.willSleepNotification), (workspace, NSWorkspace.screensDidSleepNotification),
                               (workspace, NSWorkspace.sessionDidResignActiveNotification),
                               (distributed, Notification.Name("com.apple.screenIsLocked"))] {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { OSDGuard.resume() }
            }))
        }
        // Sent when any app's Accessibility grant changes; the new value lands a moment later.
        observers.append((distributed, distributed.addObserver(forName: Notification.Name("com.apple.accessibility.api"),
                                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.pollGrant() }
        }))
        HaloLog.write("HUD", "start: trusted=\(trusted) enabled=\(enabled)")
        MonitorBrightness.shared.start()
        update()
        watchNotch()
        // The volume can change without a key (a mouse chord in Hammerspoon, the iPhone, a menu):
        // the HUD answers any change to the default output's volume or mute.
        var output = AudioDevices.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &output, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.watchOutput() }
        }
        watchOutput()
        observers.append((distributed, distributed.addObserver(forName: Self.duckNotification,
                                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.duckedAt = .now }
        }))
    }

    private static let watchedProperties = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute]

    /// The last value the output listener heard, shown or not; the baseline for "did it actually change".
    private var lastHeard: HUDEvent?
    /// When another app last said it is about to turn the sound down or back up on its own (a voice assistant
    /// ducking music while it listens). Post `app.newitools.halo.duck` just before such a change: the HUD skips it.
    static let duckNotification = Notification.Name("app.newitools.halo.duck")
    private var duckedAt = Date.distantPast
    /// The same, from inside Halo: a private module (see Package.swift) that ducks reports its last duck here, which
    /// is never later than the distributed notice.
    static var lastDuck: () -> Date = { .distantPast }
    private static let duckQuiet: TimeInterval = 1.5

    /// A level within 1% (CoreAudio's float wobble when a headset mic starts) and the same mute and device is no change.
    nonisolated static func differs(_ a: HUDEvent, _ b: HUDEvent?) -> Bool {
        guard case .volume(let l1, let m1, let d1) = a, let b, case .volume(let l2, let m2, let d2) = b else { return true }
        return m1 != m2 || d1 != d2 || abs(l1 - l2) >= 0.01
    }

    private func watchOutput() {
        if let watched {
            for selector in Self.watchedProperties {
                var address = AudioDevices.address(selector, kAudioDevicePropertyScopeOutput)
                AudioObjectRemovePropertyListenerBlock(watched.device, &address, .main, watched.listener)
            }
        }
        watched = nil
        guard let device = AudioDevices.defaultOutput() else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.volumeChanged() }
        }
        for selector in Self.watchedProperties {
            var address = AudioDevices.address(selector, kAudioDevicePropertyScopeOutput)
            AudioObjectAddPropertyListenerBlock(device, &address, .main, listener)
        }
        watched = (device, listener)
        // A new output device starts a new baseline: switching devices is not a volume change to flash.
        lastHeard = OutputVolume.read().map { HUDEvent.volume(level: $0.level, muted: $0.muted, device: $0.device) }
    }

    private func volumeChanged() {
        guard enabled, let output = OutputVolume.read() else { return }
        let new = HUDEvent.volume(level: output.level, muted: output.muted, device: output.device)
        // CoreAudio re-announces the volume when nothing changed, e.g. when a mic on the same headset (EarPods)
        // starts for dictation. Only a real change of level or mute is news.
        defer { lastHeard = new }
        guard Self.differs(new, lastHeard) else { return }
        // An app that ducks the sound while it listens and puts it back after: that's not the owner changing the volume.
        guard Date.now.timeIntervalSince(max(duckedAt, Self.lastDuck())) > Self.duckQuiet else { return }
        // A key Halo handled (or the open page's slider) already showed this very value.
        guard !(new == event && Date.now.timeIntervalSince(shownAt) < Self.echo) else { return }
        show(new)
    }

    /// How long after Halo shows a volume the listener's echo of the same value is ignored.
    private static let echo: TimeInterval = 0.6

    func stop() {
        tap = nil
        observers.forEach { $0.0.removeObserver($0.1) }
        OSDGuard.resume()
    }

    /// Each time the notch opens, check the grant again (a rare event: no polling while it stays shut).
    private func watchNotch() {
        withObservationTracking { _ = halo?.notch.state } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if case .expanded = self.halo?.notch.state, self.tap == nil { self.update() }
                self.watchNotch()
            }
        }
    }

    /// The grant lands some time after its notification: look once a second for 10 s, until the tap is in.
    private func pollGrant() async {
        for _ in 0..<10 {
            try? await Task.sleep(for: .seconds(1))
            update()
            if tap != nil || !enabled { return }
        }
    }

    /// Installs or removes the key tap to match the grant and the setting. Cheap when nothing changes, so it is
    /// also called each time the notch opens (a grant that arrived unnoticed is picked up then).
    func update() {
        let was = trusted, had = tap != nil
        trusted = AXIsProcessTrusted()
        if trusted && enabled {
            if tap == nil {
                tap = MediaKeyTap { [weak self] key, step in self?.handle(key, step) ?? false }
                HaloLog.write("HUD", tap == nil ? "tap FAILED to install (trusted=true)" : "tap installed")
            }
        } else {
            tap = nil
            OSDGuard.resume()
            if had { HaloLog.write("HUD", "tap removed (trusted=\(trusted) enabled=\(enabled))") }
        }
        if was != trusted { HaloLog.write("HUD", "Accessibility trusted: \(was) -> \(trusted)") }
    }

    // MARK: Keys

    /// Called on the main thread from the tap. true = Halo handled it and the system never sees it.
    private func handle(_ key: MediaKey, _ step: Double) -> Bool {
        guard let halo else { return false }
        let open = halo.notch.state == .expanded(.hud)
        let brightness = key == .brightnessUp || key == .brightnessDown
        guard open || halo.notch.canFlash(id) else {
            // Halo cannot show it right now (open on another page): the system's own HUD answers.
            if brightness { HaloLog.write("HUD", "\(key) seen; left to the system (notch \(halo.notch.state))") }
            OSDGuard.resume()
            return false
        }
        // Brightness keys change the display under the pointer, as the HUD flashes there.
        let display = Brightness.pointerDisplay()
        let external = display.flatMap { CGDisplayIsBuiltin($0) == 0 ? MonitorBrightness.shared.screen($0) : nil }
        if brightness {
            let read = external.map { $0.level } ?? Brightness.read()
            HaloLog.write("HUD", "\(key) seen on \(external?.name ?? Brightness.builtInName); brightness read=\(read.map { String(format: "%.3f", $0) } ?? "FAILED")")
        }
        let new: HUDEvent
        switch key {
        case .volumeUp, .volumeDown, .mute:
            guard let output = OutputVolume.read() else { return false }   // no software volume: the system answers
            var level = output.level, muted = output.muted
            switch key {
            case .mute: muted.toggle()
            case .volumeUp: level = min(level + step, 1); muted = false
            default: level = max(level - step, 0); muted = level == 0 ? muted : false
            }
            guard OutputVolume.set(level: level, muted: muted) else { return false }
            new = .volume(level: level, muted: muted, device: output.device)
        case .brightnessUp, .brightnessDown:
            let delta = key == .brightnessUp ? step : -step
            if let external {
                // No answer from the monitor: the HUD says so instead of changing the wrong display.
                // Ask again too: DDC/CI may have just been turned on in the monitor's menu.
                guard let current = external.level else {
                    MonitorBrightness.shared.refresh()
                    new = .brightness(level: nil, display: external.name)
                    break
                }
                let level = min(max(current + delta, 0), 1)
                MonitorBrightness.shared.set(external.id, level)
                new = .brightness(level: level, display: external.name)
            } else {
                guard let current = Brightness.read() else { return false }
                let level = min(max(current + delta, 0), 1)
                guard Brightness.set(level) else { return false }
                new = .brightness(level: level, display: Brightness.builtInName)
            }
        }
        OSDGuard.pause()
        show(new)
        return true
    }

    private func show(_ new: HUDEvent) {
        event = new
        shownAt = .now
        guard let halo, halo.notch.state != .expanded(id), halo.notch.canFlash(id) else { return }
        halo.notch.flash(id, hold: HaloMotion.hudHold)
    }

    // MARK: Colour picker

    /// The system's magnifier; the picked colour's hex goes on the clipboard and flashes in the notch.
    func pickColour() {
        NSColorSampler().show { [weak self] colour in
            guard let colour, let hex = Self.hex(colour) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hex, forType: .string)
            MainActor.assumeIsolated {
                guard let self else { return }
                self.event = .colour(hex: hex)
                self.lastColour = hex
                UserDefaults.standard.set(hex, forKey: "lastColour")
                // Forced: the pick often ends with the notch open (the Controls page) or peeking under the pointer.
                self.halo?.notch.flash(.hud, hold: HaloMotion.colourHold, force: true)
            }
        }
    }

    nonisolated static func hex(_ colour: NSColor) -> String? {
        guard let srgb = colour.usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(srgb.redComponent), byte(srgb.greenComponent), byte(srgb.blueComponent))
    }

    // MARK: Menu

    func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if trusted {
            items.append(MenuAction("Volume And Brightness HUD", on: enabled) { [weak self] in self.map { $0.setOn(!$0.enabled) } })
        } else {
            // The system prompt, then System Settings; the grant is picked up when it lands.
            items.append(MenuAction("Allow Accessibility For The HUD…") {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            })
        }
        let pick = MenuAction("Pick Color") { [weak self] in self?.pickColour() }
        pick.swatch = lastColour
        items.append(pick)
        return items
    }

    // MARK: Views

    func compactLeading(_ slot: PillSlot) -> AnyView { AnyView(HUDLeading(module: self)) }
    func compactTrailing(_ slot: PillSlot) -> AnyView { AnyView(HUDTrailing(module: self)) }
    func expanded() -> AnyView { AnyView(HUDPage(module: self)) }

    /// The open page's sliders: the same work a key does, without the flash.
    fileprivate func setVolume(_ level: Double) {
        guard let output = OutputVolume.read(), OutputVolume.set(level: level, muted: false) else { return }
        event = .volume(level: level, muted: false, device: output.device)
        shownAt = .now
    }

    fileprivate func setBrightness(_ level: Double) {
        if Brightness.set(level) { event = .brightness(level: level, display: Brightness.builtInName) }
    }

    func selfCheck() {
        precondition(Self.hex(NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)) == "#FF8000")
        func key(_ data1: Int) -> String { MediaKeyTap.decode(data1: data1).map { "\($0.0) \($0.down) \($0.repeat)" } ?? "nil" }
        precondition(key(0 << 16 | 0x0A00) == "volumeUp true false" && key(7 << 16 | 0x0B00) == "mute false false")
        precondition(key(3 << 16 | 0x0A01) == "brightnessDown true true")
        precondition(MediaKeyTap.decode(data1: 16 << 16 | 0x0A00) == nil, "play/pause is left to the system")
        precondition(OSDGuard.isHelper("OSDUIHelper") && !OSDGuard.isHelper("OSDUIHelperX"))
        DDC.selfCheck()
    }
}

// MARK: Pills

private struct HUDLeading: View {
    let module: HUDModule

    var body: some View {
        switch module.event {
        case .volume(let level, let muted, let device):
            HStack(spacing: MT.Space.s4) {
                Image(systemName: OutputVolume.symbol(level: level, muted: muted))
                // "MacBook Pro Speakers" gets cut off in the wing; other devices keep their names.
                Text(device.hasSuffix("Speakers") ? "Speakers" : device)
            }
        case .brightness(_, let display):
            HStack(spacing: MT.Space.s4) {
                Image(systemName: "sun.max.fill")
                Text(display)
            }
        case .colour(let hex):
            HStack(spacing: MT.Space.s4) {
                Circle().fill(Color(nsColor: NSColor(hex: hex))).frame(width: MT.Space.s12, height: MT.Space.s12)
                    .overlay(Circle().stroke(Color.mtHairline))
                Text("Copied")
            }
        case nil:
            EmptyView()
        }
    }
}

private struct HUDTrailing: View {
    let module: HUDModule

    var body: some View {
        switch module.event {
        case .volume(let level, let muted, _):
            HaloLevelBar(muted ? 0 : level).accessibilityLabel("Volume")
        case .brightness(let level?, let display):
            HaloLevelBar(level).accessibilityLabel("\(display) Brightness")
        case .brightness(nil, _):
            Text("Not Available")
        case .colour(let hex):
            Text(hex)
        case nil:
            EmptyView()
        }
    }
}

/// Hovering the HUD opens this: the output and both levels, as sliders.
private struct HUDPage: View {
    let module: HUDModule

    var body: some View {
        let output = OutputVolume.read()
        VStack(alignment: .leading, spacing: MT.Space.s12) {
            if let output {
                row(OutputVolume.symbol(level: output.level, muted: output.muted), output.device, output.muted ? 0 : output.level) {
                    module.setVolume($0)
                }
            }
            // One brightness slider per display, side by side: MacBook, then each external monitor.
            HStack(alignment: .top, spacing: MT.Space.s12) {
                if let brightness = Brightness.read() {
                    row("sun.max.fill", Brightness.builtInName, brightness) { module.setBrightness($0) }
                }
                ForEach(MonitorBrightness.shared.screens) { screen in
                    if let level = screen.level {
                        row("sun.max.fill", screen.name, level) { MonitorBrightness.shared.set(screen.id, $0) }
                    } else {
                        VStack(alignment: .leading, spacing: MT.Space.s4) {
                            Text(screen.name).font(HaloType.label).textCase(.uppercase).tracking(HaloType.labelTracking)
                                .foregroundStyle(Color.mtInkMuted).lineLimit(1)
                            Text(screen.unavailable ? MonitorBrightness.unavailableText : "Reading Brightness…")
                                .font(HaloType.caption).foregroundStyle(Color.mtInkMuted).lineLimit(2)
                                .minimumScaleFactor(HaloType.microMinScale)
                        }
                    }
                }
            }
            if case .colour(let hex) = module.event {
                HStack(spacing: MT.Space.s8) {
                    RoundedRectangle(cornerRadius: MT.Radius.row, style: .continuous).fill(Color(nsColor: NSColor(hex: hex)))
                        .frame(width: HaloMetrics.tab, height: HaloMetrics.tab)
                    Text("\(hex) Copied").font(HaloType.caption).foregroundStyle(Color.mtInkMuted)
                }
            }
        }
        .padding(.horizontal, MT.Space.s12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Re-read after each change made here or by a key.
        .id(module.event)
    }

    private func row(_ symbol: String, _ name: String, _ level: Double, set: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: MT.Space.s4) {
            Text(name).font(HaloType.label).textCase(.uppercase).tracking(HaloType.labelTracking)
                .foregroundStyle(Color.mtInkMuted).lineLimit(1)
            HStack(spacing: MT.Space.s8) {
                Image(systemName: symbol).font(HaloType.glyphSmall).foregroundStyle(Color.mtInk)
                    .frame(width: HaloMetrics.tab)
                HaloLevelBar(level, set: set).accessibilityLabel(name)
            }
        }
    }
}

extension NSColor {
    convenience init(hex: String) {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0
        self.init(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

// MARK: The key tap

enum MediaKey: Equatable { case volumeUp, volumeDown, mute, brightnessUp, brightnessDown }

/// A session event tap on system-defined events only (the media keys), never on typing. Needs
/// Accessibility; without it creation fails and nothing happens. Removed when released.
@MainActor
final class MediaKeyTap {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private let handle: (MediaKey, Double) -> Bool
    /// The last key Halo took: its key-up is swallowed too, so the system never sees half a press.
    private var taken: MediaKey?

    init?(_ handle: @escaping (MediaKey, Double) -> Bool) {
        self.handle = handle
        let systemDefined = CGEventMask(1) << 14     // NX_SYSDEFINED
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: systemDefined, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<MediaKeyTap>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated { tap.receive(type, event) }
        }, userInfo: context) else { return nil }
        self.port = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    deinit {
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        // The system turns a slow tap off; turn it back on (a key passed meanwhile went to the system).
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard let ns = NSEvent(cgEvent: event), ns.type == .systemDefined, ns.subtype.rawValue == 8,
              let (key, down, _) = Self.decode(data1: ns.data1) else { return Unmanaged.passUnretained(event) }
        if !down {
            defer { taken = nil }
            return taken == key ? nil : Unmanaged.passUnretained(event)
        }
        // Shift-Option takes quarter steps, as the system does.
        let fine = ns.modifierFlags.contains([.shift, .option])
        guard handle(key, fine ? 1.0 / 64 : 1.0 / 16) else {
            taken = nil
            return Unmanaged.passUnretained(event)
        }
        taken = key
        return nil
    }

    /// data1 of an aux-control-button event: key type in the high 16 bits, 0xA (down) or 0xB (up) in
    /// bits 8-15, the repeat flag in bit 0.
    nonisolated static func decode(data1: Int) -> (MediaKey, down: Bool, repeat: Bool)? {
        let key: MediaKey
        switch (data1 & 0xFFFF0000) >> 16 {
        case 0: key = .volumeUp
        case 1: key = .volumeDown
        case 2: key = .brightnessUp
        case 3: key = .brightnessDown
        case 7: key = .mute
        default: return nil
        }
        return (key, (data1 & 0xFF00) >> 8 == 0xA, data1 & 1 == 1)
    }
}

// MARK: Output volume and brightness

enum OutputVolume {
    static func read() -> (level: Double, muted: Bool, device: String)? {
        guard let device = AudioDevices.defaultOutput(), settable(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume) else {
            return nil
        }
        var level = Float32(0), muted = UInt32(0)
        guard AudioDevices.get(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, &level,
                               scope: kAudioDevicePropertyScopeOutput) else { return nil }
        _ = AudioDevices.get(device, kAudioDevicePropertyMute, &muted, scope: kAudioDevicePropertyScopeOutput)
        return (Double(level), muted != 0, AudioDevices.name(device) ?? "Output")
    }

    static func set(level: Double, muted: Bool) -> Bool {
        guard let device = AudioDevices.defaultOutput() else { return false }
        var volume = Float32(min(max(level, 0), 1)), mute = UInt32(muted ? 1 : 0)
        var volumeAddress = AudioDevices.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        guard AudioObjectSetPropertyData(device, &volumeAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume) == noErr else {
            return false
        }
        if settable(device, kAudioDevicePropertyMute) {
            var muteAddress = AudioDevices.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
            AudioObjectSetPropertyData(device, &muteAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &mute)
        }
        return true
    }

    static func symbol(level: Double, muted: Bool) -> String {
        if muted || level == 0 { return "speaker.slash.fill" }
        return level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    private static func settable(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioDevices.address(selector, kAudioDevicePropertyScopeOutput)
        var settable = DarwinBoolean(false)
        return AudioObjectHasProperty(device, &address)
            && AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }
}

/// The built-in display's brightness through DisplayServices (what the system's keys use), loaded at
/// run time. Any piece missing: nil, and the brightness keys stay the system's. External monitors: `MonitorBrightness`.
enum Brightness {
    static let builtInName = "MacBook"

    /// The display under the pointer (the top edge included: a pointer pushed against it reports maxY).
    @MainActor static func pointerDisplay() -> CGDirectDisplayID? {
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.minX <= point.x && point.x < $0.frame.maxX && $0.frame.minY <= point.y && point.y <= $0.frame.maxY }
        return screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let framework = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getter = dlsym(framework, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: Get.self) }
    private static let setter = dlsym(framework, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: Set.self) }

    private static var builtIn: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), count = UInt32(0)
        guard CGGetOnlineDisplayList(8, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    static func read() -> Double? {
        guard let getter, let display = builtIn else { return nil }
        var value = Float(0)
        return getter(display, &value) == 0 ? Double(value) : nil
    }

    static func set(_ level: Double) -> Bool {
        guard let setter, let display = builtIn else { return false }
        return setter(display, Float(min(max(level, 0), 1))) == 0
    }
}

// MARK: The system HUD helper

/// Pauses and resumes OSDUIHelper. Lazy: touched only when Halo handles a key, never polled.
/// Resume is idempotent and safe from a signal handler (plain kill(2) on stored pids).
@MainActor
enum OSDGuard {
    /// Written on the main thread, read by the crash handlers. 0 = nothing paused.
    nonisolated(unsafe) private static var paused: pid_t = 0
    private static var watchdog: Process?

    /// Pauses the running helper, if any (the system starts it on demand; usually it is not running).
    static func pause() {
        guard let pid = helper() else { return }
        startWatchdog()
        if paused != pid { resume() }
        if kill(pid, SIGSTOP) == 0 { paused = pid }
    }

    static func resume() {
        resumeNow()
    }

    nonisolated static func resumeNow() {
        let pid = paused
        guard pid > 0 else { return }
        kill(pid, SIGCONT)
        paused = 0
    }

    nonisolated static func isHelper(_ name: String) -> Bool { name == "OSDUIHelper" }

    private static func helper() -> pid_t? {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(count) + 16)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let me = getuid()
        for pid in pids.prefix(Int(max(found, 0))) where pid > 0 {
            var name = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)   // proc_name wants room for the long name
            guard proc_name(pid, &name, UInt32(name.count)) > 0,
                  isHelper(String(cString: name)) else { continue }
            var info = proc_bsdshortinfo()
            if proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdshortinfo>.size)) > 0,
               info.pbsi_uid == me { return pid }
        }
        return nil
    }

    /// A tiny shell that waits on a pipe only Halo holds: when Halo ends in any way at all (even
    /// SIGKILL), the pipe closes, the read returns, and the helper is resumed. Costs no CPU.
    private static func startWatchdog() {
        guard watchdog == nil else { return }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "read _; /usr/bin/killall -CONT OSDUIHelper 2>/dev/null; exit 0"]
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        pipe.fileHandleForReading.closeFile()   // only the child keeps the read end
        // Children started later (the media adapter) must not inherit the write end, or it outlives Halo.
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        watchdogPipe = pipe.fileHandleForWriting
        watchdog = process
    }

    private static var watchdogPipe: FileHandle?

    /// Quit, crash and kill: every way out resumes the helper first.
    static func installCrashHandlers() {
        atexit { OSDGuard.resumeNow() }
        for signal in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE, SIGINT, SIGHUP, SIGQUIT] {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = { number in
                OSDGuard.resumeNow()
                Darwin.signal(number, SIG_DFL)   // then die the way we were going to
                raise(number)
            }
            sigemptyset(&action.sa_mask)
            sigaction(signal, &action, nil)
        }
    }
}

/// Customize's switch is the `hudKeys` setting: off, the key tap is removed and volume changes are not shown.
extension HUDModule: SelfSwitching {
    var isOn: Bool { enabled }
    func setOn(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: "hudKeys")
        update()
    }
}
