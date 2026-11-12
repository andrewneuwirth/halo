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
