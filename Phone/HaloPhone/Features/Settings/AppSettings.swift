import Foundation
import Observation

enum ReceiveDestination: String, CaseIterable, Identifiable, Sendable {
    case ask, photos, files
    var id: Self { self }
    var title: String {
        switch self {
        case .ask: "Ask"
        case .photos: "Photos"
        case .files: "Files"
        }
    }
    var detail: String {
        switch self {
        case .ask: "Choose where each one goes when it arrives."
        case .photos: "Photos and videos go to Photos. Other files go to the Halo folder in Files."
        case .files: "Everything goes to the Halo folder in Files."
        }
    }
    var symbol: String {
        switch self {
        case .ask: "questionmark.bubble"
        case .photos: "photo"
        case .files: "folder"
        }
    }
}

@Observable
final class AppSettings {
    var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: "hapticsEnabled") } }
    var destination: ReceiveDestination { didSet { defaults.set(destination.rawValue, forKey: "receiveDestination") } }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hapticsEnabled = defaults.object(forKey: "hapticsEnabled") as? Bool ?? true
        destination = defaults.string(forKey: "receiveDestination").flatMap(ReceiveDestination.init) ?? .ask
    }
}
