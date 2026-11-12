import AppKit
import SwiftUI
import MacToolsKit
import HaloLockScreen

/// Halo's widgets on the lock screen (docs/LOCKSCREEN.md): one click-through-where-empty panel per screen,
/// lifted above the lock screen by `LockSpace` (private SkyLight, its own target) while locked and removed on unlock.
/// Reads the modules' existing models; owns no data of its own. Never key, so the password field keeps the keyboard.
@MainActor
final class LockLayer {
    /// UserDefaults `lockScreenWidgets`, default on. Read at each lock.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "lockScreenWidgets") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "lockScreenWidgets") }
    }

    private let media: Media
    private let registry: ModuleRegistry
    private var space: LockSpace?
    private var monitor: LockMonitor?
    private var panels: [LockPanel] = []
    private var observers: [NSObjectProtocol] = []
    private var lockedAt: Date?
    /// Set when a cycle went wrong (a panel still on screen after unlock): off until Halo restarts.
    private var broken = false

    init(media: Media, registry: ModuleRegistry) {
        self.media = media
        self.registry = registry
    }

    func start() {
        monitor = LockMonitor { [weak self] screen in self?.screen(screen) }
        let center = NSWorkspace.shared.notificationCenter
        // Nothing runs while the display sleeps: the panels leave, and come back on wake if still locked.
        observers = [
            center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.remove("display slept") }
            },
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if LockMonitor.current == .locked { self?.screen(.locked) } }
            },
        ]
        if Self.enabled { _ = prepare() }   // the Space is made early, so a lock only has to raise it
        if LockMonitor.current == .locked { screen(.locked) }
    }

    func stop() {
        monitor?.stop()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        remove("quit")
        space?.teardown()
        space = nil
    }

    /// Creates the Space once. nil (and logged) when SkyLight is missing anything: the feature is then off.
    private func prepare() -> LockSpace? {
        if space == nil {
            let made = LockSpace()
            space = made
            LockLog.write("space: \(made.state) id=\(made.spaceID)")
        }
        guard let space else { return nil }
        if case .unavailable = space.state { return nil }
        return space
    }

    private func screen(_ screen: LockMonitor.Screen) {
        switch screen {
        case .locked:
            guard Self.enabled, !broken, let space = prepare(), space.state != .shown else { return }
            lockedAt = .now
            panels = NSScreen.screens.flatMap { LockPanel.pair(for: $0, media: media, registry: registry) }
            panels.forEach { $0.onOcclusion = { [weak self] panel in self?.logOcclusion(panel) } }
            space.show(panels)
            LockLog.write("lock: \(panels.count) panel(s) \(panels.map(\.windowNumber)) shown; \(summary())")
        case .unlocked:
            remove("unlock")
        }
    }

    /// Orders every panel out and sinks the Space. Then checks nothing of ours is left on screen.
    private func remove(_ reason: String) {
        guard let space, space.state == .shown else { return }
        space.hide(panels)
        let ids = Set(panels.map(\.windowNumber))
        panels.forEach { $0.onOcclusion = nil; $0.close() }
        panels = []
        LockLog.write("\(reason): panels removed")
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            let left = LockLog.onScreen().filter(ids.contains)
            LockLog.write("1 s after \(reason), lock panels still on screen: \(left)")
            if !left.isEmpty { self?.broken = true; LockLog.write("disabled until Halo restarts") }
        }
    }

    private func logOcclusion(_ panel: LockPanel) {
        guard let lockedAt else { return }
        let ms = Int(Date.now.timeIntervalSince(lockedAt) * 1000)
        LockLog.write("panel \(panel.windowNumber) visible=\(panel.occlusionState.contains(.visible)) at +\(ms) ms")
    }

    private func summary() -> String {
        let weather = (registry.module(.weather) as? WeatherModule)?.reading != nil
        let battery = (registry.module(.devices) as? DevicesModule)?.battery.map { "\($0.percent)%" } ?? "none"
        let timer = (registry.module(.timer) as? TimerModule)?.state ?? .idle
        return "track=\(media.track != nil) weather=\(weather) battery=\(battery) timer=\(timer)"
    }
}

/// `~/Library/Logs/Halo/LockScreen.log`: one line per lock, unlock, display sleep and visibility change.
enum LockLog {
    static var url: URL { HaloLog.folder.appending(path: "LockScreen.log") }
    static func write(_ message: String) { HaloLog.write("LockScreen", message) }

    /// Our windows the window server shows anywhere right now.
    static func onScreen() -> [Int] {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return all.filter { $0[kCGWindowOwnerPID as String] as? Int32 == getpid() }.compactMap { $0[kCGWindowNumber as String] as? Int }
    }
}

/// Never key, never main: typing, Escape and Touch ID stay with the lock screen. The status line ignores the mouse;
/// the player card's panel takes clicks (its buttons), and is no bigger than the card.
final class LockPanel: NSPanel {
    var onOcclusion: ((LockPanel) -> Void)?

    /// The status line and the player card for one screen.
    @MainActor static func pair(for screen: NSScreen, media: Media, registry: ModuleRegistry) -> [LockPanel] {
        let live = LiveLockValues(media: media, registry: registry)
        return [LockPanel(LockMetrics.status(in: screen.frame), clickThrough: true, content: live.status),
                LockPanel(LockMetrics.card(in: screen.frame), clickThrough: false, content: live.player)]
    }

    init(_ rect: CGRect, clickThrough: Bool, content: some View) {
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        ignoresMouseEvents = clickThrough
        level = NSWindow.Level(Int(CGShieldingWindowLevel()))
        collectionBehavior = [.stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        contentView = LockHostingView(rootView: AnyView(content))
        NotificationCenter.default.addObserver(self, selector: #selector(occluded), name: NSWindow.didChangeOcclusionStateNotification, object: self)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    @objc private func occluded() { onOcclusion?(self) }
}

private final class LockHostingView: NSHostingView<AnyView> {
    // Halo is never the active app (and never is on the lock screen): every click is a first click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
}

// MARK: Views

/// What the layer shows, as plain values, so `--lock-check` can render it with sample data too.
struct LockSceneValues {
    var track: Track?
    var artwork: NSImage?
    var tint: Color?
    var modes: PlayerModes?
    var weather: WeatherReading?
    var battery: MacBattery?
    var output = OutputState.other(name: "No Output")
    var timer: TimerState = .idle
}

/// The live models, read inside each view's body, so Observation redraws only what changed.
@MainActor
struct LiveLockValues {
    let media: Media
    let registry: ModuleRegistry

    var values: LockSceneValues {
        let devices = registry.module(.devices) as? DevicesModule
        return LockSceneValues(track: media.track, artwork: media.artwork, tint: media.tint, modes: media.modes,
                               weather: (registry.module(.weather) as? WeatherModule)?.reading,
                               battery: devices?.battery, output: devices?.output ?? .other(name: "No Output"),
                               timer: (registry.module(.timer) as? TimerModule)?.state ?? .idle)
    }

    var status: some View { LiveView { LockStatus(values: values) } }
    var player: some View {
        LiveView { LockPlayer(values: values, send: media.send, shuffle: media.setShuffle) }
    }
}

/// Re-runs its closure in body, so the reads in it are tracked.
private struct LiveView<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

// MARK: Status line

/// One centred line under the system clock: battery, headphones, air quality, temperature, next sunrise or sunset,
/// a running timer. White with a soft shadow, no background.
struct LockStatus: View {
    let values: LockSceneValues

    var body: some View {
        HStack(spacing: MT.Space.s26) {
            if let battery = values.battery {
                item(battery.charging ? "bolt.fill" : "laptopcomputer", "\(battery.percent)%")
            }
            if case .headphones(let phones) = values.output, let level = phones.main ?? [phones.left, phones.right].compactMap({ $0 }).min() {
                item("headphones", "\(level)%")
            }
            if let weather = values.weather {
                if let aqi = weather.aqi { item("wind", "AQI \(aqi)", label: Self.aqiName(aqi)) }
                item(condition(code: weather.code, isDay: weather.isDay).symbol, degrees(weather.temp), fill: true)
                if let sun = Self.nextSun(weather, after: .now) {
                    item(sun.rise ? "sunrise.fill" : "sunset.fill", sun.at.formatted(date: .omitted, time: .shortened))
                }
            }
            switch values.timer {
            case .running(let end, _) where end > .now:
                item("timer", nil) { Text(timerInterval: Date.now...end, countsDown: true) }
            case .paused:
                item("timer", values.timer.clock(), label: "Paused")
            case .finished:
                item("bell.fill", "Done")
            default:
                EmptyView()
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(HaloMetrics.shadowOpacity), radius: LockMetrics.shadowRadius)
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    private func item(_ symbol: String, _ value: String?, label: String? = nil, fill: Bool = false,
                      @ViewBuilder live: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: MT.Space.s6) {
            Image(systemName: symbol).symbolVariant(fill ? .fill : .none).font(HaloType.glyphRegular)
            if let value { Text(value).font(HaloType.lockTitle).monospacedDigit() }
            live().font(HaloType.lockTitle).monospacedDigit()
            if let label { Text(label).font(HaloType.caption).opacity(0.8) }
        }
    }

    /// The US AQI band names (EPA).
    nonisolated static func aqiName(_ aqi: Int) -> String {
        switch aqi {
        case ..<51: "Good"
        case ..<101: "Moderate"
        case ..<151: "Unhealthy For Sensitive Groups"
        case ..<201: "Unhealthy"
        case ..<301: "Very Unhealthy"
        default: "Hazardous"
        }
    }

    /// The first sunrise or sunset still ahead; nil when the cached days are all past.
    nonisolated static func nextSun(_ weather: WeatherReading, after now: Date) -> (rise: Bool, at: Date)? {
        let events = (weather.sunrise ?? []).map { (rise: true, at: $0) } + (weather.sunset ?? []).map { (rise: false, at: $0) }
        return events.filter { $0.at > now }.min { $0.at < $1.at }
    }

    nonisolated static func selfCheck() {
        precondition(aqiName(50) == "Good" && aqiName(154) == "Unhealthy" && aqiName(400) == "Hazardous")
        let day = Date(timeIntervalSince1970: 1_000_000)
        var weather = WeatherReading(temp: 0, feelsLike: 0, high: 0, low: 0, code: 0, isDay: true, place: "", fetched: day)
        weather.sunrise = [day + 100, day + 86_500]
        weather.sunset = [day + 40_000, day + 126_000]
        precondition(nextSun(weather, after: day + 50)?.rise == true)
        precondition(nextSun(weather, after: day + 200).map { !$0.rise && $0.at == day + 40_000 } == true)
        precondition(nextSun(weather, after: day + 200_000) == nil)
    }
}

// MARK: Player card

/// A thin progress bar. While playing, one Core Animation run from now to the end moves it (no SwiftUI tick); in the
/// `--lock-check` render, where layers do not draw, it is plain shapes.
private struct LockProgress: View {
    let fraction: Double
    let remaining: Double?      // nil: paused, the bar stands still
    let ink: Color
    @Environment(\.lockRender) private var render

    var body: some View {
        if render {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.mtRingTrack)
                    Capsule().fill(ink).frame(width: geometry.size.width * min(max(fraction, 0), 1))
                }
            }
        } else {
            Bar(setting: .init(fraction: fraction, remaining: remaining, ink: NSColor(ink).cgColor,
                               track: NSColor(Color.mtRingTrack).cgColor))
        }
    }

    struct Bar: NSViewRepresentable {
        struct Setting: Equatable { var fraction: Double; var remaining: Double?; var ink, track: CGColor }
        let setting: Setting

        func makeNSView(context: Context) -> BarView { BarView() }
        func updateNSView(_ view: BarView, context: Context) { view.setting = setting }
    }

    final class BarView: NSView {
        var setting: Bar.Setting? { didSet { if setting != oldValue { needsLayout = true } } }
        private let fill = CALayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            fill.anchorPoint = CGPoint(x: 0, y: 0.5)
            layer?.addSublayer(fill)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            guard let setting, let layer else { return }
            layer.backgroundColor = setting.track
            layer.cornerRadius = bounds.height / 2
            fill.backgroundColor = setting.ink
            fill.cornerRadius = bounds.height / 2
            fill.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
            fill.position = CGPoint(x: 0, y: bounds.midY)
            let from = min(max(setting.fraction, 0), 1)
            fill.removeAllAnimations()
            fill.transform = CATransform3DMakeScale(from, 1, 1)
            guard let remaining = setting.remaining, remaining > 0 else { return }
            fill.transform = CATransform3DIdentity
            let run = CABasicAnimation(keyPath: "transform.scale.x")
            run.fromValue = from
            run.toValue = 1
            run.duration = remaining
            // A 220 pt bar over minutes moves a fraction of a point per frame: a few frames a second is plenty.
            run.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: 4, preferred: 2)
            fill.add(run, forKey: "progress")
        }
    }
}

extension EnvironmentValues {
    /// ImageRenderer draws nothing at all under a glass effect, so `--lock-check` renders the tint alone.
    @Entry var lockRender = false
}

private struct LockGlass<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.lockRender) private var render

    func body(content: Content) -> some View {
        // Frosted like the system's own lock-screen glass: a light veil and a thin bright rim, not a dark card.
        let tinted = content
            .background(Color.black.opacity(LockMetrics.tint), in: shape)
            .background(Color.white.opacity(0.08), in: shape)
            .overlay(shape.stroke(Color.white.opacity(0.22), lineWidth: 1))
        if render { tinted } else { tinted.glassEffect(.regular, in: shape) }
    }
}

/// The compact player: artwork, title and artist; a thin progress bar with elapsed and remaining; shuffle (Music and
/// Spotify only), previous, play/pause, next, and the current output. Empty while nothing plays.
struct LockPlayer: View {
    let values: LockSceneValues
    let send: (MediaCommand) -> Void
    let shuffle: (Bool) -> Void

    var body: some View {
        if let track = values.track {
            let ink = values.tint ?? .mtInk
            VStack(spacing: MT.Space.s8) {
                HStack(spacing: MT.Space.s10) {
                    ZStack {
                        Color.mtFillInset
                        if let artwork = values.artwork {
                            Image(nsImage: artwork).resizable().aspectRatio(contentMode: .fill)
                        } else {
                            Image(systemName: "music.note").font(HaloType.glyphSmall).foregroundStyle(Color.mtInkMuted)
                        }
                    }
                    .frame(width: LockMetrics.artwork, height: LockMetrics.artwork)
                    .clipShape(RoundedRectangle(cornerRadius: MT.Radius.control, style: .continuous))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(track.title).font(HaloType.lockTitle).foregroundStyle(Color.mtInk)
                        if let artist = track.artist, !artist.isEmpty {
                            Text(artist).font(HaloType.title.weight(.regular)).foregroundStyle(Color.mtInkMuted)
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "waveform").font(HaloType.glyphSmall).foregroundStyle(ink)
                        .opacity(track.playing ? 1 : 0.4)
                }
                if let duration = track.duration, duration > 0 {
                    progress(track, duration: duration, ink: ink)
                }
                controls(track)
            }
            .padding(MT.Space.s18)
            .frame(width: LockMetrics.player.width, height: LockMetrics.player.height)
            .modifier(LockGlass(shape: RoundedRectangle(cornerRadius: MT.Radius.section, style: .continuous)))
        }
    }

    /// The system moves the bar and the digits while playing (no SwiftUI tick); a click seeks.
    private func progress(_ track: Track, duration: Double, ink: Color) -> some View {
        let position = track.position()
        let start = Date.now - position, end = start + duration
        let running = track.playing && track.rate > 0 && position < duration
        return VStack(spacing: MT.Space.s4 / 2) {
            LockProgress(fraction: duration > 0 ? position / duration : 0, remaining: running ? duration - position : nil, ink: ink)
                .frame(height: LockMetrics.progress)
            .overlay {
                GeometryReader { geometry in
                    Color.clear.contentShape(Rectangle()).onTapGesture { point in
                        send(.seek(Double(min(max(point.x / max(geometry.size.width, 1), 0), 1)) * duration))
                    }
                }
                .padding(.vertical, -MT.Space.s6)
            }
            HStack {
                if running {
                    Text(timerInterval: start...end, countsDown: false)
                    Spacer()
                    HStack(spacing: 0) { Text("-"); Text(timerInterval: Date.now...end, countsDown: true) }
                } else {
                    Text(Self.clock(position))
                    Spacer()
                    Text("-" + Self.clock(duration - position))
                }
            }
            .font(HaloType.caption.monospacedDigit()).foregroundStyle(Color.mtInkMuted)
        }
    }

    private func controls(_ track: Track) -> some View {
        HStack(spacing: 0) {
            Group {
                if let modes = values.modes {
                    HaloIconButton("shuffle", label: modes.shuffle ? "Shuffle Is On" : "Shuffle") { shuffle(!modes.shuffle) }
                        .opacity(modes.shuffle ? 1 : 0.5)
                } else {
                    Color.clear.frame(width: HaloMetrics.tab)
                }
            }
            Spacer(minLength: 0)
            HaloIconButton("backward.fill", label: "Previous", size: .large) { send(.previous) }
            Spacer(minLength: 0)
            HaloIconButton(track.playing ? "pause.fill" : "play.fill", label: track.playing ? "Pause" : "Play", size: .large) {
                send(.toggle)
            }
            .contentTransition(.symbolEffect(.replace))
            Spacer(minLength: 0)
            HaloIconButton("forward.fill", label: "Next", size: .large) { send(.next) }
            Spacer(minLength: 0)
            // shortcut: shows the output only; switching outputs from here can come later if wanted.
            Image(systemName: outputSymbol).font(HaloType.glyphRegular).foregroundStyle(Color.mtInkMuted)
                .frame(width: HaloMetrics.tab, height: HaloMetrics.tab)
                .help(outputName).accessibilityLabel(outputName)
        }
    }

    private var outputSymbol: String {
        switch values.output {
        case .headphones(let phones): phones.name.localizedCaseInsensitiveContains("airpods") ? "airpods" : "headphones"
        case .builtIn: "laptopcomputer"
        // Wired EarPods and other headsets report as a plain output; name them by what they are.
        case .other(let name): ["earpods", "headphone", "headset", "buds"].contains { name.lowercased().contains($0) } ? "headphones" : "hifispeaker"
        }
    }

    private var outputName: String {
        switch values.output {
        case .headphones(let phones): phones.name
        case .builtIn(let name), .other(let name): name
        }
    }

    nonisolated static func clock(_ seconds: Double) -> String {
        // Hours like the live Text(timerInterval:) countdown uses, so playing and paused read the same ("1:32:05").
        let whole = Int(max(seconds, 0).rounded())
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
                             : String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

// MARK: Check

/// `--lock-check <folder>`: renders the layer with the real data (and once with every card) to PNGs, then runs a
/// show/hide cycle through a real private Space, invisibly (alpha 0), and checks nothing is left on screen. No locking.
@MainActor
enum LockCheck {
    static func run(_ folder: URL, media: Media, registry: ModuleRegistry) async -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) {
            print((condition ? "pass: " : "FAIL: ") + what)
            ok = ok && condition
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(3))     // the media stream's first lines and artwork
        guard let screen = NSScreen.screens.first else { expect(false, "a screen"); return false }

        LockStatus.selfCheck()
        precondition(LockPlayer.clock(61.4) == "1:01" && LockPlayer.clock(-3) == "0:00")
        let live = LiveLockValues(media: media, registry: registry).values
        print("live data: track=\(live.track?.title ?? "none") weather=\(live.weather?.place ?? "none") aqi=\(live.weather?.aqi.map(String.init) ?? "none") sun=\(live.weather?.sunrise != nil) battery=\(live.battery.map { "\($0.percent)%" } ?? "none") output=\(live.output) timer=\(live.timer)")
        // Sample values fill only what is missing (an old weather cache has no AQI or sunrise yet).
        var timer = live
        if timer.track == nil {
            timer.track = Track(title: "Sample Song", artist: "Sample Artist", album: nil, duration: 200, elapsed: 0,
                                stamp: .now, rate: 1, playing: true, bundleID: "com.apple.Music")
        }
        if timer.timer == .idle { timer.timer = .running(end: .now + 24 * 60 + 59, total: 25 * 60) }
        var weather = timer.weather ?? WeatherReading(temp: 53, feelsLike: 50, high: 61, low: 48, code: 2, isDay: true,
                                                      place: "Sample", fetched: .now)
        weather.aqi = weather.aqi ?? 154
        weather.sunset = weather.sunset ?? [Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: .now) ?? .now]
        timer.weather = weather
        timer.battery = timer.battery ?? MacBattery(percent: 82, charging: false, onAC: false)
        if case .headphones = timer.output {} else { timer.output = .headphones(Headphones(name: "AirPods Pro", main: 76)) }

        for (name, values) in [("live", live), ("timer", timer)] {
            let path = folder.appending(path: "lockscreen-\(name).png")
            expect(await capture(values, on: screen, to: path), "rendered \(path.path)")
        }

        // The real lifecycle, invisibly.
        let space = LockSpace()
        guard case .ready = space.state else { expect(false, "space ready (\(space.state))"); return false }
        let panels = NSScreen.screens.flatMap { LockPanel.pair(for: $0, media: media, registry: registry) }
        panels.forEach { $0.alphaValue = 0 }
        expect(panels.allSatisfy { !$0.canBecomeKey && !$0.canBecomeMain }, "panels can never be key or main")
        space.show(panels)
        try? await Task.sleep(for: .milliseconds(300))
        expect(space.state == .shown, "shown")
        expect(panels.allSatisfy { $0.isVisible && !$0.isOnActiveSpace }, "\(panels.count) panel(s) moved into the lock Space")
        expect(NSApp.keyWindow == nil, "no key window")
        space.hide(panels)
        try? await Task.sleep(for: .milliseconds(300))
        let ids = Set(panels.map(\.windowNumber))
        expect(space.state == .hidden, "hidden")
        expect(LockLog.onScreen().filter(ids.contains).isEmpty, "nothing left on screen after hide")
        space.teardown()
        panels.forEach { $0.close() }
        expect(LockLog.onScreen().filter(ids.contains).isEmpty, "nothing left on screen after teardown")
        return ok
    }

    /// Draws the whole screen as the lock screen would have it (wallpaper, our status line and card at their rects;
    /// the system clock and user picture are not ours and are left out) with ImageRenderer, at 1x. Offscreen there is no
    /// window server backdrop, so the glass shows only its black tint here; on the lock screen it also blurs.
    private static func capture(_ values: LockSceneValues, on screen: NSScreen, to url: URL) async -> Bool {
        let frame = screen.frame
        func place(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX - frame.minX, y: frame.maxY - rect.midY) }
        let status = LockMetrics.status(in: frame), card = LockMetrics.card(in: frame)
        let backdrop = NSWorkspace.shared.desktopImageURL(for: screen).flatMap(NSImage.init(contentsOf:))
        let renderer = ImageRenderer(content: ZStack {
            LockStatus(values: values).frame(width: status.width, height: status.height).position(place(status))
            LockPlayer(values: values, send: { _ in }, shuffle: { _ in }).frame(width: card.width, height: card.height)
                .position(place(card))
        }
        .frame(width: frame.width, height: frame.height)
        .background {
            if let backdrop { Image(nsImage: backdrop).resizable().aspectRatio(contentMode: .fill) } else { Color.mtGround }
        }
        .clipped()
        .environment(\.colorScheme, .dark)
        .environment(\.lockRender, true))
        guard let image = renderer.cgImage else { return false }
        let rep = NSBitmapImageRep(cgImage: image)
        return (try? rep.representation(using: .png, properties: [:])?.write(to: url)) != nil
    }
}
