import SwiftUI
import MacToolsKit

/// Every notch animation. Maps to Kit tokens; nil under Reduce Motion.
enum HaloMotion {
    static var open: Animation? { MT.Motion.allowed(MT.Motion.panel) }
    static var close: Animation? { MT.Motion.allowed(MT.Motion.value) }
    static var nudge: Animation? { MT.Motion.allowed(MT.Motion.quick) }
    static func contentIn(after delay: Double) -> Animation? { MT.Motion.allowed(MT.Motion.quick.delay(delay)) }

    static let openDelay: Double = 0.08
    static let closeDelay: Double = 0.20
    static let hoverDwell: Duration = .milliseconds(300)
    static let exitGrace: Duration = .milliseconds(120)
    static let flashHold: Duration = .seconds(3)
    /// The volume and brightness HUD: as long as the system's own.
    static let hudHold: Duration = .milliseconds(1500)
    /// A picked colour's swatch and hex.
    static let colourHold: Duration = .seconds(2)
    static let dropSettle: Duration = .milliseconds(100)
    /// An agent alert's default stay, in seconds (notify.sh may pass its own), and how long a due alert waits
    /// after the pointer leaves the open list.
    static let alertHold: Double = 3
    static let alertHoverGrace: Double = 2
    static let hapticGap: Duration = .milliseconds(500)
    /// A finished timer rings every `timerRingGap` until dismissed, at most `timerRings` times (about a minute).
    static let timerRingGap: Duration = .seconds(2)
    static let timerRings = 30
}

/// Kit has no type tokens, so font sizes exist only here.
enum HaloType {
    static let display: Font = .system(size: 30, weight: .medium, design: .rounded).monospacedDigit()
    static let lyric: Font = .system(size: 15, weight: .semibold)
    static let title: Font = .system(size: 13, weight: .semibold)
    static let body: Font = .system(size: 12, weight: .regular)
    static let caption: Font = .system(size: 11, weight: .medium)
    static let micro: Font = .system(size: 10, weight: .semibold).monospacedDigit()
    /// How far collapsed pill text may shrink before it truncates ("Do Not Disturb", a 25:00 timer).
    static let microMinScale: CGFloat = 0.8
    /// Pair with `.textCase(.uppercase)` and `.tracking(HaloType.labelTracking)`.
    static let label: Font = .system(size: 9, weight: .semibold)
    static let labelTracking: CGFloat = 1.8

    // SF Symbol sizes: tabs and small buttons, regular buttons, large buttons and empty states, the drop overlay.
    static let glyphSmall: Font = .system(size: 12, weight: .semibold)
    static let glyphRegular: Font = .system(size: 14, weight: .semibold)
    static let glyphLarge: Font = .system(size: 20, weight: .semibold)
    static let glyphHero: Font = .system(size: 28, weight: .regular)

    // The lock screen layer (LockLayer.swift): read from across the room, so larger than anything in the notch.
    static let lockTime: Font = .system(size: 64, weight: .medium, design: .rounded).monospacedDigit()
    static let lockDate: Font = .system(size: 17, weight: .semibold)
    static let lockStat: Font = .system(size: 26, weight: .medium, design: .rounded).monospacedDigit()
    static let lockTitle: Font = .system(size: 15, weight: .semibold)
    static let lockBody: Font = .system(size: 13, weight: .regular)
}
