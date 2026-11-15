import AppKit
import CoreAudio
import Accelerate

/// One app making sound, with every audio process that belongs to it (a browser's helpers too).
struct AudioApp: Identifiable, Equatable {
    let id: String              // the app's bundle id
    let name: String
    var processes: [AudioObjectID]
    var playing: Bool
}

/// A level an owner chose for an app. 1 and not muted means "leave it alone": no tap exists then.
struct AppLevel: Equatable {
    var volume: Float = 1
    var muted = false
    var gain: Float { muted ? 0 : volume }
    var untouched: Bool { !muted && volume >= 1 }
}

/// Whether Halo may capture app audio (the system "audio recording" grant for process taps).
enum CaptureAccess: Equatable { case unknown, asking, granted, denied }

/// Per-app volume through CoreAudio process taps. A tap exists only for an app the owner turned down
/// or muted: the tap mutes the app at the source and Halo plays it back, scaled, into the current
/// output. Back at 100% the tap is destroyed and the app plays through untouched again. Nothing is
/// kept across launches: quitting Halo always gives every app its own sound back.
@MainActor @Observable
final class AppVolume {
    private(set) var apps: [AudioApp] = []
    private(set) var levels: [String: AppLevel] = [:]
    private(set) var access: CaptureAccess = .unknown

    @ObservationIgnored private var taps: [String: AppTap] = [:]
    @ObservationIgnored private var listening = false
    @ObservationIgnored private var watched = Set<AudioObjectID>()

    func level(_ id: String) -> AppLevel { levels[id] ?? AppLevel() }

    /// Called while the sound page is open and from the process listeners. Event-driven, no polling.
    func refresh() {
        listen()
        let found = Self.scan()
        found.flatMap(\.processes).filter { watched.insert($0).inserted }.forEach(watchRunning)
        // Apps the owner changed stay listed while paused, so they can be put back.
        let kept = apps.filter { !levels[$0.id, default: AppLevel()].untouched && !found.map(\.id).contains($0.id) }
            .map { var app = $0; app.playing = false; return app }
        let shown = (found.filter { $0.playing || !level($0.id).untouched } + kept).sorted { $0.name < $1.name }
        if shown != apps { apps = shown }
        // A browser starts a new helper for new audio: re-tap when an app's processes changed.
        for app in found where taps[app.id] != nil && taps[app.id]?.processes != app.processes {
            retap(app.id)
        }
    }

    func set(_ id: String, volume: Float? = nil, muted: Bool? = nil) {
        var level = level(id)
        if let volume { level.volume = min(max(volume, 0), 1) }
        if let muted { level.muted = muted }
        levels[id] = level
        if level.untouched {
            taps.removeValue(forKey: id)?.invalidate()
            levels[id] = nil
        } else if let tap = taps[id] {
            tap.gain = level.gain
        } else {
            withAccess { [weak self] in self?.retap(id) }
        }
    }

    /// Every tap gone: on quit, and when capture access is lost.
    func stop() {
        taps.values.forEach { $0.invalidate() }
        taps = [:]
    }

    // MARK: Taps

    private func retap(_ id: String) {
        taps.removeValue(forKey: id)?.invalidate()
        let level = level(id)
        guard !level.untouched, access == .granted,
              let app = (Self.scan() + apps).first(where: { $0.id == id }), !app.processes.isEmpty,
              let output = AudioDevices.defaultOutput(), let uid = AudioDevices.uid(output) else { return }
        taps[id] = AppTap(processes: app.processes, output: output, outputUID: uid, gain: level.gain)
    }

    /// Asks once (the system prompt), then runs `then` only if granted. Denied: the page says so.
    private func withAccess(_ then: @escaping @MainActor () -> Void) {
        switch CaptureTCC.preflight() {
        case .granted: access = .granted; then()
        case .denied: access = .denied
        case .unknown, .asking:
            access = .asking
            CaptureTCC.request { [weak self] granted in
                Task { @MainActor in
                    self?.access = granted ? .granted : .denied
                    if granted { then() }
                }
            }
        }
    }

    // MARK: Listening

    private func listen() {
        guard !listening else { return }
        listening = true
        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        var processes = AudioDevices.address(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &processes, .main, changed)
        // A new output: every tap moves to it (a tap plays into one device).
        var output = AudioDevices.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &output, .main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Array(self.taps.keys).forEach(self.retap)
            }
        }
    }

    private func watchRunning(_ process: AudioObjectID) {
        var running = AudioDevices.address(kAudioProcessPropertyIsRunningOutput)
        AudioObjectAddPropertyListenerBlock(process, &running, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // MARK: Reading the process list

    private static func scan() -> [AudioApp] {
        let own = getpid()
        var groups: [String: AudioApp] = [:]
        for process in AudioDevices.list(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) {
            var pid = pid_t(0)
            guard AudioDevices.get(process, kAudioProcessPropertyPID, &pid), pid != own,
                  let app = owner(of: pid), let id = app.bundleIdentifier else { continue }
            var running = UInt32(0)
            _ = AudioDevices.get(process, kAudioProcessPropertyIsRunningOutput, &running)
            var group = groups[id] ?? AudioApp(id: id, name: app.localizedName ?? id, processes: [], playing: false)
            group.processes.append(process)
            group.playing = group.playing || running != 0
            groups[id] = group
        }
        return Array(groups.values)
    }

    /// The app a process plays for: itself, the app responsible for it (WebKit's GPU process plays for
    /// Safari), or the app whose bundle id prefixes it (com.google.Chrome.helper). nil for daemons.
    private static func owner(of pid: pid_t) -> NSRunningApplication? {
        func regular(_ app: NSRunningApplication?) -> NSRunningApplication? {
            app?.activationPolicy == .regular ? app : nil
        }
        if let app = regular(NSRunningApplication(processIdentifier: pid)) { return app }
        if let responsible = Responsibility.pid(for: pid), responsible != pid,
           let app = regular(NSRunningApplication(processIdentifier: responsible)) { return app }
        guard let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return nil }
        return NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && $0.bundleIdentifier.map { id.hasPrefix($0 + ".") } == true
        }
    }

    static func selfCheck() {
        precondition(AppLevel().untouched && AppLevel().gain == 1)
        precondition(!AppLevel(volume: 0.5).untouched && AppLevel(volume: 0.5).gain == 0.5)
        precondition(AppLevel(volume: 1, muted: true).gain == 0 && !AppLevel(volume: 1, muted: true).untouched)
        // The renderer: a ramp from the old gain to the new across one buffer, the tap's channels spread over the output's.
        var input: [Float] = [1, 1, 1, 1], output = [Float](repeating: 9, count: 4)
        AppTap.mix(input: &input, inChannels: 2, output: &output, outChannels: 2, frames: 2, from: 1, to: 1)
        precondition(output == [1, 1, 1, 1])
        AppTap.mix(input: &input, inChannels: 2, output: &output, outChannels: 2, frames: 2, from: 0, to: 0)
        precondition(output == [0, 0, 0, 0])
        var mono = [Float](repeating: 9, count: 2)
        AppTap.mix(input: &input, inChannels: 2, output: &mono, outChannels: 1, frames: 2, from: 0.5, to: 0.5)
        precondition(mono == [0.5, 0.5])
    }
}

// MARK: One tap

/// A process tap on one app's processes, an aggregate device around the current output, and an
/// IOProc that copies the tap into the output at `gain`. The aggregate never changes the output's
/// sample rate (the output is its clock; the tap is drift-compensated into it), and the output's own
/// input streams are switched off for the IOProc, so a headset's microphone is never opened
/// (opening it drops a Bluetooth headset into its call profile: buzzing, low quality).
final class AppTap: @unchecked Sendable {
    let processes: [AudioObjectID]
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var alive: AudioObjectPropertyListenerBlock?
    /// Written on the main thread, read on the IO thread: a Float store is atomic on Apple silicon.
    private let target = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private let applied = UnsafeMutablePointer<Float>.allocate(capacity: 1)

    var gain: Float {
        get { target.pointee }
        set { target.pointee = newValue }
    }

    init?(processes: [AudioObjectID], output: AudioObjectID, outputUID: String, gain: Float) {
        self.processes = processes
        target.initialize(to: gain)
        applied.initialize(to: gain)

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.muteBehavior = .mutedWhenTapped     // muted only while Halo reads it: if Halo dies, the app plays again
        description.isPrivate = true
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { invalidate(); return nil }

        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Halo App Volume",
            kAudioAggregateDeviceUIDKey: "app.newitools.halo.volume." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceClockDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        guard AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate) == noErr else { invalidate(); return nil }

        // The aggregate's input streams are the output device's own (a headset mic) first, then the tap's.
        let skip = AudioDevices.streamCount(output, scope: kAudioObjectPropertyScopeInput)
        let target = self.target, applied = self.applied
        let queue = DispatchQueue(label: "app.newitools.halo.volume", qos: .userInteractive)
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, queue) { _, input, _, output, _ in
            AppTap.render(input, output, skip: skip, target: target, applied: applied)
        }
        guard status == noErr, let proc else { invalidate(); return nil }
        Self.switchOff(inputs: skip, of: aggregate, for: proc)

        // Started before the aggregate is up, the IOProc reads silence while the app is already muted.
        if AudioDevices.isAlive(aggregate) {
            AudioDeviceStart(aggregate, proc)
        } else {
            var address = AudioDevices.address(kAudioDevicePropertyDeviceIsAlive)
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self, let proc = self.proc, AudioDevices.isAlive(self.aggregate) else { return }
                AudioDeviceStart(self.aggregate, proc)
            }
            alive = listener
            AudioObjectAddPropertyListenerBlock(aggregate, &address, .main, listener)
        }
    }

    deinit { invalidate() }

    /// Stops the IOProc and destroys the aggregate and the tap, which unmutes the app. Safe to repeat.
    func invalidate() {
        if let alive, aggregate != kAudioObjectUnknown {
            var address = AudioDevices.address(kAudioDevicePropertyDeviceIsAlive)
            AudioObjectRemovePropertyListenerBlock(aggregate, &address, .main, alive)
        }
        alive = nil
        if let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        proc = nil
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        aggregate = AudioObjectID(kAudioObjectUnknown)
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    private static func switchOff(inputs count: Int, of device: AudioObjectID, for proc: AudioDeviceIOProcID) {
        guard count > 0 else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyIOProcStreamUsage,
                                                 mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        let usage = raw.bindMemory(to: AudioHardwareIOProcStreamUsage.self, capacity: 1)
        usage.pointee.mIOProc = unsafeBitCast(proc, to: UnsafeMutableRawPointer.self)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return }
        let streams = Int(usage.pointee.mNumberStreams)
        let flags = raw.advanced(by: MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!)
            .bindMemory(to: UInt32.self, capacity: streams)
        for index in 0..<min(count, streams) { flags[index] = 0 }
        AudioObjectSetPropertyData(device, &address, 0, nil, size, raw)
    }

    /// The IO thread: no locks, no allocation.
    private static func render(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>,
                               skip: Int, target: UnsafeMutablePointer<Float>, applied: UnsafeMutablePointer<Float>) {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outs = UnsafeMutableAudioBufferListPointer(output)
        let from = applied.pointee, to = target.pointee
        applied.pointee = to
        guard skip < ins.count, let source = ins[skip].mData else {
            for buffer in outs { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
            return
        }
        let inChannels = max(Int(ins[skip].mNumberChannels), 1)
        let frames = Int(ins[skip].mDataByteSize) / MemoryLayout<Float>.size / inChannels
        let samples = source.assumingMemoryBound(to: Float.self)
        for buffer in outs {
            guard let data = buffer.mData else { continue }
            let outChannels = max(Int(buffer.mNumberChannels), 1)
            let outFrames = min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / outChannels)
            memset(data, 0, Int(buffer.mDataByteSize))
            mix(samples, inChannels, data.assumingMemoryBound(to: Float.self), outChannels, outFrames, from, to)
        }
    }

    /// Interleaved float frames, channel n of the output taking channel n mod inChannels of the tap,
    /// the gain ramping linearly across the buffer so a move of the slider never clicks.
    private static func mix(_ input: UnsafePointer<Float>, _ inChannels: Int, _ output: UnsafeMutablePointer<Float>,
                            _ outChannels: Int, _ frames: Int, _ from: Float, _ to: Float) {
        guard frames > 0 else { return }
        let step = (to - from) / Float(frames)
        for frame in 0..<frames {
            let gain = from + step * Float(frame)
            for channel in 0..<outChannels {
                output[frame * outChannels + channel] = input[frame * inChannels + channel % inChannels] * gain
            }
        }
    }

    static func mix(input: inout [Float], inChannels: Int, output: inout [Float], outChannels: Int, frames: Int,
                    from: Float, to: Float) {
        input.withUnsafeBufferPointer { i in
            output.withUnsafeMutableBufferPointer { o in
                mix(i.baseAddress!, inChannels, o.baseAddress!, outChannels, frames, from, to)
            }
        }
    }
}

// MARK: CoreAudio helpers

enum AudioDevices {
    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var address = address(selector, scope)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, UnsafeMutableRawPointer($0))
        } == noErr
    }

    static func list(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = address(selector)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func defaultOutput() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        return get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, &device)
            && device != kAudioObjectUnknown ? device : nil
    }

    static func uid(_ device: AudioObjectID) -> String? { string(device, kAudioDevicePropertyDeviceUID) }
    static func name(_ device: AudioObjectID) -> String? { string(device, kAudioObjectPropertyName) }

    private static func string(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, UnsafeMutableRawPointer($0))
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func streamCount(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = address(kAudioDevicePropertyStreams, scope)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    static func isAlive(_ device: AudioObjectID) -> Bool {
        var alive = UInt32(0)
        return get(device, kAudioDevicePropertyDeviceIsAlive, &alive) && alive != 0
    }
}

/// libsystem's "which app is this process working for" (Activity Monitor's grouping). Looked up at
/// run time; nil if it ever goes away, and the bundle id prefix match takes over.
private enum Responsibility {
    private typealias Lookup = @convention(c) (pid_t) -> pid_t
    private static let lookup: Lookup? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Lookup.self) }

    static func pid(for pid: pid_t) -> pid_t? {
        guard let lookup else { return nil }
        let responsible = lookup(pid)
        return responsible > 0 ? responsible : nil
    }
}

/// The audio-capture grant has no public preflight, so TCC.framework's is looked up at run time (the
/// way Apple's own sample for process taps does). Missing symbols read as "unknown": then the first
/// tap simply triggers the system prompt.
private enum CaptureTCC {
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let framework = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString

    static func preflight() -> CaptureAccess {
        guard let symbol = dlsym(framework, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    static func request(_ done: @escaping @Sendable (Bool) -> Void) {
        guard let symbol = dlsym(framework, "TCCAccessRequest") else { done(true); return }
        unsafeBitCast(symbol, to: Request.self)(service, nil) { done($0) }
    }
}
