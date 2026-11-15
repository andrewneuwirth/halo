import SwiftUI
import CoreAudio
import IOKit.ps
import MacToolsKit

struct MacBattery: Equatable { var percent: Int; var charging: Bool; var onAC: Bool }
struct Headphones: Equatable { var name: String; var left, right, case_, main: Int? }
enum OutputState: Equatable { case builtIn(name: String), headphones(Headphones), other(name: String) }

/// What the flash pill is showing. Every case but disconnected reads the live values, so a late battery poll still lands.
private enum DeviceEvent: Equatable {
    case connected
    case disconnected(name: String)
    case lowBattery
    case power
}

/// The Devices page: batteries and output, or each app's volume.
private enum DevicesPage { case batteries, sound }

@MainActor @Observable
final class DevicesModule: HaloModule {
    let id = ModuleID.devices
    let title = "Devices"
    let symbol = "headphones"
    let priority = 60

    private(set) var battery: MacBattery?
    private(set) var output = OutputState.other(name: "No Output")
    fileprivate private(set) var event: DeviceEvent?
    fileprivate var page = DevicesPage.batteries
    let volume = AppVolume()

    @ObservationIgnored private var halo: HaloContext?
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var powerSource: CFRunLoopSource?
    @ObservationIgnored private var outputListener: AudioObjectPropertyListenerBlock?

    // Levels lag a connect, so ask again at +3 s and +10 s. After that only an opened tab asks:
    // each read is a system_profiler launch, and nothing collapsed shows the levels.
    private nonisolated static let pollWaits: [Duration] = [.zero, .seconds(3), .seconds(7)]

    init() {}

    func start(_ halo: HaloContext) {
        self.halo = halo
        battery = MacBattery.read()
        readOutput(announce: false)

        // The C callback cannot capture, so self rides in the context pointer. The module lives as long as the app.
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let module = Unmanaged<DevicesModule>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { module.readBattery() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerSource = source
        }

        var address = AudioOutput.defaultDevice
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.readOutput(announce: true) }
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        outputListener = listener
    }

    func stop() {
        volume.stop()
        poll?.cancel()
        if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        powerSource = nil
        if let outputListener {
            var address = AudioOutput.defaultDevice
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, outputListener)
        }
        outputListener = nil
    }

    func compactLeading(_ slot: PillSlot) -> AnyView { AnyView(FlashLeading(module: self)) }
    func compactTrailing(_ slot: PillSlot) -> AnyView { AnyView(FlashTrailing(module: self)) }
    func expanded() -> AnyView { AnyView(DevicesView(module: self).task { self.refreshLevels() }) }

    private func raise(_ event: DeviceEvent) {
        self.event = event
        halo?.notch.flash(id)
    }

    private func readBattery() {
        let old = battery
        battery = MacBattery.read()
        if let event = Self.event(from: old, to: battery) { raise(event) }
    }

    private func readOutput(announce: Bool) {
        let old = output
        let device = AudioOutput.read()
        if let device, device.bluetooth {
            // The listener can fire twice for one switch: keep the levels and the poll already running.
            if case .headphones(let current) = old, current.name == device.name { return }
            output = .headphones(Headphones(name: device.name))
            startPolling(device.name)
            if announce { raise(.connected) }
        } else {
            poll?.cancel()
            poll = nil
            if let device {
                output = device.builtIn ? .builtIn(name: device.name) : .other(name: device.name)
            } else {
                output = .other(name: "No Output")
            }
            if announce, case .headphones(let gone) = old { raise(.disconnected(name: gone.name)) }
        }
    }

    /// The Devices tab just opened: one fresh read, unless the connect polls are still running.
    private func refreshLevels() {
        if poll == nil, case .headphones(let current) = output { startPolling(current.name, waits: [.zero]) }
    }

    private func startPolling(_ name: String, waits: [Duration] = pollWaits) {
        poll?.cancel()
        poll = Task { [weak self] in
            for wait in waits {
                try? await Task.sleep(for: wait)
                if Task.isCancelled { return }
                let data = await Shell.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"])
                // The device name is the token: a result for an output that is gone is dropped.
                guard let self, !Task.isCancelled,
                      case .headphones(let current) = self.output, current.name == name else { return }
                if let data, let found = Headphones.parse(data, name: name) { self.output = .headphones(found) }
            }
            self?.poll = nil    // only a task that ran to its end gets here: a replaced one returned above
        }
    }

    /// Plug or unplug wins; otherwise crossing 20% or 10% downward on battery.
    nonisolated fileprivate static func event(from old: MacBattery?, to new: MacBattery?) -> DeviceEvent? {
        guard let old, let new else { return nil }
        if old.onAC != new.onAC { return .power }
        if !new.onAC, [10, 20].contains(where: { old.percent > $0 && new.percent <= $0 }) { return .lowBattery }
        return nil
    }

    func selfCheck() {
        AppVolume.selfCheck()
        let onBattery = { MacBattery(percent: $0, charging: false, onAC: false) }
        precondition(Self.event(from: onBattery(21), to: onBattery(20)) == .lowBattery)
        precondition(Self.event(from: onBattery(20), to: onBattery(19)) == nil)
        precondition(Self.event(from: onBattery(11), to: onBattery(9)) == .lowBattery)
        precondition(Self.event(from: onBattery(50), to: MacBattery(percent: 50, charging: true, onAC: true)) == .power)
        precondition(Self.event(from: MacBattery(percent: 21, charging: true, onAC: true),
                                to: MacBattery(percent: 20, charging: false, onAC: true)) == nil)
        precondition(Self.event(from: nil, to: onBattery(5)) == nil)

        let json = Data("""
        {"SPBluetoothDataType":[{"device_connected":[
          {"Pods":{"device_minorType":"Headphones","device_batteryLevelLeft":"85%","device_batteryLevelRight":"7 %","device_batteryLevelCase":"n/a"}},
          {"Mouse":{"device_minorType":"Mouse","device_batteryLevelMain":"40%"}}]}]}
        """.utf8)
        precondition(Headphones.parse(json, name: "Pods") == Headphones(name: "Pods", left: 85, right: 7))
        precondition(Headphones.parse(json, name: "Pods")?.lowest == 7)
        // A name that differs (curly apostrophes) falls back to the only connected headphones.
        precondition(Headphones.parse(json, name: "Other")?.left == 85)
        precondition(Headphones.parse(json, name: "Mouse")?.main == 40)
        precondition(Headphones.parse(Data(), name: "Pods") == nil)
        precondition(Headphones(name: "Alex's AirPods Pro").glyph == "airpodspro" && Headphones(name: "WH-1000").glyph == "headphones")
    }
}

// MARK: - Reading the system

private enum AudioOutput {
    static let defaultDevice = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                          mScope: kAudioObjectPropertyScopeGlobal,
                                                          mElement: kAudioObjectPropertyElementMain)

    static func read() -> (name: String, bluetooth: Bool, builtIn: Bool)? {
        var device = AudioDeviceID(kAudioObjectUnknown)
        guard get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, &device),
              device != kAudioObjectUnknown else { return nil }
        var name: Unmanaged<CFString>?
        guard get(device, kAudioObjectPropertyName, &name), let name else { return nil }
        var transport: UInt32 = 0
        _ = get(device, kAudioDevicePropertyTransportType, &transport)
        return (name.takeRetainedValue() as String,
                transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE,
                transport == kAudioDeviceTransportTypeBuiltIn)
    }

    private static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) } == noErr
    }
}

private extension MacBattery {
    /// nil on a Mac with no internal battery.
    static func read() -> MacBattery? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = info[kIOPSCurrentCapacityKey] as? Int else { continue }
            let capacity = max(info[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            return MacBattery(percent: min(max(current * 100 / capacity, 0), 100),
                              charging: info[kIOPSIsChargingKey] as? Bool ?? false,
                              onAC: info[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }

    var status: String { charging ? "Charging" : onAC ? "Plugged In" : "On Battery" }
    var statusSymbol: String { charging ? "bolt.fill" : onAC ? "powerplug.fill" : "battery.75" }
}

private extension Headphones {
    /// The `system_profiler SPBluetoothDataType -json` entry for this output; nil when it is not listed.
    static func parse(_ data: Data, name: String) -> Headphones? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
        let entries: [(name: String, info: [String: Any])] = controllers
            .flatMap { $0["device_connected"] as? [[String: Any]] ?? [] }
            .flatMap { device in device.compactMap { key, value in (value as? [String: Any]).map { (key, $0) } } }
        let headphones = entries.filter { $0.info["device_minorType"] as? String == "Headphones" }
        guard let info = entries.first(where: { $0.name == name })?.info
                ?? (headphones.count == 1 ? headphones[0].info : nil) else { return nil }
        // Values are strings like "85%"; anything without digits reads as missing.
        func level(_ key: String) -> Int? {
            (info[key] as? String).flatMap { Int($0.filter(\.isNumber)) }.map { min($0, 100) }
        }
        return Headphones(name: name, left: level("device_batteryLevelLeft"), right: level("device_batteryLevelRight"),
                          case_: level("device_batteryLevelCase"), main: level("device_batteryLevelMain"))
    }

    var lowest: Int? { [left, right].compactMap { $0 }.min() ?? main }
    var glyph: String { name.localizedCaseInsensitiveContains("AirPods") ? "airpodspro" : "headphones" }
}

private func batteryTint(_ percent: Int?, charging: Bool = false) -> Color {
    guard let percent else { return .mtInk }
    if charging { return .mtGood }
    return percent <= 10 ? .mtBad : percent <= 20 ? .mtWarn : .mtInk
}

private func percentText(_ percent: Int?) -> String { percent.map { "\($0)%" } ?? "--" }

// MARK: - Views

/// A battery ring that fills from empty when it appears. Fills its frame.
private struct BatteryRing: View {
    let percent: Int?
    var charging = false
    var lineWidth = MT.Space.s4
    @State private var shown = false

    var body: some View {
        HaloRing(progress: shown ? Double(percent ?? 0) / 100 : 0, lineWidth: lineWidth,
                 tint: batteryTint(percent, charging: charging))
            .onAppear { shown = true }
    }
}

private struct FlashLeading: View {
    let module: DevicesModule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        if let content {
            HStack(spacing: MT.Space.s4) {
                Image(systemName: content.glyph)
                    .foregroundStyle(content.tint)
                    .symbolEffect(.bounce, value: shown)
                    .symbolEffectsRemoved(reduceMotion)
                Text(content.name)
            }
            .onAppear { shown = true }
            .accessibilityElement(children: .combine)
        }
    }

    private var content: (glyph: String, name: String, tint: Color)? {
        switch module.event {
        case .connected:
            guard case .headphones(let headphones) = module.output else { return nil }
            return (headphones.glyph, headphones.name, .mtInk)
        case .disconnected(let name):
            return (Headphones(name: name).glyph, name, .mtInkMuted)
        case .lowBattery:
            return ("battery.25", "Low Battery", batteryTint(module.battery?.percent))
        case .power:
            guard let battery = module.battery else { return nil }
            return (battery.statusSymbol, battery.status, battery.charging ? .mtGood : .mtInk)
        case nil:
            return nil
        }
    }
}

private struct FlashTrailing: View {
    let module: DevicesModule

    var body: some View {
        switch module.event {
        case .connected:
            if case .headphones(let headphones) = module.output {
                HStack(spacing: MT.Space.s4) {
                    BatteryRing(percent: headphones.lowest, lineWidth: MT.Space.s4 / 2)
                        .frame(width: MT.Space.s18, height: MT.Space.s18)
                    Text(percentText(headphones.lowest))
                }
                .accessibilityElement(children: .combine)
            }
        case .disconnected:
            Text("Disconnected").foregroundStyle(Color.mtInkMuted)
        case .lowBattery:
            Text(percentText(module.battery?.percent)).foregroundStyle(batteryTint(module.battery?.percent))
        case .power:
            Text(percentText(module.battery?.percent))
        case nil:
            EmptyView()
        }
    }
}

private struct DevicesView: View {
    let module: DevicesModule

    var body: some View {
        ZStack(alignment: .topTrailing) {
            switch module.page {
            case .batteries: batteries.transition(.opacity)
            case .sound: SoundPage(volume: module.volume).transition(.opacity)
            }
            HaloIconButton(module.page == .sound ? "battery.75percent" : "slider.horizontal.3",
                           label: module.page == .sound ? "Batteries" : "App Volume", size: .small) {
                module.page = module.page == .sound ? .batteries : .sound
            }
        }
        .animation(HaloMotion.nudge, value: module.page)
    }

    @ViewBuilder private var batteries: some View {
        let headphones: Headphones? = if case .headphones(let found) = module.output { found } else { nil }
        if module.battery == nil, headphones == nil {
            HaloEmptyState("hifispeaker", "Playing Through \(outputName)")
        } else {
            VStack(spacing: MT.Space.s8) {
                HStack(alignment: .top, spacing: MT.Space.s26) {
                    if let battery = module.battery {
                        DeviceGroup(rings: [("Mac", battery.percent, battery.charging)], label: "MacBook", caption: battery.status)
                    }
                    if let headphones {
                        DeviceGroup(rings: rings(headphones), label: headphones.name, caption: "Output: \(headphones.name)")
                            .transition(.opacity)
                    }
                }
                if headphones == nil {
                    Text("Output: \(outputName)").font(HaloType.caption).foregroundStyle(Color.mtInkMuted)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(MT.Motion.allowed(MT.Motion.quick), value: headphones?.name)
        }
    }

    private var outputName: String {
        switch module.output {
        case .builtIn(let name), .other(let name): name
        case .headphones(let headphones): headphones.name
        }
    }

    /// Buds report left, right and case; anything else reports one level.
    private func rings(_ headphones: Headphones) -> [(String, Int?, Bool)] {
        if headphones.left == nil, headphones.right == nil, headphones.case_ == nil {
            return [("Battery", headphones.main, false)]
        }
        return [("L", headphones.left, false), ("R", headphones.right, false), ("Case", headphones.case_, false)]
    }
}

/// One device: its rings in a row, then its name and one status line.
private struct DeviceGroup: View {
    let rings: [(name: String, percent: Int?, charging: Bool)]
    let label: String
    let caption: String

    var body: some View {
        let ring = 2 * HaloMetrics.tab
        VStack(spacing: MT.Space.s4) {
            HStack(spacing: MT.Space.s12) {
                ForEach(rings, id: \.name) { item in
                    VStack(spacing: MT.Space.s4) {
                        BatteryRing(percent: item.percent, charging: item.charging)
                            .overlay { Text(item.percent.map(String.init) ?? "--").font(HaloType.micro).foregroundStyle(Color.mtInk) }
                            .overlay(alignment: .top) {
                                if item.charging {
                                    // Black behind the bolt cuts the ring, the way the body cuts the screen.
                                    Image(systemName: "bolt.fill").font(HaloType.micro).foregroundStyle(Color.mtGood)
                                        .padding(MT.Space.s4 / 2)
                                        .background(Circle().fill(Color.black))
                                        .offset(y: -MT.Space.s6)
                                }
                            }
                            .frame(width: ring, height: ring)
                        // A lone ring is already named by the group label below it.
                        if rings.count > 1 { Text(item.name).font(HaloType.caption).foregroundStyle(Color.mtInk) }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(label) \(item.name)")
                    .accessibilityValue(item.percent.map { "\($0) Percent\(item.charging ? ", Charging" : "")" } ?? "Unknown")
                }
            }
            Text(label).font(HaloType.label).textCase(.uppercase).tracking(HaloType.labelTracking)
                .foregroundStyle(Color.mtInk).padding(.top, MT.Space.s4)
            Text(caption).font(HaloType.caption).foregroundStyle(Color.mtInkMuted)
        }
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(maxWidth: CGFloat(rings.count) * (ring + MT.Space.s12) + MT.Space.s26)
    }
}

/// One row per app making sound: its icon, a level and a mute button. Turning one down taps it;
/// back at 100% (and unmuted) the tap is removed.
private struct SoundPage: View {
    let volume: AppVolume

    var body: some View {
        Group {
            switch volume.access {
            case .denied:
                HaloEmptyState("waveform.slash", "Audio Access Is Off",
                               detail: "Allow Halo under Screen & System Audio Recording.",
                               actionTitle: "Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
            case .unknown, .asking, .granted:
                if volume.apps.isEmpty {
                    HaloEmptyState("speaker.slash", "No Apps Playing")
                } else {
                    ScrollView {
                        VStack(spacing: MT.Space.s4) {
                            ForEach(volume.apps) { app in AppRow(volume: volume, app: app) }
                        }
                        .padding(.trailing, HaloMetrics.tab + MT.Space.s4)   // clear of the page button
                    }
                }
            }
        }
        .onAppear { volume.refresh() }
    }
}

private struct AppRow: View {
    let volume: AppVolume
    let app: AudioApp

    var body: some View {
        let level = volume.level(app.id)
        HStack(spacing: MT.Space.s8) {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                    .frame(width: HaloMetrics.tab - MT.Space.s4, height: HaloMetrics.tab - MT.Space.s4)
            }
            Text(app.name).font(HaloType.caption).foregroundStyle(app.playing ? Color.mtInk : Color.mtInkMuted)
                .lineLimit(1).truncationMode(.tail)
                .frame(width: MT.Space.s26 * 3, alignment: .leading)
            HaloLevelBar(Double(level.volume), tint: level.muted ? .mtInkMuted : .mtInk,
                         set: { volume.set(app.id, volume: Float($0)) },
                         done: {
                             // A drag that ends at the top means "leave it alone": no tap.
                             if level.volume >= 0.98 { volume.set(app.id, volume: 1) }
                         })
                .accessibilityLabel("\(app.name) Volume")
            HaloIconButton(level.muted || level.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                           label: level.muted ? "Unmute \(app.name)" : "Mute \(app.name)", size: .small) {
                volume.set(app.id, muted: !level.muted)
            }
        }
    }
}
