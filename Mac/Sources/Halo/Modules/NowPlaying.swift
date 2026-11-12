import SwiftUI
import AppKit
import MacToolsKit

@MainActor @Observable
final class NowPlayingModule: HaloModule {
    let id = ModuleID.nowPlaying
    let title = "Now Playing"
    let symbol = "music.note"
    let priority = 50
    // Observed on purpose: the shell first reads `signal` before start(), when media is not yet
    // reachable, and setting this is what tells it to read again.
    private var halo: HaloContext?

    init() {}

    var signal: HaloSignal { halo?.media.track?.playing == true ? .ambient : .none }

    func start(_ halo: HaloContext) { self.halo = halo }

    func compactLeading(_ slot: PillSlot) -> AnyView {
        guard let media = halo?.media else { return AnyView(EmptyView()) }
        return AnyView(WingDisc(media: media))
    }

    func compactTrailing(_ slot: PillSlot) -> AnyView {
        guard let media = halo?.media else { return AnyView(EmptyView()) }
        return AnyView(WingWave(media: media))
    }

    func expanded() -> AnyView {
        guard let media = halo?.media else { return AnyView(EmptyView()) }
        return AnyView(Player(media: media))
    }

    func selfCheck() {
        Media.selfCheck()
        precondition(clock(42) == "0:42" && clock(192.9) == "3:12" && clock(3723) == "1:02:03" && clock(-1) == "0:00")
        // 48 pt of overflow: rest, travel out, rest at the far end, travel back.
        let hold = Dims.marqueeHold, travel = 48 / Dims.marqueeSpeed
        precondition(Marquee.offset(48, 0) == 0 && Marquee.offset(48, hold + travel / 2) == 24)
        precondition(Marquee.offset(48, hold + travel + hold / 2) == 48)
        precondition(Marquee.offset(48, 2 * hold + 1.5 * travel) == 24)
        for bar in 0..<Dims.bars {
            let level = Waveform.level(bar, 12345.6)
            precondition(level >= 0 && level <= 1, "waveform levels stay inside the bar")
        }
    }
}

/// The sizes and rhythms spec 3.6 gives that Kit, HaloType and HaloMetrics lack. Private so files
/// written side by side cannot collide; the integrator may hoist them into Geometry.swift.
private enum Dims {
    static let artwork: CGFloat = 64
    static let appIcon: CGFloat = 20
    static let glowOpacity = 0.5
    static let ringLine: CGFloat = 2
    static let scrubHit: CGFloat = 16
    static let scrubTick = 0.5              // seconds between position updates
    static let scrubStep = 10.0             // seconds per accessibility increment
    static let bars = 5
    static let barWidth: CGFloat = 3
    static let barGap: CGFloat = 2
    static let barRest: CGFloat = 3
    static let barFull: CGFloat = 16
    static let waveTick = 1.0 / 12
    static let marqueeSpeed = 24.0          // points a second
    static let marqueeHold = 2.0            // seconds resting at each end
    static let marqueeTick = 1.0 / 30
}

private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

private func clock(_ seconds: Double) -> String {
    let total = Int(max(seconds, 0))
    let minutes = total / 60 % 60, rest = total % 60
    return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, minutes, rest)
                         : String(format: "%d:%02d", minutes, rest)
}

private func appIcon(_ bundleID: String) -> NSImage? {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
}

// MARK: Waveform

/// Five bars that move while something plays. Decorative, not an FFT: real levels need an audio
/// tap and a permission. `levels` (0...1 per bar) is the seam for them.
/// The motion is a Core Animation loop run by the render server, not a SwiftUI tick: any SwiftUI
/// update re-lays out the whole notch window, which at 12 a second cost ~8% CPU while music played.
struct Waveform: View {
    private let playing: Bool
    private let tint: Color
    private let levels: [CGFloat]?
    private let full: CGFloat
    private let eased: Bool

    /// `eased: false` steps 12 frames a second (the wing); `true` glides between them.
    init(playing: Bool, tint: Color, levels: [CGFloat]? = nil, height: CGFloat? = nil, eased: Bool = true) {
        self.eased = eased
        self.playing = playing
        self.tint = tint
        self.levels = levels
        self.full = max(height ?? Dims.barFull, Dims.barRest)
    }

    var body: some View {
        WaveBars(moving: playing && !reduceMotion, tint: tint, levels: levels, full: full, eased: eased)
            .frame(width: CGFloat(Dims.bars) * Dims.barWidth + CGFloat(Dims.bars - 1) * Dims.barGap, height: full)
            .accessibilityHidden(true)
    }

    /// Two sines with a per-bar phase: irregular enough to read as music, always inside 0...1.
    static func level(_ bar: Int, _ time: Double) -> CGFloat {
        let phase = Double(bar)
        return CGFloat(0.5 + 0.3 * sin(time * 7.3 + phase * 1.7) + 0.2 * sin(time * 11.9 + phase * 2.9))
    }
}

/// The bars as layers. Settings only change on play/pause, tint or size, so SwiftUI stays idle while they move.
private struct WaveBars: NSViewRepresentable {
    let moving: Bool
    let tint: Color
    let levels: [CGFloat]?
    let full: CGFloat
    let eased: Bool

    func makeNSView(context: Context) -> BarsView { BarsView() }

    func updateNSView(_ view: BarsView, context: Context) {
        let setting = BarsView.Setting(moving: moving, colour: tint.resolve(in: context.environment).cgColor,
                                       levels: levels, full: full, eased: eased)
        if view.setting != setting { view.setting = setting }
    }

    final class BarsView: NSView {
        struct Setting: Equatable {
            var moving: Bool, colour: CGColor, levels: [CGFloat]?, full: CGFloat, eased: Bool
        }

        /// One loop of the sines, long enough that the repeat is never noticed.
        private static let loop = 30.0
        private let bars = (0..<Dims.bars).map { _ in CALayer() }
        var setting: Setting? { didSet { needsLayout = true } }

        init() {
            super.init(frame: .zero)
            layer = CALayer()       // layer-hosting: the bars are ours, AppKit leaves them alone
            wantsLayer = true
            bars.forEach { $0.cornerRadius = Dims.barWidth / 2; layer?.addSublayer($0) }
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            guard let setting else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (bar, shape) in bars.enumerated() {
                let level = setting.levels.map { bar < $0.count ? min(max($0[bar], 0), 1) : 0 }
                let height = setting.moving ? level.map { Dims.barRest + $0 * (setting.full - Dims.barRest) } : Dims.barRest
                shape.backgroundColor = setting.colour
                shape.bounds = CGRect(x: 0, y: 0, width: Dims.barWidth, height: height ?? Dims.barRest)
                shape.position = CGPoint(x: CGFloat(bar) * (Dims.barWidth + Dims.barGap) + Dims.barWidth / 2, y: bounds.midY)
                shape.removeAllAnimations()
                if setting.moving && level == nil { shape.add(Self.motion(bar, setting), forKey: "wave") }
            }
            CATransaction.commit()
        }

        /// The same heights the 12-a-second tick drew, as keyframes on the shared clock.
        private static func motion(_ bar: Int, _ setting: Setting) -> CAAnimation {
            let steps = Int(loop / Dims.waveTick)
            var heights = (0..<steps).map { step in
                Dims.barRest + Waveform.level(bar, Double(step) * Dims.waveTick) * (setting.full - Dims.barRest)
            }
            heights.append(heights[0])      // close the loop
            let motion = CAKeyframeAnimation(keyPath: "bounds.size.height")
            motion.values = heights
            motion.duration = loop
            motion.repeatCount = .infinity
            motion.calculationMode = setting.eased ? .cubic : .discrete
            if !setting.eased { motion.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 12, preferred: 12) }
            return motion
        }
    }
}

// MARK: Compact

/// Left wing: the artwork disc inside its progress ring.
private struct WingDisc: View {
    let media: Media
    @Environment(\.haloMetrics) private var metrics

    var body: some View {
        if let track = media.track {
            let side = metrics.wingSlot.height      // the flash slot is the same height
            TimelineView(.animation(minimumInterval: Dims.scrubTick, paused: !track.playing)) { context in
                ZStack {
                    HaloRing(progress: track.duration.map { track.position(at: context.date) / $0 } ?? 0,
                             lineWidth: Dims.ringLine, tint: media.tint ?? .mtInk)
                        // The ring's 0.45 s spring outlasts the 0.5 s tick, so it would redraw the
                        // window at the display rate for as long as music plays. A tick moves it < 1 pt.
                        .transaction { $0.disablesAnimations = true }
                    Cover(media: media, bundleID: track.bundleID)
                        .frame(width: side - 2 * Dims.ringLine, height: side - 2 * Dims.ringLine)
                        .clipShape(Circle())
                }
                .frame(width: side, height: side)
            }
            .accessibilityLabel(track.title)
        }
    }
}

/// Right wing: the waveform, shrunk to the slot on a notchless screen.
private struct WingWave: View {
    let media: Media
    @Environment(\.haloMetrics) private var metrics

    var body: some View {
        Waveform(playing: media.track?.playing == true, tint: media.tint ?? .mtInk,
                 height: min(Dims.barFull, metrics.wingSlot.height), eased: false)
    }
}

/// The artwork, else the source app's icon, else a note. Fills its frame; the caller clips it.
private struct Cover: View {
    let media: Media
    let bundleID: String

    var body: some View {
        ZStack {
            Color.mtFillInset
            if let artwork = media.artwork {
                Image(nsImage: artwork).resizable().aspectRatio(contentMode: .fill)
                    .id(ObjectIdentifier(artwork))
                    .transition(.opacity)
            } else if let icon = appIcon(bundleID) {
                Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "music.note").font(HaloType.glyphSmall).foregroundStyle(Color.mtInkMuted)
            }
        }
        .animation(MT.Motion.allowed(MT.Motion.value), value: media.artwork)
    }
}

// MARK: Expanded

private struct Player: View {
    let media: Media

    var body: some View {
        switch media.state {
        case .starting:
            Color.clear
        case .idle:
            HaloEmptyState("music.note", "Nothing Playing")
        case .unavailable:
            HaloEmptyState("music.note.slash", "Now Playing Unavailable", detail: "macOS did not report playback.")
        case .active(let track):
            Deck(media: media, track: track)
        }
    }
}

private struct Deck: View {
    let media: Media
    let track: Track

    var body: some View {
        let tint = media.tint ?? .mtInk
        let card = RoundedRectangle(cornerRadius: MT.Radius.card, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: MT.Space.s12) {
                Cover(media: media, bundleID: track.bundleID)
                    .frame(width: Dims.artwork, height: Dims.artwork)
                    .clipShape(card)
                    .background {
                        if let glow = media.tint {
                            card.fill(glow).blur(radius: MT.Space.s18).opacity(Dims.glowOpacity)
                        }
                    }
                VStack(alignment: .leading, spacing: MT.Space.s4) {
                    Marquee(text: track.title, font: HaloType.title, colour: .mtInk)
                    if let byline {
                        Marquee(text: byline, font: HaloType.body, colour: .mtInkMuted)
                    }
                }
                .id(track.key)
                .transition(.opacity)
                VStack(spacing: 0) {
                    Waveform(playing: track.playing, tint: tint)
                    Spacer(minLength: 0)
                    SourceButton(media: media, bundleID: track.bundleID)
                }
            }
            .frame(height: Dims.artwork)
            .animation(MT.Motion.allowed(MT.Motion.value), value: track.key)

            Group {
                if let duration = track.duration {
                    Scrubber(media: media, track: track, duration: duration, tint: tint)
                } else {
                    Color.clear
                }
            }
            .frame(height: Dims.scrubHit)
            .padding(.top, MT.Space.s10)

            controls(tint).padding(.top, MT.Space.s6)
        }
        .animation(MT.Motion.allowed(MT.Motion.value), value: media.tint)
    }

    private var byline: String? {
        let parts = [track.artist, track.album].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func controls(_ tint: Color) -> some View {
        ZStack {
            // Only Music and Spotify report their modes (Media.modes); browsers get no buttons.
            if let modes = media.modes {
                HStack {
                    mode("shuffle", modes.shuffle ? "Shuffle Is On" : "Shuffle", on: modes.shuffle, tint) {
                        media.setShuffle(!modes.shuffle)
                    }
                    Spacer()
                    mode(modes.repeating == .one ? "repeat.1" : "repeat",
                         modes.repeating == .off ? "Repeat" : "Repeat Is On", on: modes.repeating != .off, tint) {
                        media.cycleRepeat()
                    }
                }
            }
            HStack(spacing: MT.Space.s18) {
                HaloIconButton("backward.fill", label: "Previous") { media.send(.previous) }
                HaloIconButton(track.playing ? "pause.fill" : "play.fill", label: track.playing ? "Pause" : "Play",
                               size: .large) { media.send(.toggle) }
                    .contentTransition(.symbolEffect(.replace))
                HaloIconButton("forward.fill", label: "Next") { media.send(.next) }
            }
        }
        .frame(height: HaloMetrics.hitLarge)
        .animation(HaloMotion.nudge, value: track.playing)
        .animation(HaloMotion.nudge, value: media.modes)
    }

    /// Shuffle or repeat; "on" shows the same dot the tabs use, in the artwork tint.
    private func mode(_ symbol: String, _ label: String, on: Bool, _ tint: Color,
                      action: @escaping () -> Void) -> some View {
        HaloIconButton(symbol, label: label, size: .small, action: action)
            .overlay(alignment: .bottom) {
                if on { Circle().fill(tint).frame(width: MT.Space.s4, height: MT.Space.s4) }
            }
    }
}

/// The source app's icon; a click brings the player forward.
private struct SourceButton: View {
    let media: Media
    let bundleID: String
    @State private var hover = false

    var body: some View {
        if let icon = appIcon(bundleID) {
            Button { media.openSourceApp() } label: {
                Image(nsImage: icon).resizable()
                    .frame(width: Dims.appIcon, height: Dims.appIcon)
                    .frame(width: HaloMetrics.hitRegular, height: HaloMetrics.hitRegular)
                    .background(Circle().fill(hover ? Color.mtFillHover : .clear))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .animation(MT.Motion.allowed(MT.Motion.quick), value: hover)
            .help("Open Player")
            .accessibilityLabel("Open Player")
        }
    }
}

private struct Scrubber: View {
    let media: Media
    let track: Track
    let duration: Double
    let tint: Color
    @State private var drag: Double?        // seconds, while the pointer holds the bar

    var body: some View {
        TimelineView(.animation(minimumInterval: Dims.scrubTick, paused: !track.playing || drag != nil)) { context in
            let position = drag ?? track.position(at: context.date)
            let fraction = CGFloat(min(max(position / duration, 0), 1))
            HStack(spacing: MT.Space.s8) {
                time(position, .leading)
                // One seek on release: each seek launches a process.
                HaloLevelBar(Double(fraction), tint: tint,
                             set: { drag = $0 * duration },
                             done: {
                                 if let drag { media.send(.seek(drag)) }
                                 drag = nil
                             })
                time(duration, .trailing)
            }
            .accessibilityElement()
            .accessibilityLabel("Position")
            .accessibilityValue("\(clock(position)) of \(clock(duration))")
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? Dims.scrubStep : -Dims.scrubStep
                media.send(.seek(min(max(track.position() + step, 0), duration)))
            }
        }
    }

    private func time(_ seconds: Double, _ alignment: Alignment) -> some View {
        Text(clock(seconds)).font(HaloType.micro).foregroundStyle(Color.mtInkMuted)
            .frame(minWidth: MT.Space.s26, alignment: alignment)
    }
}

/// One line of text. When it does not fit it drifts to its end and back, resting at each end,
/// with the cut edge faded. Under Reduce Motion it truncates instead.
private struct Marquee: View {
    let text: String
    let font: Font
    let colour: Color
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var began = Date.now

    var body: some View {
        let overflow = textWidth - boxWidth
        let scrolls = boxWidth > 0 && overflow > 1 && !reduceMotion
        // The truncating line sets the layout; the moving copy only draws over it.
        line.truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .opacity(scrolls ? 0 : 1)
            .overlay(alignment: .leading) {
                if scrolls {
                    TimelineView(.animation(minimumInterval: Dims.marqueeTick)) { context in
                        let shift = Self.offset(overflow, context.date.timeIntervalSince(began))
                        let fade = min(MT.Space.s12 / boxWidth, 0.5)
                        line.fixedSize().offset(x: -shift)
                            .frame(width: boxWidth, alignment: .leading)
                            .mask(LinearGradient(stops: [
                                .init(color: .black.opacity(Double(1 - min(shift / MT.Space.s12, 1))), location: 0),
                                .init(color: .black, location: fade),
                                .init(color: .black, location: 1 - fade),
                                .init(color: .black.opacity(Double(1 - min((overflow - shift) / MT.Space.s12, 1))), location: 1),
                            ], startPoint: .leading, endPoint: .trailing))
                    }
                    .accessibilityHidden(true)
                }
            }
            .background {
                line.fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
    }

    private var line: some View {
        Text(text).font(font).foregroundStyle(colour).lineLimit(1)
    }

    /// How far the text has moved left, `elapsed` seconds in: hold, out, hold, back.
    static func offset(_ overflow: CGFloat, _ elapsed: Double) -> CGFloat {
        let travel = Double(overflow) / Dims.marqueeSpeed
        let time = elapsed.truncatingRemainder(dividingBy: 2 * (Dims.marqueeHold + travel))
        let out = min(max(time - Dims.marqueeHold, 0), travel)
        let back = min(max(time - 2 * Dims.marqueeHold - travel, 0), travel)
        return CGFloat((out - back) * Dims.marqueeSpeed)
    }
}
