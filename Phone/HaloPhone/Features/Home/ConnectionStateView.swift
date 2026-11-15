import SwiftUI

/// Home when not connected: one centred state (laptop in rings, a status badge, title, detail, one ink action)
/// instead of a greyed-out page. Searching shows Halo's ring indicator, not a spinner. The newest transfer stays
/// at the bottom.
struct ConnectionStateView: View {
    let model: HomeModel
    let accent: Color
    @Environment(\.openURL) private var openURL

    var body: some View {
        let status = ConnectionStatus(model.link.state)
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    ConnectionHeader(model: model)
                    stateBlock(status)
                        .padding(.top, Theme.Home.stateTop)
                        .padding(.horizontal, Theme.Space.s10)
                    Spacer(minLength: Theme.Space.s26)
                    if let latest = model.recent.first { recent(latest) }
                }
                .padding(.horizontal, Theme.Space.screen)
                .padding(.top, Theme.Space.s12)
                .padding(.bottom, Theme.Space.s8)
                .frame(minHeight: geometry.size.height)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func stateBlock(_ status: ConnectionStatus) -> some View {
        VStack(spacing: 0) {
            StateRings(status: status)
            Text(status.title)
                .font(Theme.Font.stateTitle)
                .foregroundStyle(Color.haloInk)
                .padding(.top, Theme.Space.s18)
                .accessibilityAddTraits(.isHeader)
            if let detail = status.detail {
                Text(detail)
                    .font(Theme.Font.stateDetail)
                    .foregroundStyle(Color.haloInkMuted)
                    .padding(.top, Theme.Space.s6)
            }
            Group {
                if let action = status.action {
                    Button { perform(action) } label: {
                        Text(action.title)
                            .font(Theme.Font.title)
                            .foregroundStyle(Color.haloGround)
                            .padding(.horizontal, Theme.Space.s18)
                            .padding(.vertical, Theme.Space.s10)
                            .frame(maxWidth: .infinity, minHeight: Theme.Home.inkButton)
                            .background(Color.haloInk, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(spacing: Theme.Space.s8) {
                        SearchingRing()
                            .frame(width: Theme.Home.statusRing, height: Theme.Home.statusRing)
                            .launchTarget()
                        Text("Searching").font(Theme.Font.label)
                    }
                    .foregroundStyle(Color.haloInkMuted)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, Theme.Home.stateAction)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .animation(Theme.Motion.allowed(Theme.Motion.panel), value: status)
    }

    private func recent(_ transfer: Transfer) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s10) {
            Text("Recent Transfers")
                .font(Theme.Font.eyebrow)
                .tracking(Theme.Home.eyebrowTracking)
                .textCase(.uppercase)
                .foregroundStyle(Color.haloInkMuted)
                .accessibilityAddTraits(.isHeader)
            Button { model.open(transfer) { openURL($0) } } label: { TransferRow(transfer: transfer, accent: accent) }
                .buttonStyle(.plain)
                .padding(.horizontal, Theme.Home.rowInset)
                .padding(.vertical, Theme.Home.tight)
                .homeCard()
        }
    }

    private func perform(_ action: ConnectionStatus.Action) {
        switch action {
        case .tryAgain: model.link.start()
        case .enterCode: model.sheet = .pairing
        case .openSettings: SystemSettings.open()
        }
    }
}

/// The laptop in rings. Searching: three rings with a wave running outward. Otherwise one ring and a
/// status badge (the launch ring lands on the laptop then). Fixed size, like chrome.
private struct StateRings: View {
    let status: ConnectionStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isSearching: Bool { status.symbol == .spinner }

    var body: some View {
        ZStack {
            if isSearching {
                TimelineView(.animation(paused: reduceMotion)) { timeline in
                    let time = timeline.date.timeIntervalSinceReferenceDate
                    ZStack {
                        ForEach(0..<3, id: \.self) { index in
                            ring(index, time: time)
                        }
                    }
                }
                .transition(.opacity)
            } else {
                ring(0, time: 0)
            }
            Image(systemName: "laptopcomputer")
                .font(Theme.Font.stateGlyph)
                .foregroundStyle(Color.haloInk)
                .frame(width: Theme.Home.stateMac, height: Theme.Home.stateMac)
                .homeCard(radius: Theme.Home.stateMac / 2)
                .modifier(LaunchTargetIf(active: !isSearching))
            if case .icon(let name) = status.symbol {
                Image(systemName: name)
                    .font(Theme.Font.label)
                    .foregroundStyle(status.color)
                    .frame(width: Theme.Home.badge, height: Theme.Home.badge)
                    .homeCard(radius: Theme.Home.badge / 2)
                    .offset(Theme.Home.badgeOffset)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: Theme.Home.stateRings, height: Theme.Home.stateRings)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityHidden(true)
    }

    /// Ring 0 is the innermost. While searching each brightens in turn, inside out.
    private func ring(_ index: Int, time: TimeInterval) -> some View {
        let base = [1, 0.8, 0.5][index]
        let pulse = isSearching && !reduceMotion
            ? 0.55 + 0.45 * cos((time / Theme.Home.searchingCycle - Double(index) * 0.2) * 2 * .pi)
            : 1
        let side = Theme.Home.stateRings - 2 * Theme.Home.stateRingStep * CGFloat(2 - index)
        return Circle()
            .strokeBorder(Color.haloHairline, lineWidth: Theme.Home.stateRingLine)
            .frame(width: side, height: side)
            .opacity(base * pulse)
    }
}

private struct LaunchTargetIf: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active { content.launchTarget() } else { content }
    }
}
