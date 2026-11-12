import SwiftUI
import AppKit
import MacToolsKit

/// Where the notch is, in points.
struct NotchGeometry: Equatable {
    let screenFrame: CGRect
    let hasNotch: Bool
    let notch: CGSize            // W x H; W == 0 when notchless
    let topOffset: CGFloat
    /// A drawn notch on a screen without one (an external display): it hides in fullscreen.
    let fake: Bool
    let display: CGDirectDisplayID
    var centreX: CGFloat { screenFrame.midX }   // the notch is centred; aux origins are not trusted

    init(screen: NSScreen) {
        screenFrame = screen.frame
        display = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        hasNotch = true
        topOffset = 0
        if Self.notched(screen), let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            notch = CGSize(width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
            fake = false
        } else {
            // A notch drawn at the top centre, as tall as the menu bar (which may auto-hide: then its usual height).
            var menuBar = screen.frame.maxY - screen.visibleFrame.maxY
            if menuBar < 10 { menuBar = NSStatusBar.system.thickness }
            notch = CGSize(width: HaloMetrics.fakeNotchWidth, height: menuBar)
            fake = true
        }
    }

    /// Every usable screen, the built-in notched one first.
    @MainActor static func all() -> [NotchGeometry] {
        NSScreen.screens.filter { $0.frame.height >= HaloMetrics.minScreenHeight }
            .sorted { notched($0) && !notched($1) }
            .map(NotchGeometry.init(screen:))
    }

    private static func notched(_ screen: NSScreen) -> Bool {
        screen.safeAreaInsets.top > 0 && screen.auxiliaryTopLeftArea != nil && screen.auxiliaryTopRightArea != nil
    }

    /// An app is fullscreen on this display. A fullscreen window covers the whole screen, menu bar
    /// strip included, which a zoomed window never does. The notched display keeps the active-space
    /// flag: there a fullscreen window sits below the notch, exactly where a zoomed one does.
    @MainActor func isFullscreen(activeSpaceFullscreen: Bool) -> Bool {
        guard fake else { return activeSpaceFullscreen }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let cg = CGRect(x: screenFrame.minX, y: mainHeight - screenFrame.maxY, width: screenFrame.width, height: screenFrame.height)
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
            return rect == cg
        }
    }
}

/// The lock screen layer: a status line just under the system clock, and the Now Playing card in the lower middle,
/// above the user picture, name and password field (they sit below ~78%). Fractions are of the screen height from the
/// top, measured against the macOS 27 lock screen on the 1728 x 1117 built-in display (clock baseline ~22-24%).
enum LockMetrics {
    static let statusTop: CGFloat = 0.25
    static let statusHeight: CGFloat = 32
    static let playerCentre: CGFloat = 0.65
    static let player = CGSize(width: 360, height: 196)
    static let artwork: CGFloat = 56
    static let progress: CGFloat = 3
    /// Black under the glass: above the lock screen the glass may have no backdrop to sample (no blur seams).
    static let tint: Double = 0.12
    static let glow: Double = 0.5
    /// The status line's shadow, so white text reads on any wallpaper.
    static let shadowRadius: CGFloat = 3

    static func status(in screen: CGRect) -> CGRect {
        CGRect(x: screen.minX, y: screen.maxY - screen.height * statusTop - statusHeight, width: screen.width, height: statusHeight)
    }

    static func card(in screen: CGRect) -> CGRect {
        CGRect(x: screen.midX - player.width / 2, y: screen.maxY - screen.height * playerCentre - player.height / 2,
               width: player.width, height: player.height)
    }
}

struct ShapeSpec: Equatable {
    var size: CGSize
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var opacity: Double          // 0 only for idle on a notchless screen and for hidden
    var openness: Double         // 0 collapsed, 1 expanded or dropTarget: drives stroke and shadow
}

/// Every size derived from the notch. The only geometry numbers Kit lacks live here.
struct HaloMetrics: Equatable {
    let hasNotch: Bool
    let notch: CGSize
    let topOffset: CGFloat

    init(_ geometry: NotchGeometry) {
        self.init(hasNotch: geometry.hasNotch, notch: geometry.notch, topOffset: geometry.topOffset)
    }

    private init(hasNotch: Bool, notch: CGSize, topOffset: CGFloat) {
        self.hasNotch = hasNotch
        self.notch = notch
        self.topOffset = topOffset
    }

    /// The 185 x 32 notch of a 16" MacBook Pro: previews and the environment default.
    static let fallback = HaloMetrics(hasNotch: true, notch: CGSize(width: 185, height: 32), topOffset: 0)

    static let tab: CGFloat = 24
    static let stripMin: CGFloat = 28
    static let body: CGFloat = 150
    static let minOpenWidth: CGFloat = 360
    static let minScreenHeight: CGFloat = 400
    /// The drawn notch on an external display: the built-in one's width on a 16" MacBook Pro.
    static let fakeNotchWidth: CGFloat = 185
    static let contentRestScale: CGFloat = 0.94
    static let shadowOpacity: Double = 0.35
    static let strokeWidth: CGFloat = 0.5
    /// How far around the idle notch a file drag opens the drop target: sideways, downward.
    static let dragGuard = CGSize(width: 120, height: 60)
    /// Hit sizes of HaloIconButton: small is `tab`.
    static let hitRegular: CGFloat = 28
    static let hitLarge: CGFloat = 36
    /// How far two fingers travel sideways on the notch to skip a track.
    static let swipeSkip: CGFloat = 50
    /// The bar of HaloLevelBar (HUD, per-app volume).
    static let levelBar: CGFloat = 4
    /// The level bar's knob, and its size while dragged; how far a press moves before it counts as a drag.
    static let knob: CGFloat = 10
    static let knobDrag: CGFloat = 13
    static let dragStart: CGFloat = 2
    /// The Controls page's setting switch.
    static let switchWidth: CGFloat = 30

    var wing: CGFloat { notch.height + MT.Space.s18 }
    /// Beside the notch in the flash pill.
    var sideStrip: CGFloat { 3 * Self.tab + 2 * MT.Space.s4 + 2 * MT.Space.s12 }
    /// Beside the notch when open: room for `tabsPerSide` tabs (seven tabs: four left, three right).
    var tabStrip: CGFloat { Self.tabsPerSide * Self.tab + (Self.tabsPerSide - 1) * MT.Space.s4 + 2 * MT.Space.s12 }
    static let tabsPerSide: CGFloat = 4
    var wingSlot: CGSize { CGSize(width: wing - MT.Space.s8 - MT.Space.s6, height: notch.height - 2 * MT.Space.s4) }
    var flashSlot: CGSize { CGSize(width: sideStrip - MT.Space.s12 - MT.Space.s8, height: notch.height - 2 * MT.Space.s4) }
    var stripHeight: CGFloat { max(notch.height, Self.stripMin) }
    var expanded: CGSize {
        CGSize(width: max(notch.width + 2 * tabStrip, Self.minOpenWidth), height: stripHeight + Self.body)
    }
    var content: CGSize {
        CGSize(width: expanded.width - 2 * MT.Space.s18, height: Self.body - MT.Space.s6 - MT.Space.s12)
    }
    /// The window: room for the ears at the sides and the shadow at the sides and bottom.
    /// The shadow is pushed down by s8, so it needs twice the room below that it needs beside.
    var container: CGSize {
        CGSize(width: expanded.width + 2 * MT.Radius.card + 2 * MT.Space.s26,
               height: topOffset + expanded.height + 2 * MT.Space.s26)
    }

    /// The row under the closed notch that holds the current lyric line.
    static let captionRow: CGFloat = 20
    /// The card under an agent alert's notch row: project and state, two lines of summary, chips.
    static let alertBody: CGFloat = 84
    /// The agent mark's disc behind its glyph, as an opacity of the agent's colour.
    static let markFill: Double = 0.18

    /// `caption`: a line is showing under the resting wings (activity, and the peek over it).
    nonisolated func shape(for state: NotchState, resting: NotchState, caption: Bool = false) -> ShapeSpec {
        var spec = shape(for: state, resting: resting)
        let resting: Bool = switch state {
        case .activity: true
        case .peek: if case .activity = resting { true } else { false }
        default: false
        }
        if caption, resting, hasNotch {
            spec.size.height += Self.captionRow
            spec.bottomRadius = MT.Radius.card
        }
        return spec
    }

    nonisolated func shape(for state: NotchState, resting: NotchState) -> ShapeSpec {
        // A notchless capsule is fully round whatever the state asks for.
        func pill(_ width: CGFloat, _ height: CGFloat, top: CGFloat, bottom: CGFloat, opacity: Double = 1) -> ShapeSpec {
            ShapeSpec(size: CGSize(width: width, height: height),
                      topRadius: hasNotch ? top : height / 2, bottomRadius: hasNotch ? bottom : height / 2,
                      opacity: opacity, openness: 0)
        }
        switch state {
        case .hidden:
            var spec = shape(for: .idle, resting: .idle)
            spec.opacity = 0
            return spec
        case .idle:
            return pill(hasNotch ? notch.width : 2 * wing, notch.height, top: 0, bottom: MT.Radius.row,
                        opacity: hasNotch ? 1 : 0)
        case .activity:
            return pill(notch.width + 2 * wing, notch.height, top: MT.Radius.control, bottom: MT.Radius.row)
        case .flash(.agents), .flash(.tars):
            // An agent alert or Tars: the pill grows a card under the notch row (Dynamic Island style).
            return pill(notch.width + 2 * sideStrip, notch.height + Self.alertBody, top: MT.Radius.control, bottom: MT.Radius.section)
        case .flash:
            return pill(notch.width + 2 * sideStrip, notch.height, top: MT.Radius.control, bottom: MT.Radius.card)
        case .peek:
            var base = NotchState.idle
            if case .activity = resting { base = resting }
            let size = shape(for: base, resting: base).size
            return pill(size.width + MT.Space.s12, size.height + MT.Space.s6, top: MT.Radius.control, bottom: MT.Radius.card)
        case .expanded, .dropTarget:
            return ShapeSpec(size: expanded, topRadius: hasNotch ? MT.Radius.card : MT.Radius.section,
                             bottomRadius: MT.Radius.section, opacity: 1, openness: 1)
        }
    }

    static func selfCheck() {
        let n = fallback
        func size(_ m: HaloMetrics, _ s: NotchState, _ r: NotchState = .idle) -> CGSize { m.shape(for: s, resting: r).size }
        precondition(n.wing == 50 && n.sideStrip == 104)
        precondition(size(n, .idle) == CGSize(width: 185, height: 32))
        precondition(size(n, .activity(.timer)) == CGSize(width: 285, height: 32))
        precondition(size(n, .peek) == CGSize(width: 197, height: 38))
        precondition(size(n, .peek, .activity(.timer)) == CGSize(width: 297, height: 38))
        precondition(size(n, .flash(.timer)) == CGSize(width: 393, height: 32))
        precondition(size(n, .flash(.agents)) == CGSize(width: 393, height: 116), "an agent alert drops a card under the pill")
        precondition(size(n, .flash(.tars)) == size(n, .flash(.agents)), "Tars uses the same card")
        precondition(n.tabStrip == 132)
        precondition(size(n, .expanded(.tray)) == CGSize(width: 449, height: 182) && size(n, .dropTarget) == n.expanded)
        precondition(n.content == CGSize(width: 413, height: 132))
        precondition(n.wingSlot == CGSize(width: 36, height: 24) && n.flashSlot == CGSize(width: 84, height: 24))
        precondition(n.container == CGSize(width: 529, height: 234))
        precondition(n.shape(for: .idle, resting: .idle).opacity == 1 && n.shape(for: .hidden, resting: .idle).opacity == 0)
        precondition(n.shape(for: .idle, resting: .idle).topRadius == 0)
        precondition(n.shape(for: .activity(.nowPlaying), resting: .idle, caption: true).size == CGSize(width: 285, height: 52))
        precondition(n.shape(for: .flash(.hud), resting: .idle, caption: true).size == size(n, .flash(.hud)), "a caption only rides the wings")

        let bare = HaloMetrics(hasNotch: false, notch: CGSize(width: 0, height: 20), topOffset: MT.Space.s4 / 2)
        precondition(size(bare, .idle) == CGSize(width: 76, height: 20) && bare.shape(for: .idle, resting: .idle).opacity == 0)
        precondition(bare.shape(for: .activity(.timer), resting: .idle) ==
                     ShapeSpec(size: CGSize(width: 76, height: 20), topRadius: 10, bottomRadius: 10, opacity: 1, openness: 0))
        precondition(size(bare, .peek) == CGSize(width: 88, height: 26))
        precondition(size(bare, .flash(.timer)) == CGSize(width: 208, height: 20))
        precondition(size(bare, .expanded(.tray)) == CGSize(width: 360, height: 178))   // the strip holds 2 x tabsPerSide
        precondition(bare.content == CGSize(width: 324, height: 132) && bare.wingSlot == CGSize(width: 24, height: 12))
        precondition(bare.container == CGSize(width: 440, height: 232))
    }
}

/// The notch outline. Centred on the rect, hung from its top; only the four numbers animate.
struct NotchShape: Shape {
    var width: CGFloat, height: CGFloat, topRadius: CGFloat, bottomRadius: CGFloat
    var concave: Bool
    var topOffset: CGFloat

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(width, height), AnimatablePair(topRadius, bottomRadius)) }
        set {
            width = newValue.first.first
            height = newValue.first.second
            topRadius = newValue.second.first
            bottomRadius = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        // Springs may overshoot; the clamp keeps a radius from ever denting a corner.
        let w = max(width, 0), h = max(height, 0)
        let b = max(min(bottomRadius, h / 2, w / 4), 0), t = max(min(topRadius, h / 2), 0)
        let body = CGRect(x: rect.midX - w / 2, y: rect.minY + topOffset, width: w, height: h)
        guard concave else { return Path(roundedRect: body, cornerRadius: b, style: .continuous) }

        var path = Path(roundedRect: body, cornerRadii: RectangleCornerRadii(bottomLeading: b, bottomTrailing: b),
                        style: .continuous)
        // Ears: the screen's top edge flares into the body, like the hardware notch's own top corners.
        for (x, out) in [(body.minX, -t), (body.maxX, t)] {
            path.move(to: CGPoint(x: x + out, y: body.minY))
            path.addLine(to: CGPoint(x: x, y: body.minY))
            path.addLine(to: CGPoint(x: x, y: body.minY + t))
            path.addQuadCurve(to: CGPoint(x: x + out, y: body.minY), control: CGPoint(x: x, y: body.minY))
            path.closeSubpath()
        }
        return path
    }
}
