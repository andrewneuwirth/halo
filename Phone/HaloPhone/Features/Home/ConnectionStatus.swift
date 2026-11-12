import SwiftUI

/// What the header shows for each connection state. Pure, so it is testable without a view.
nonisolated struct ConnectionStatus: Equatable {
    enum Symbol: Equatable { case spinner, icon(String) }
    enum Tone: Equatable { case neutral, good, warn, bad }
    enum Action: Equatable {
        case tryAgain, enterCode, openSettings
        var title: String {
            switch self {
            case .tryAgain: "Try Again"
            case .enterCode: "Enter Code"
            case .openSettings: "Open Settings"
            }
        }
    }

    var title: String
    var symbol: Symbol
    var tone: Tone
    /// Only where a person would be stuck without it.
    var detail: String?
    var action: Action?

    init(_ state: ConnectionState) {
        switch state {
        case .idle, .searching:
            self.init(title: "Looking For Your Mac", symbol: .spinner, tone: .neutral)
        case .pairing:
            self.init(title: "Pairing", symbol: .icon("lock.open.fill"), tone: .neutral, action: .enterCode)
        case .connected:
            self.init(title: "Connected", symbol: .icon("checkmark.circle.fill"), tone: .good)
        case .failed(.macNotFound):
            self.init(title: "Not Found", symbol: .icon("exclamationmark.triangle.fill"), tone: .warn,
                      detail: "Open Halo on your Mac and check both are on the same Wi\u{2011}Fi.", action: .tryAgain)
        case .failed(.pairingClosed):
            self.init(title: "Pair On Your Mac", symbol: .icon("lock.fill"), tone: .warn,
                      detail: "Right-click the notch on your Mac and choose Pair iPhone.", action: .tryAgain)
        case .failed(.connectionLost):
            self.init(title: "Connection Lost", symbol: .icon("exclamationmark.triangle.fill"), tone: .warn, action: .tryAgain)
        case .failed(.localNetworkDenied):
            self.init(title: "Local Network Is Off", symbol: .icon("wifi.slash"), tone: .bad,
                      detail: "Halo finds your Mac over your local network. Turn on Local Network for Halo in Settings.",
                      action: .openSettings)
        }
    }

    private init(title: String, symbol: Symbol, tone: Tone, detail: String? = nil, action: Action? = nil) {
        self.title = title
        self.symbol = symbol
        self.tone = tone
        self.detail = detail
        self.action = action
    }

    var color: Color {
        switch tone {
        case .neutral: .haloInkMuted
        case .good: .haloGood
        case .warn: .haloWarn
        case .bad: .haloBad
        }
    }
}
