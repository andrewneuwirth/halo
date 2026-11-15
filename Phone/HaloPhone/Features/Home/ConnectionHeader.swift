import SwiftUI

/// The top of Home: a small eyebrow over the page title, with Settings (and the Debug menu) on the right.
/// Connected it reads Halo / Home; otherwise Not Connected / Your Mac over the full-screen state.
struct ConnectionHeader: View {
    let model: HomeModel

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.s12) {
            VStack(alignment: .leading, spacing: Theme.Home.tight) {
                Text(model.isConnected ? "Halo" : "Not Connected")
                    .font(Theme.Font.eyebrow)
                    .tracking(Theme.Home.eyebrowTracking)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.haloInkMuted)
                Text(model.isConnected ? "Home" : "Your Mac")
                    .font(Theme.Font.hero)
                    .foregroundStyle(Color.haloInk)
                    .accessibilityAddTraits(.isHeader)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            chrome
        }
    }

    /// Chrome: it does not grow with the text size.
    private var chrome: some View {
        HStack(spacing: Theme.Space.s8) {
            #if DEBUG
            // `-screenshots YES` hides it, so marketing shots look like the shipping app.
            if !UserDefaults.standard.bool(forKey: "screenshots") { DebugMenu(model: model) }
            #endif
            Button { model.sheet = .settings } label: {
                Image(systemName: "gearshape").roundChrome()
            }
            .accessibilityLabel("Settings")
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// The Mac this phone is talking to: laptop chip, name, and a Connected dot (where the launch ring lands).
struct MacCard: View {
    let model: HomeModel

    var body: some View {
        HStack(spacing: Theme.Space.s12) {
            Image(systemName: "laptopcomputer")
                .font(Theme.Font.glyph)
                .foregroundStyle(Color.haloGround)
                .frame(width: Theme.Home.macChip, height: Theme.Home.macChip)
                .background(Color.haloInk, in: .circle)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
            VStack(alignment: .leading, spacing: Theme.Home.tight) {
                Text(model.macName).font(Theme.Font.title).foregroundStyle(Color.haloInk)
                HStack(spacing: Theme.Space.s6) {
                    Circle().fill(Color.haloGood).frame(width: Theme.Home.dot, height: Theme.Home.dot).launchTarget()
                    Text("Connected").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Theme.Home.rowInset)
        .padding(.horizontal, Theme.Space.s18)
        .homeCard()
        .accessibilityElement(children: .combine)
    }
}

/// The live connection pill. The Settings sheet shows it.
struct StatusPill: View {
    let status: ConnectionStatus

    var body: some View {
        HStack(spacing: Theme.Space.s8) {
            switch status.symbol {
            case .spinner:
                SearchingRing().foregroundStyle(Color.haloInkMuted)
                    .frame(width: Theme.Home.statusRing, height: Theme.Home.statusRing)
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

extension View {
    /// A 44 pt round chrome button face on a solid card.
    func roundChrome() -> some View {
        font(Theme.Font.glyph)
            .foregroundStyle(Color.haloInk)
            .frame(width: Theme.Space.tap, height: Theme.Space.tap)
            .homeCard(radius: Theme.Space.tap / 2)
            .contentShape(.circle)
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
                Image(systemName: "ladybug").roundChrome()
            }
            .accessibilityLabel("Debug Menu")
        }
    }
}
#endif
