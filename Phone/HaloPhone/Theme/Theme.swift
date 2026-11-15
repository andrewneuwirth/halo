import SwiftUI
import UIKit

// The newi tools design system tokens (MacToolsKit).
// ../../Kit (MacToolsKit) is a macOS package that imports AppKit, so the phone cannot depend on it:
// the VALUES below are copied from Kit/Sources/MacToolsKit/Tokens.swift. Change a value there
// first, then here. Only `screen`, `tap` and the type tokens are phone-only.

nonisolated enum Theme {
    enum Space {
        static let s4: CGFloat = 4, s6: CGFloat = 6, s8: CGFloat = 8, s10: CGFloat = 10
        static let s12: CGFloat = 12, s18: CGFloat = 18, s26: CGFloat = 26
        /// Phone only: the one side margin every card and title lines up on.
        static let screen: CGFloat = 16
        /// Phone only: minimum tap target.
        static let tap: CGFloat = 44
    }

    enum Radius {
        static let control: CGFloat = 8, row: CGFloat = 10, card: CGFloat = 14
        static let panel: CGFloat = 18, section: CGFloat = 24
    }

    enum Motion {
        static let quick = Animation.easeInOut(duration: 0.15)
        static let panel = Animation.spring(response: 0.3, dampingFraction: 0.85)
        static let value = Animation.smooth(duration: 0.45)

        /// nil under Reduce Motion, so `.animation(Theme.Motion.allowed(.quick), value:)` does nothing then.
        @MainActor static func allowed(_ animation: Animation) -> Animation? {
            UIAccessibility.isReduceMotionEnabled ? nil : animation
        }
    }

    /// Kit has no type tokens. Every font scales with Dynamic Type; views never use `.system(size:)`.
    enum Font {
        static let hero = SwiftUI.Font.system(.largeTitle, design: .rounded, weight: .semibold)
        static let section = SwiftUI.Font.system(.title3, weight: .semibold)
        static let title = SwiftUI.Font.system(.headline, weight: .semibold)
        static let body = SwiftUI.Font.system(.body)
        static let meta = SwiftUI.Font.system(.subheadline)
        static let label = SwiftUI.Font.system(.subheadline, weight: .semibold)
        static let digits = SwiftUI.Font.system(.footnote, weight: .medium).monospacedDigit()
        static let code = SwiftUI.Font.system(.title, design: .rounded, weight: .semibold).monospacedDigit()
        static let glyph = SwiftUI.Font.system(.title3, weight: .semibold)
        static let glyphLarge = SwiftUI.Font.system(.title, weight: .semibold)
    }
}

nonisolated extension Color {
    // Neutrals
    static let haloGround = Color.dynamic(light: 0xf7f7f9, dark: 0x0e0f12)
    static let haloSurface = Color.dynamic(light: 0xffffff, dark: 0x1f2126)
    static let haloInk = Color.dynamic(light: 0x1f2328, dark: 0xdbdee3)
    static let haloInkMuted = Color.dynamic(light: 0x6b7280, dark: 0x8a9199)
    static let haloHairline = Color.dynamic(light: 0xe3e3e6, dark: 0x303236)
    static let haloFillInset = Color.dynamic(light: 0x000000, lightAlpha: 0.04, dark: 0xffffff, darkAlpha: 0.06)
    static let haloRingTrack = Color.dynamic(light: 0x000000, lightAlpha: 0.12, dark: 0xffffff, darkAlpha: 0.14)
    /// Text and glyphs on an accent fill. The accent is dark by day and light by night, so this flips the other way.
    static let haloOnAccent = Color.dynamic(light: 0xffffff, dark: 0x0e0f12)

    // Status: always paired with a symbol or word.
    static let haloGood = Color.dynamic(light: 0x2f9e5b, dark: 0x66cc87)
    static let haloWarn = Color.dynamic(light: 0xb7791f, dark: 0xf2b545)
    static let haloBad = Color.dynamic(light: 0xd64541, dark: 0xe85754)

    static func dynamic(light: UInt32, lightAlpha: CGFloat = 1, dark: UInt32, darkAlpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            return UIColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
}

extension UIColor {
    nonisolated convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
}

nonisolated enum ArtworkAccent {
    /// The same rule as the Mac app (Media.swift `tint(of:)`): the artwork's average colour, hue kept,
    /// saturation capped at 0.6, brightness 0.9 on dark. Light mode needs a darker value to read on white.
    static func color(from artwork: Data) -> Color? {
        guard let image = UIImage(data: artwork)?.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let average = UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                              blue: CGFloat(pixel[2]) / 255, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0
        average.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil)
        let capped = min(saturation, 0.6)
        return Color(uiColor: UIColor { traits in
            UIColor(hue: hue, saturation: capped, brightness: traits.userInterfaceStyle == .dark ? 0.9 : 0.5, alpha: 1)
        })
    }
}

extension View {
    /// A Liquid Glass card. `tint` is only for the one surface that carries the accent.
    func glassCard(radius: CGFloat = Theme.Radius.section, tint: Color? = nil, interactive: Bool = false) -> some View {
        glassEffect(Glass.regular.tint(tint).interactive(interactive), in: .rect(cornerRadius: radius, style: .continuous))
    }
}

/// The ground, with a soft wash of the artwork accent at the top so the glass has something to carry.
struct HaloBackground: View {
    let accent: Color?
    var body: some View {
        ZStack(alignment: .top) {
            Color.haloGround
            if let accent {
                LinearGradient(colors: [accent.opacity(0.28), accent.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 420)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: Pairing+Settings additions

extension Theme.Radius {
    /// The floating cards (arrival, timer, share) and full sheets.
    static let sheet: CGFloat = 38
}

extension Theme.Font {
    static let screenTitle = SwiftUI.Font.system(.title, weight: .semibold)
    /// One digit in the pairing capsule.
    static let codeSlot = SwiftUI.Font.system(.largeTitle, design: .rounded, weight: .semibold).monospacedDigit()
    /// A key on Halo's own keypad.
    static let key = SwiftUI.Font.system(.title, design: .rounded, weight: .medium)
    /// Small caps section labels; pair with `.textCase(.uppercase)` and `.tracking(1.1)`.
    static let caps = SwiftUI.Font.system(.caption, weight: .semibold)
    static let small = SwiftUI.Font.system(.caption)
    /// Text inside a drawing of a device (fixed size drawing, so it is capped where used).
    static let drawing = SwiftUI.Font.system(.caption2, weight: .semibold)
}

nonisolated extension Color {
    /// Drawings of the Mac and iPhone (first run, pairing): bezel, wallpaper and notch.
    static let haloDeviceBezel = Color.dynamic(light: 0x111111, dark: 0x2a2c31)
    static let haloDeviceBase = Color.dynamic(light: 0xd2d2d7, dark: 0x3a3c41)
    static let haloWallpaperTop = Color(uiColor: UIColor(hex: 0x9db7e8))
    static let haloWallpaperMiddle = Color(uiColor: UIColor(hex: 0xc7b3e6))
    static let haloWallpaperBottom = Color(uiColor: UIColor(hex: 0xefc4cf))
    static let haloNotch = Color(uiColor: UIColor(hex: 0x000000))
    static let haloNotchInk = Color(uiColor: UIColor(hex: 0xffffff))
    static let haloNotchMuted = Color(uiColor: UIColor(hex: 0x8a9199))
    /// The app icon's graphite tile and white ring.
    static let haloMarkTop = Color(uiColor: UIColor(hex: 0x6c6f75))
    static let haloMarkBottom = Color(uiColor: UIColor(hex: 0x2c2e33))
    static let haloMarkRing = Color(uiColor: UIColor(hex: 0xffffff))
    static let haloShadow = Color.dynamic(light: 0x000000, lightAlpha: 0.07, dark: 0x000000, darkAlpha: 0.35)
}

extension View {
    /// A solid raised surface (cards and keys that sit on the ground rather than on glass).
    func haloRaised(radius: CGFloat = Theme.Radius.panel, fill: Color = .haloSurface) -> some View {
        background(fill, in: .rect(cornerRadius: radius, style: .continuous))
            .shadow(color: .haloShadow, radius: 12, y: 4)
    }

    /// A sheet as tall as its content (scrolls and goes full height at accessibility sizes), on the ground colour.
    func haloFittedSheet() -> some View { modifier(HaloFittedSheet()) }
}

private struct HaloFittedSheet: ViewModifier {
    @State private var height: CGFloat = 420
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(height)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(Theme.Radius.sheet)
        .presentationBackground(Color.haloGround)
    }
}

/// The round glass close button at the top of Halo's sheets.
struct HaloCloseButton: View {
    var tint: Color = .haloInk
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(Theme.Font.title)
                .foregroundStyle(tint)
                .frame(width: Theme.Space.tap, height: Theme.Space.tap)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityLabel("Close")
    }
}

/// Halo's "something is happening" mark: a dot with a soft ring that breathes. Never a spinner.
struct HaloPulseDot: View {
    var color: Color = .haloInk
    var isPulsing = true
    @State private var isBright = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .padding(4)
            .background(color.opacity(isBright ? 0.28 : 0.14), in: .circle)
            .opacity(isPulsing && isBright ? 0.6 : 1)
            .animation(isPulsing && !reduceMotion ? Animation.easeInOut(duration: 0.8).repeatForever(autoreverses: true) : nil, value: isBright)
            .onAppear { isBright = isPulsing && !reduceMotion }
            .accessibilityHidden(true)
    }
}

/// The one filled button on a screen: accent (or ink) capsule, text in `haloOnAccent`.
struct HaloPrimaryButtonStyle: ButtonStyle {
    let fill: Color
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Font.title)
            .foregroundStyle(Color.haloOnAccent)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Theme.Space.s18)
            .padding(.vertical, Theme.Space.s12)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(fill, in: .capsule)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .contentShape(.capsule)
    }
}

/// A secondary button: a raised surface capsule with ink text.
struct HaloQuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Font.title)
            .foregroundStyle(Color.haloInk)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Theme.Space.s18)
            .padding(.vertical, Theme.Space.s12)
            .frame(maxWidth: .infinity, minHeight: 52)
            .haloRaised(radius: 26)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(.capsule)
    }
}

/// The app icon in small: graphite tile with the 8 segment ring.
struct HaloMarkTile: View {
    var size: CGFloat = 34

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(LinearGradient(colors: [.haloMarkTop, .haloMarkBottom], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay { HaloRingMark(color: .haloMarkRing).padding(size * 0.27) }
            .accessibilityHidden(true)
    }
}

/// Halo's mark: a ring of 8 segments, one centred at the top like the icon.
struct HaloRingMark: View {
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width * 0.11
            let radius = (min(proxy.size.width, proxy.size.height) - width) / 2
            let slice = 2 * .pi * radius / 8
            Circle()
                .inset(by: width / 2)
                .stroke(color, style: StrokeStyle(lineWidth: width, dash: [slice * 0.74, slice * 0.26], dashPhase: slice * 0.37))
                .rotationEffect(.degrees(-90))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// A very large rounded number that still scales with Dynamic Type (the timer's minutes).
struct HaloBigNumber: ViewModifier {
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 72
    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
    }
}

// MARK: Home additions

nonisolated extension Theme {
    /// Home and launch sizes, from the picked mockups (home-top B, now-playing A, actions A, connection-states B, splash A).
    enum Home {
        /// Gap between a title and its meta line.
        static let tight: CGFloat = 2
        /// Inner side padding of row cards (Mac Actions, Recent Transfers) and the Mac card's top and bottom.
        static let rowInset: CGFloat = 16
        static let eyebrowTracking: CGFloat = 2.2
        static let hairline: CGFloat = 0.5
        static let chip: CGFloat = 40
        static let chipSmall: CGFloat = 36
        static let macChip: CGFloat = 48
        static let artwork: CGFloat = 64
        static let play: CGFloat = 56
        static let primary: CGFloat = 56
        static let primaryLeading: CGFloat = 22
        static let inkButton: CGFloat = 50
        static let dot: CGFloat = 8
        static let bar: CGFloat = 4
        static let volumeBar: CGFloat = 6
        static let knob: CGFloat = 12
        /// Touch height of the position line; the drawn line is `bar`.
        static let sliderTouch: CGFloat = 24
        static let statusRing: CGFloat = 16
        static let placeholderRing: CGFloat = 28
        static let stateTop: CGFloat = 34
        static let stateRings: CGFloat = 200
        static let stateRingStep: CGFloat = 22
        static let stateRingLine: CGFloat = 1.5
        static let stateMac: CGFloat = 68
        static let badge: CGFloat = 36
        static let badgeOffset = CGSize(width: 54, height: 52)
        static let stateAction: CGFloat = 22
        /// The launch image's ring (LaunchMark.imageset): 112.56 pt across, centred on a 120 pt canvas.
        static let launchRing: CGFloat = 112.56
        static let launchSweep: Double = 0.3
        static let launchFly: Double = 0.3
        static let searchingCycle: Double = 1.2
    }
}

nonisolated extension Theme.Font {
    static let eyebrow = SwiftUI.Font.system(.caption, design: .monospaced, weight: .medium)
    static let stateTitle = SwiftUI.Font.system(.title2, weight: .semibold)
    static let stateDetail = SwiftUI.Font.system(.callout)
    static let stateGlyph = SwiftUI.Font.system(.largeTitle, weight: .light)
}

nonisolated extension Color {
    static let haloCardEdge = Color.dynamic(light: 0xe3e3e6, dark: 0xffffff, darkAlpha: 0.06)
    static let haloCardShadow = Color.dynamic(light: 0x1f2328, lightAlpha: 0.06, dark: 0x000000, darkAlpha: 0)
}

extension View {
    /// A solid Home card: surface, hairline edge, a soft shadow by day (the mockups' `.card`).
    func homeCard(radius: CGFloat = Theme.Radius.section) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.haloSurface)
                .strokeBorder(Color.haloCardEdge, lineWidth: Theme.Home.hairline)
                .shadow(color: .haloCardShadow, radius: 10, y: 6)
        }
    }
}

nonisolated extension Color {
    /// Pairing+Settings: the dim behind the share extension's sheet.
    static let haloScrim = Color.dynamic(light: 0x000000, lightAlpha: 0.3, dark: 0x000000, darkAlpha: 0.45)
}
