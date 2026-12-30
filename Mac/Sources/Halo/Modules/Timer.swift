import SwiftUI
import MacToolsKit

enum TimerState: Equatable {
    case idle
    case running(end: Date, total: TimeInterval)
    case paused(remaining: TimeInterval, total: TimeInterval)
    case finished
}

extension TimerState {
    func remaining(at now: Date = .now) -> TimeInterval {
        switch self {
        case .idle, .finished: 0
        case .running(let end, _): max(0, end.timeIntervalSince(now))
        case .paused(let remaining, _): remaining
        }
    }

    /// The share of the timer still to run, 0...1.
    func fraction(at now: Date = .now) -> Double {
        switch self {
        case .idle, .finished: 0
        case .running(_, let total), .paused(_, let total): total > 0 ? min(1, remaining(at: now) / total) : 0
        }
    }

    /// "4:59". Rounds to the nearest second: the views tick on whole seconds of remaining time.
    func clock(at now: Date = .now) -> String {
        let seconds = Int(remaining(at: now).rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

@MainActor @Observable
final class TimerModule: HaloModule, TimerStarter, TypingModule {
    let id = ModuleID.timer
    let title = "Timer"
    let symbol = "timer"
    let priority = 70
    static let presets = [1, 5, 10, 25]     // minutes

    private(set) var state: TimerState = .idle
    /// The custom-time field is open: only then does the page take the keyboard.
    var entering = false
    var wantsKeyboard: Bool { entering }
    let focus = FocusMonitor()
    /// The Focus last seen on, so the pill can still name it when it turns off.
    private(set) var lastFocus = (name: "Focus", symbol: "moon.fill")

    @ObservationIgnored private var halo: HaloContext?
    @ObservationIgnored private var completion: Task<Void, Never>?
    @ObservationIgnored private var wake: NSObjectProtocol?

    init() {}

    var signal: HaloSignal {
        switch state {
        case .idle: .none
        case .running, .paused: .ambient
        case .finished: .urgent
        }
    }

    func start(_ halo: HaloContext) {
        self.halo = halo
        restore()
        // Re-arming after a wake finishes at once if the end passed while asleep.
        wake = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Only a running timer re-arms: a finished one waking later must not ring again.
            MainActor.assumeIsolated { if case .running = self?.state { self?.arm() } }
        }
        focus.start { [weak self] new in self?.focusChanged(new) }
        remember(focus.state)
    }

    func stop() {
        completion?.cancel()
        focus.stop()
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
        wake = nil
    }

    // MARK: Actions

    func begin(minutes: Int) { startTimer(seconds: minutes * 60) }

    /// Seconds from what the owner typed: "7" or "7m" minutes, "90s", "1h", "1:30" (m:s), "1:05:00" (h:m:s),
    /// "2.5" minutes. nil if it doesn't read as a time or is outside 1 s...24 h.
    static func seconds(from text: String) -> Int? {
        let t = text.lowercased().filter { !$0.isWhitespace }
        var total: Double?
        if t.contains(":") {
            let parts = t.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
            if (2...3).contains(parts.count), !parts.contains(nil) {
                total = parts.reduce(0) { $0 * 60 + $1! }
            }
        } else if let unit = t.last, "smh".contains(unit), let n = Double(t.dropLast()) {
            total = n * (unit == "s" ? 1 : unit == "m" ? 60 : 3600)
        } else if let n = Double(t) {
            total = n * 60
        }
        guard let total, total.isFinite, total >= 1, total <= 86_400 else { return nil }
        return Int(total.rounded())
    }

    /// Also the iPhone's timer action. Replaces a running timer, like a preset chip does.
    func startTimer(seconds: Int) {
        let total = TimeInterval(max(seconds, 1))
        set(.running(end: Date.now.addingTimeInterval(total), total: total))
    }

    func pause() {
        guard case .running(_, let total) = state else { return }
        set(.paused(remaining: state.remaining(), total: total))
    }

    func resume() {
        guard case .paused(let remaining, let total) = state else { return }
        set(.running(end: Date.now.addingTimeInterval(remaining), total: total))
    }

    /// Cancel a timer, or dismiss a finished one.
    func reset() { set(.idle) }

    // MARK: State

    private func set(_ new: TimerState) {
        state = new
        persist()
        arm()
    }

    /// One sleep until the end, then the ring. The cancelled task and the state it was armed for are the stale-result token.
    private func arm() {
        completion?.cancel()
        completion = nil
        switch state {
        case .running(let end, _):
            let armed = state
            completion = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                guard !Task.isCancelled, let self, self.state == armed else { return }
                self.set(.finished)   // arms the ring below
            }
        case .finished:
            completion = Task { [weak self] in
                for _ in 0..<HaloMotion.timerRings {
                    guard !Task.isCancelled, self?.state == .finished else { return }
                    NSSound(named: "Glass")?.play()
                    try? await Task.sleep(for: HaloMotion.timerRingGap)
                }
            }
        case .idle, .paused:
            break
        }
    }

    private func persist() {
        let defaults = UserDefaults.standard
        for key in ["timerEnd", "timerTotal", "timerRemaining"] { defaults.removeObject(forKey: key) }
        switch state {
        case .running(let end, let total):
            defaults.set(end.timeIntervalSince1970, forKey: "timerEnd")
            defaults.set(total, forKey: "timerTotal")
        case .paused(let remaining, let total):
            defaults.set(remaining, forKey: "timerRemaining")
            defaults.set(total, forKey: "timerTotal")
        case .idle, .finished:
            break
        }
    }

    private func restore() {
        let defaults = UserDefaults.standard
        let total = defaults.double(forKey: "timerTotal")
        let end = defaults.double(forKey: "timerEnd")
        let remaining = defaults.double(forKey: "timerRemaining")
        guard total > 0 else { return }
        if end > 0 {
            state = .running(end: Date(timeIntervalSince1970: end), total: total)
        } else if remaining > 0 {
            state = .paused(remaining: remaining, total: total)
        }
        arm()
    }

    private func remember(_ focus: FocusState) {
        if case .on(let name, let symbol) = focus { lastFocus = (name, symbol) }
    }

    private func focusChanged(_ new: FocusState) {
        remember(new)
        halo?.notch.flash(id)
    }

    // MARK: Views

    func compactLeading(_ slot: PillSlot) -> AnyView { AnyView(TimerPill(module: self, slot: slot, leading: true)) }
    func compactTrailing(_ slot: PillSlot) -> AnyView { AnyView(TimerPill(module: self, slot: slot, leading: false)) }
    func expanded() -> AnyView { AnyView(TimerPage(module: self)) }

    func selfCheck() {
        let now = Date(timeIntervalSince1970: 1_000)
        let running = TimerState.running(end: now.addingTimeInterval(299), total: 300)
        precondition(running.remaining(at: now) == 299 && running.clock(at: now) == "4:59", "running timer maths")
        let past = TimerState.running(end: now.addingTimeInterval(-5), total: 60)
        precondition(past.remaining(at: now) == 0 && past.fraction(at: now) == 0 && past.clock(at: now) == "0:00",
                     "an end in the past has nothing left")
        let paused = TimerState.paused(remaining: 90, total: 300)
        precondition(paused.remaining(at: now) == 90 && paused.fraction(at: now) == 0.3 && paused.clock(at: now) == "1:30",
                     "paused timer maths")
        precondition(TimerState.idle.fraction(at: now) == 0 && TimerState.finished.remaining(at: now) == 0, "idle timer maths")
        let typed = ["7": 420, " 7 m": 420, "90s": 90, "1h": 3600, "1:30": 90, "1:05:00": 3900, "2.5": 150]
        for (text, want) in typed { precondition(Self.seconds(from: text) == want, "custom time \(text)") }
        for bad in ["", "abc", "0", "-5", "1:", "25h", "1:2:3:4"] { precondition(Self.seconds(from: bad) == nil, "bad time \(bad)") }

        let on = Data(#"{"data":[{"storeAssertionRecords":[{"assertionDetails":{"assertionDetailsModeIdentifier":"m"}}]}]}"#.utf8)
        let modes = Data(#"{"data":[{"modeConfigurations":{"m":{"mode":{"name":"Work","symbolImageName":"moon.fill"}}}}]}"#.utf8)
        precondition(FocusMonitor.parse(assertions: on, modes: modes) == .on(name: "Work", symbol: "moon.fill"), "focus on")
        precondition(FocusMonitor.parse(assertions: on, modes: nil) == .on(name: "Focus", symbol: "moon.fill"), "focus on, mode unknown")
        precondition(FocusMonitor.parse(assertions: Data(#"{"data":[{}]}"#.utf8), modes: modes) == .off, "focus off")
        precondition(FocusMonitor.parse(assertions: Data("x".utf8), modes: modes) == .unknown, "unreadable focus file")
    }
}

// The expanded ring's diameter. Geometry.swift has no token for it; hoist it there if another module wants one.
private let dialSize: CGFloat = 72

/// The countdown digits. Running: SwiftUI's own timer text, which counts without the view ticking.
private struct Countdown: View {
    let state: TimerState

    var body: some View {
        if case .running(let end, _) = state, end > .now {
            Text(timerInterval: Date.now...end, countsDown: true, showsHours: false)
        } else {
            Text(state.clock())
        }
    }
}

/// The remaining time as a ring. Running, it is one Core Animation stroke animation from now to the
/// end, drawn by the render server: no SwiftUI tick and no spring (a 1 s tick under the ring's 0.45 s
/// spring kept the whole notch window redrawing at the display rate). Paused, it is still.
private struct CountdownRing: NSViewRepresentable {
    let state: TimerState
    let lineWidth: CGFloat
    let tint: Color

    func makeNSView(context: Context) -> RingView { RingView() }

    func updateNSView(_ view: RingView, context: Context) {
        let setting = RingView.Setting(state: state, lineWidth: lineWidth,
                                       tint: tint.resolve(in: context.environment).cgColor,
                                       track: Color.mtRingTrack.resolve(in: context.environment).cgColor)
        if view.setting != setting { view.setting = setting }
    }

    final class RingView: NSView {
        struct Setting: Equatable {
            var state: TimerState, lineWidth: CGFloat, tint: CGColor, track: CGColor
        }

        var setting: Setting? { didSet { needsLayout = true } }
        private let track = CAShapeLayer(), fill = CAShapeLayer()
        private var wake: NSObjectProtocol?

        init() {
            super.init(frame: .zero)
            layer = CALayer()
            wantsLayer = true
            for ring in [track, fill] {
                ring.fillColor = nil
                ring.lineCap = .round
                layer?.addSublayer(ring)
            }
            // The animation runs on the media clock, which stops while the Mac sleeps: re-sync on wake.
            wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                     object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsLayout = true }
            }
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        deinit { if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) } }

        override func layout() {
            super.layout()
            guard let setting else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let inset = setting.lineWidth / 2
            // Clockwise from 12 o'clock in a flipped-free layer: start at the top, go right.
            let box = bounds.insetBy(dx: inset, dy: inset)
            let path = CGMutablePath()
            path.addArc(center: CGPoint(x: box.midX, y: box.midY), radius: min(box.width, box.height) / 2,
                        startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
            for ring in [track, fill] {
                ring.frame = bounds
                ring.path = path
                ring.lineWidth = setting.lineWidth
            }
            track.strokeColor = setting.track
            fill.strokeColor = setting.tint
            fill.removeAllAnimations()
            let now = Date.now
            fill.strokeEnd = setting.state.fraction(at: now)
            if case .running(let end, _) = setting.state, end > now {
                let drain = CABasicAnimation(keyPath: "strokeEnd")
                drain.fromValue = setting.state.fraction(at: now)
                drain.toValue = 0
                drain.duration = end.timeIntervalSince(now)
                drain.fillMode = .forwards
                drain.isRemovedOnCompletion = false
                // A ring moves well under a point a second: a low rate looks the same and costs less.
                drain.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 10)
                fill.add(drain, forKey: "drain")
            }
            CATransaction.commit()
        }
    }
}

private struct PillLabel: View {
    let symbol: String
    let name: String

    var body: some View {
        HStack(spacing: MT.Space.s4) {
            Image(systemName: symbol)
            Text(name)
        }
    }
}

/// Both collapsed slots. A flash is the finished alert if the timer is done, otherwise the Focus change that raised it.
private struct TimerPill: View {
    let module: TimerModule
    let slot: PillSlot
    let leading: Bool
    @Environment(\.haloMetrics) private var metrics

    var body: some View {
        let state = module.state
        if state == .finished {
            if leading { PillLabel(symbol: "bell.fill", name: "Timer") } else { Text("Done") }
        } else if slot == .flash {
            if leading {
                PillLabel(symbol: module.lastFocus.symbol, name: module.lastFocus.name)
            } else {
                Text(module.focus.state == .off ? "Off" : "On")
            }
        } else if leading {
            let side = metrics.wingSlot.height
            CountdownRing(state: state, lineWidth: MT.Space.s4 / 2, tint: .mtInk)
                .overlay {
                    if case .paused = state {
                        Image(systemName: "pause.fill").resizable().scaledToFit().frame(width: side / 3, height: side / 3)
                    }
                }
                .frame(width: side, height: side)
                .accessibilityLabel("Timer")
        } else {
            Countdown(state: state)
        }
    }
}

private struct TimerPage: View {
    let module: TimerModule
    @Environment(\.haloMetrics) private var metrics
    @State private var custom = ""
    @SwiftUI.FocusState private var fieldFocused: Bool   // qualified: Halo has its own FocusState (Focus mode)

    var body: some View {
        HStack(spacing: 0) {
            Group {
                switch module.state {
                case .idle: presets
                case .running, .paused: countdown
                case .finished:
                    HaloEmptyState("bell.fill", "Time Is Up", actionTitle: "Dismiss", action: { module.reset() })
                }
            }
            .padding(.trailing, MT.Space.s8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Color.mtHairline.frame(width: HaloMetrics.strokeWidth * 2).padding(.vertical, MT.Space.s12)

            FocusCard(focus: module.focus).frame(width: metrics.content.width / 3)
        }
        .animation(HaloMotion.nudge, value: module.state)
        .animation(HaloMotion.nudge, value: module.entering)
        .onAppear { module.focus.refresh() }
        .onDisappear { module.entering = false; custom = "" }
    }

    private var presets: some View {
        VStack(spacing: MT.Space.s10) {
            Text("Quick Timer")
                .font(HaloType.label).textCase(.uppercase).tracking(HaloType.labelTracking)
                .foregroundStyle(Color.mtInkMuted)
            if module.entering {
                customField
            } else {
                // One row where it fits; two on the narrower notchless layout.
                ViewThatFits {
                    HStack(spacing: MT.Space.s4) { chips(TimerModule.presets[...]); customChip }
                    VStack(spacing: MT.Space.s6) {
                        HStack(spacing: MT.Space.s6) { chips(TimerModule.presets.prefix(2)) }
                        HStack(spacing: MT.Space.s6) { chips(TimerModule.presets.suffix(2)); customChip }
                    }
                }
            }
        }
    }

    private var customChip: some View {
        HaloChip("Custom", symbol: "pencil") { module.entering = true }
    }

    /// Return starts it, Escape goes back to the chips.
    private var customField: some View {
        let seconds = TimerModule.seconds(from: custom)
        return HStack(spacing: MT.Space.s6) {
            TextField("7, 1:30 or 90s", text: $custom)
                .textFieldStyle(.plain)
                .font(HaloType.caption).foregroundStyle(Color.mtInk)
                .multilineTextAlignment(.center)
                .frame(width: dialSize * 1.4)
                .padding(.horizontal, MT.Space.s10).padding(.vertical, MT.Space.s4)
                .background(Capsule().fill(Color.mtFillInset))
                .focused($fieldFocused)
                .onSubmit(start)
                .onKeyPress(.escape) { module.entering = false; custom = ""; return .handled }
                .onAppear { DispatchQueue.main.async { fieldFocused = true } }   // after the panel turns key
            HaloIconButton("play.fill", label: "Start Timer") { start() }
                .disabled(seconds == nil).opacity(seconds == nil ? 0.4 : 1)
        }
    }

    private func start() {
        guard let seconds = TimerModule.seconds(from: custom) else { NSSound.beep(); return }
        module.entering = false
        custom = ""
        module.startTimer(seconds: seconds)
    }

    private func chips(_ minutes: ArraySlice<Int>) -> some View {
        ForEach(minutes, id: \.self) { minutes in
            HaloChip("\(minutes) Min") { module.begin(minutes: minutes) }
        }
    }

    private var countdown: some View {
        let state = module.state
        let paused = if case .paused = state { true } else { false }
        let ink = paused ? Color.mtInkMuted : Color.mtInk
        return HStack(spacing: MT.Space.s12) {
            CountdownRing(state: state, lineWidth: MT.Space.s4, tint: ink)
                .overlay {
                    Countdown(state: state)
                        .font(HaloType.display).foregroundStyle(ink)
                        .lineLimit(1).minimumScaleFactor(0.4)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, MT.Space.s10)
                }
                .frame(width: dialSize, height: dialSize)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Time Remaining")

            HaloIconButton(paused ? "play.fill" : "pause.fill", label: paused ? "Resume" : "Pause", size: .large) {
                if paused { module.resume() } else { module.pause() }
            }
            HaloIconButton("xmark", label: "Cancel Timer") { module.reset() }
        }
    }
}

private struct FocusCard: View {
    let focus: FocusMonitor

    var body: some View {
        switch focus.state {
        case .on(let name, let symbol): card(symbol, name, ink: .mtInk)
        case .off: card("moon", "Focus Off", ink: .mtInkMuted)
        case .unknown:
            HaloEmptyState("lock", "Focus Unknown", actionTitle: "Grant Access", action: {
                // Full Disk Access has no system prompt; the owner switches it on by hand.
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                    NSWorkspace.shared.open(url)
                }
            })
        }
    }

    private func card(_ symbol: String, _ name: String, ink: Color) -> some View {
        VStack(spacing: MT.Space.s6) {
            Image(systemName: symbol).font(HaloType.glyphLarge)
            Text(name).font(HaloType.title).lineLimit(2).multilineTextAlignment(.center)
            Text("Focus")
                .font(HaloType.label).textCase(.uppercase).tracking(HaloType.labelTracking)
                .foregroundStyle(Color.mtInkMuted)
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
