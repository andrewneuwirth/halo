import Foundation
import Observation

@Observable
final class PairingModel {
    enum Phase: Equatable {
        case entering
        case checking
        case wrongCode
        /// The Mac stopped answering: different from a wrong code, and says so.
        case unreachable
        case paired(macName: String)
    }

    static let length = 6

    /// Digits only, at most six. Typing after a wrong code starts a clean attempt.
    var code = "" {
        didSet {
            let clean = String(code.filter(\.isWholeNumber).prefix(Self.length))
            if clean != code { code = clean }
            if code != oldValue, phase == .wrongCode || phase == .unreachable, !code.isEmpty { phase = .entering }
        }
    }
    private(set) var phase: Phase = .entering

    private let link: any LinkService

    init(link: any LinkService) {
        self.link = link
    }

    var isComplete: Bool { code.count == Self.length }

    func submit() async {
        guard isComplete, phase == .entering else { return }
        phase = .checking
        do {
            try await link.pair(code: code)
            phase = .paired(macName: link.pairedMacName ?? "Your Mac")
        } catch LinkError.wrongCode {
            code = ""
            phase = .wrongCode
        } catch {
            code = ""
            phase = .unreachable
        }
    }
}
