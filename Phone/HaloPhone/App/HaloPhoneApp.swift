import SwiftUI

@main
struct HaloPhoneApp: App {
    @State private var model: HomeModel

    init() {
        let model = HomeModel(link: Self.makeLink(), settings: AppSettings())
        #if DEBUG
        // Screenshot hook: `-screen settings|timer` opens that sheet at launch.
        switch UserDefaults.standard.string(forKey: "screen") {
        case "settings": model.sheet = .settings
        case "timer": model.sheet = .customTimer
        default: break
        }
        #endif
        _model = State(initialValue: model)
        model.link.start()
    }

    var body: some Scene {
        WindowGroup {
            HomeView(model: model)
        }
    }

    /// The ONE place that picks the link: the real Mac, or (Debug only) the fake one with `-mock`.
    private static func makeLink() -> any LinkService {
        #if DEBUG
        // `-mock live` (or searching, pairing, connected, transferring, incoming, notFound, localNetworkDenied).
        if let scenario = UserDefaults.standard.string(forKey: "mock").flatMap(MockLinkService.Scenario.init) {
            return MockLinkService(scenario: scenario)
        }
        #endif
        return LiveLinkService()
    }
}
