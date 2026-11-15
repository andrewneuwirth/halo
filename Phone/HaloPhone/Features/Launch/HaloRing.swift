import SwiftUI

/// The app icon's mark: eight ring segments, the first at the top, in the foreground style.
/// `wave` (in segment units) dims the segments nearest it, so moving it runs a light round the ring.
struct HaloRing: View {
    /// -1 (or 8 when not cyclic) leaves every segment solid, like the launch image.
    var wave: Double = -1
    /// Wraps the wave from segment 7 back to 0, for a looping indicator.
    var cyclic = false

    var body: some View {
        let opacities = (0..<8).map(opacity)
        Canvas { context, size in
            let side = min(size.width, size.height)
            let stroke = side * 4.9 / 46.9   // the icon's stroke against its outer diameter
            let radius = (side - stroke) / 2
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let length = 13.59 / 21   // one segment in radians; the rest of each 45 degrees is the gap
            for index in 0..<8 {
                var path = Path()
                path.addRelativeArc(center: center, radius: radius,
                                    startAngle: .radians(-.pi / 2 + Double(index) * .pi / 4 - length / 2),
                                    delta: .radians(length))
                context.opacity = opacities[index]
                context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: stroke, lineCap: .butt))
            }
        }
        .accessibilityHidden(true)
    }

    private func opacity(_ index: Int) -> Double {
        var distance = abs(wave - Double(index))
        if cyclic { distance = min(distance, 8 - distance) }
        return 1 - 0.7 * max(0, 1 - distance)
    }
}

/// Halo's own "looking" indicator in place of a spinner: the ring with a light running round it.
/// Holds still under Reduce Motion.
struct SearchingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let cycle = timeline.date.timeIntervalSinceReferenceDate / Theme.Home.searchingCycle
            HaloRing(wave: reduceMotion ? -1 : cycle.truncatingRemainder(dividingBy: 1) * 8, cyclic: !reduceMotion)
        }
        .accessibilityHidden(true)
    }
}
