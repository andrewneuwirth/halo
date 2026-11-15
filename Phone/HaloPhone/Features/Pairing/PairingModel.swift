import Foundation
import Observation

@Observable
final class PairingModel {
    enum Phase: Equatable {
        case entering
        case checking
        /// Keeps what was typed so it can stay on screen, in red, until the next key.
        case wrongCode(typed: String)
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
            if code != oldValue, !code.isEmpty {
                switch phase {
                case .wrongCode, .unreachable: phase = .entering
                default: break
                }
            }
        }
    }
    private(set) var phase: Phase = .entering

    private let link: any LinkService

    init(link: any LinkService) {
        self.link = link
    }

    var isComplete: Bool { code.count == Self.length }

    /// Halo's keypad only types while a code can still be entered.
    var acceptsInput: Bool {
        switch phase {
        case .entering, .wrongCode, .unreachable: true
        case .checking, .paired: false
        }
    }

    func type(_ digit: Int) {
        guard acceptsInput, !isComplete else { return }
        code += String(digit)
    }

    func deleteLast() {
        guard acceptsInput, !code.isEmpty else { return }
        code.removeLast()
    }

    /// The Paste key: keeps the digits from whatever was copied ("482 917" works).
    func paste(_ text: String?) {
        guard acceptsInput, let text, text.contains(where: \.isWholeNumber) else { return }
        code = text
    }

    func submit() async {
        guard isComplete, phase == .entering else { return }
        phase = .checking
        let typed = code
        do {
            try await link.pair(code: code)
            phase = .paired(macName: link.pairedMacName ?? "Your Mac")
        } catch LinkError.wrongCode {
            code = ""
            phase = .wrongCode(typed: typed)
        } catch {
            code = ""
            phase = .unreachable
        }
    }
}
