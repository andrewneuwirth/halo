import SwiftUI

struct ConnectionHeader: View {
    let model: HomeModel

    var body: some View {
        let status = ConnectionStatus(model.link.state)
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            HStack(alignment: .top, spacing: Theme.Space.s12) {
                Text(model.macName)
                    .font(Theme.Font.hero)
                    .foregroundStyle(Color.haloInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                chrome
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.s8) { StatusPill(status: status); button(status.action) }
                VStack(alignment: .leading, spacing: Theme.Space.s8) { StatusPill(status: status); button(status.action) }
            }
            if let detail = status.detail {
                Text(detail)
                    .font(Theme.Font.meta)
                    .foregroundStyle(Color.haloInkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.link.state)
    }

    /// Settings (and the debug menu in Debug builds). Chrome: it does not grow with the text size.
    private var chrome: some View {
        GlassEffectContainer(spacing: Theme.Space.s8) {
            HStack(spacing: Theme.Space.s8) {
                #if DEBUG
                DebugMenu(model: model)
                #endif
                Button("Settings", systemImage: "gearshape.fill") { model.sheet = .settings }
                    .labelStyle(.iconOnly)
                    .frame(width: Theme.Space.tap, height: Theme.Space.tap)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .font(Theme.Font.glyph)
            .foregroundStyle(Color.haloInk)
            .buttonStyle(.plain)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    @ViewBuilder
    private func button(_ action: ConnectionStatus.Action?) -> some View {
        if let action {
            Button(action.title) {
                switch action {
                case .tryAgain: model.link.start()
                case .enterCode: model.sheet = .pairing
                case .openSettings: SystemSettings.open()
                }
            }
            .font(Theme.Font.label)
            .foregroundStyle(Color.haloInk)
            .padding(.horizontal, Theme.Space.s18)
            .frame(minHeight: Theme.Space.tap)
            .glassEffect(.regular.interactive(), in: .capsule)
            .buttonStyle(.plain)
        }
    }
}

/// The live connection pill. Home's header and the Settings sheet both show it.
struct StatusPill: View {
    let status: ConnectionStatus

    var body: some View {
        HStack(spacing: Theme.Space.s8) {
            switch status.symbol {
            case .spinner: ProgressView().controlSize(.small)
            case .icon(let name): Image(systemName: name).foregroundStyle(status.color)
            }
            Text(status.title).font(Theme.Font.label).foregroundStyle(Color.haloInk)
        }
        .padding(.horizontal, Theme.Space.s12)
        .frame(minHeight: Theme.Space.tap)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Mac Status: \(status.title)")
    }
}

#if DEBUG
/// Drives the fake Mac. Compiled out of Release.
struct DebugMenu: View {
    let model: HomeModel

    var body: some View {
        if let mock = model.link as? MockLinkService {
            Menu {
                Button("Incoming Photo From Mac", systemImage: "photo") { mock.simulateIncoming(.photo) }
                Button("Incoming File From Mac", systemImage: "doc") { mock.simulateIncoming(.document) }
                Divider()
                Button("Lose Connection", systemImage: "wifi.exclamationmark") { mock.simulateFailure(.connectionLost) }
                Button("Mac Not Found", systemImage: "questionmark.circle") { mock.simulateFailure(.macNotFound) }
                Button("Local Network Denied", systemImage: "wifi.slash") { mock.simulateFailure(.localNetworkDenied) }
                Divider()
                Button("Forget Mac And Search Again", systemImage: "arrow.counterclockwise") { mock.forgetMac() }
            } label: {
                Image(systemName: "ladybug.fill")
                    .frame(width: Theme.Space.tap, height: Theme.Space.tap)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
            .accessibilityLabel("Debug Menu")
        }
    }
}
#endif
