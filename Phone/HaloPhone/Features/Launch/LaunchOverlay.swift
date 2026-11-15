import SwiftUI
import Observation

/// The 0.6 s bridge from the launch screen (Ground + LaunchMark) into Home: the ring sits where the launch image
/// drew it, a light runs round it once, then it shrinks into Home's status mark while Home fades up underneath.
@Observable
final class LaunchTransition {
    enum Phase: Equatable { case sweeping, flying, fading, done }
    var phase: Phase = .sweeping
    /// Where the ring lands, in window coordinates: the status mark Home shows for the current state.
    var target: CGRect?
}

private nonisolated struct LaunchTransitionKey: EnvironmentKey {
    static let defaultValue: LaunchTransition? = nil
}

extension EnvironmentValues {
    var launchTransition: LaunchTransition? {
        get { self[LaunchTransitionKey.self] }
        set { self[LaunchTransitionKey.self] = newValue }
    }
}

extension View {
    /// Marks this view as where the launch ring lands. Only one is on screen at a time.
    func launchTarget() -> some View { modifier(LaunchTargetModifier()) }
}

private struct LaunchTargetModifier: ViewModifier {
    @Environment(\.launchTransition) private var launch

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            // Frozen once the ring starts moving, so it flies to one place.
            if let launch, launch.phase == .sweeping { launch.target = rect }
        }
    }
}

struct LaunchOverlay: View {
    let launch: LaunchTransition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    var body: some View {
        GeometryReader { geometry in
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let flying = launch.phase == .flying
            let landing = flying ? launch.target : nil
            // No target (the state has no status mark yet): shrink away in place.
            let side = landing.map { min($0.width, $0.height) } ?? (flying ? 0 : Theme.Home.launchRing)
            let shown = launch.phase == .sweeping
            ZStack {
                Color.haloGround.opacity(shown ? 1 : 0)
                TimelineView(.animation(paused: !shown || reduceMotion)) { timeline in
                    // One light round the ring: from before segment 0 to past segment 7.
                    let progress = timeline.date.timeIntervalSince(start) / Theme.Home.launchSweep
                    HaloRing(wave: reduceMotion ? -1 : min(max(progress * 9 - 1, -1), 8))
                }
                .foregroundStyle(Color.haloInk)
                .frame(width: side, height: side)
                .position(landing.map { CGPoint(x: $0.midX, y: $0.midY) } ?? center)
                // Stays solid most of the flight and fades as it lands on the mark.
                .animation(.easeIn(duration: Theme.Home.launchFly)) { $0.opacity(shown ? 1 : 0) }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task { await run() }
    }

    private func run() async {
        #if DEBUG
        // Screenshot hook: `-splash hold` keeps the launch ring on screen.
        if UserDefaults.standard.string(forKey: "splash") == "hold" { return }
        #endif
        if reduceMotion {
            withAnimation(.easeOut(duration: Theme.Home.launchFly)) { launch.phase = .fading }
        } else {
            try? await Task.sleep(for: .seconds(Theme.Home.launchSweep))
            withAnimation(.smooth(duration: Theme.Home.launchFly)) { launch.phase = .flying }
        }
        try? await Task.sleep(for: .seconds(Theme.Home.launchFly))
        launch.phase = .done
    }
}
