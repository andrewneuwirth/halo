import SwiftUI
import Observation
import UIKit

@Observable
final class HomeModel {
    /// The one sheet that can be up. Never two Bools.
    enum Sheet: Identifiable, Equatable {
        case pairing
        case settings
        case incoming(Transfer.ID)
        case customTimer
        var id: String {
            switch self {
            case .pairing: "pairing"
            case .settings: "settings"
            case .incoming(let id): "incoming-\(id)"
            case .customTimer: "timer"
            }
        }
    }

    /// A short message at the top. Failures say what is true: "could not reach" is not "nothing there".
    enum Notice: Equatable {
        case info(String)
        case failure(String)
    }

    /// The one request to the Mac that is in flight from the action tiles.
    enum Activity: Equatable { case sendingClipboard, fetchingClipboard, locking, startingTimer, togglingFocus }

    let link: any LinkService
    let settings: AppSettings

    var sheet: Sheet?
    var notice: Notice?
    var preview: URL?
    private(set) var activity: Activity?
    private var shownIncoming: Set<Transfer.ID> = []
    @ObservationIgnored private var accentCache: (artwork: Data, color: Color?)?

    @ObservationIgnored var inbox: SharedInbox? = .appGroup
    @ObservationIgnored var copyToClipboard: (ClipboardContent) -> Void = { content in
        switch content {
        case .text(let text): UIPasteboard.general.string = text
        case .link(let url): UIPasteboard.general.url = url
        case .image(let data): UIPasteboard.general.image = UIImage(data: data)
        }
    }

    static let recentLimit = 5

    init(link: any LinkService, settings: AppSettings) {
        self.link = link
        self.settings = settings
    }

    // MARK: Derived state

    var isConnected: Bool {
        if case .connected = link.state { true } else { false }
    }

    var macName: String {
        if case .connected(let name) = link.state { name } else { link.pairedMacName ?? "Your Mac" }
    }

    /// The accent borrowed from the current artwork; nil means use ink, like the Mac app.
    var accent: Color? {
        guard case .track(let track) = link.nowPlaying, let artwork = track.artwork else { return nil }
        if let accentCache, accentCache.artwork == artwork { return accentCache.color }
        let color = ArtworkAccent.color(from: artwork)
        accentCache = (artwork, color)
        return color
    }

    /// Outgoing items that are not finished yet, shown inside the Send area.
    var sending: [Transfer] {
        link.transfers.filter { transfer in
            guard transfer.direction == .toMac else { return false }
            switch transfer.state {
            case .waiting, .inProgress: return true
            case .done, .failed: return false
            }
        }
    }

    var recent: [Transfer] { Array(link.transfers.prefix(Self.recentLimit)) }

    /// The newest item from the Mac that has not been shown yet.
    var pendingIncoming: Transfer? {
        link.transfers.first { $0.direction == .fromMac && $0.state != .done && $0.state != .failed && !shownIncoming.contains($0.id) }
    }

    // MARK: Reactions to the link

    func connectionChanged() {
        switch link.state {
        case .pairing:
            if sheet == nil { sheet = .pairing }
        case .connected(let name):
            SharedInbox.reachableMacName = name
            Task { await drainInbox() }
        case .idle, .searching, .failed:
            SharedInbox.reachableMacName = nil
        }
    }

    func transfersChanged() {
        guard let incoming = pendingIncoming, sheet == nil || sheet == .settings else { return }
        shownIncoming.insert(incoming.id)
        sheet = .incoming(incoming.id)
        buzz(.success)
    }

    /// Picks up what the share extension left in the App Group.
    func drainInbox() async {
        guard let inbox else { return }
        let outbox = FileManager.default.temporaryDirectory.appending(path: "Outbox")
        let items = inbox.drain(to: outbox)
        if !items.isEmpty { await link.send(items: items) }
    }

    // MARK: Intents

    func send(_ items: [SendItem]) async {
        guard !items.isEmpty else { return }
        await link.send(items: items)
        buzz(.success)
        if !isConnected { notice = .info("Queued Until Your Mac Is Back") }
    }

    func sendClipboard() async {
        await run(.sendingClipboard, success: "Clipboard Sent To Mac") { try await self.link.sendClipboard() }
    }

    func fetchMacClipboard() async {
        await run(.fetchingClipboard, success: "Mac Clipboard Copied") {
            self.copyToClipboard(try await self.link.fetchMacClipboard())
        }
    }

    func lockMac() async {
        await run(.locking, success: "Mac Locked") { try await self.link.action(.lock) }
    }

    func startTimer(minutes: Int) async {
        let label = "\(minutes) Minute Timer"
        await run(.startingTimer, success: "\(minutes) Minute Timer Started") {
            try await self.link.action(.timer(seconds: minutes * 60, label: label))
        }
    }

    func toggleFocus() async {
        let turnOn = link.focus != .on
        await run(.togglingFocus, success: turnOn ? "Focus On" : "Focus Off") {
            try await self.link.action(.focus(on: turnOn))
        }
    }

    /// Media commands are frequent and their result shows in the card itself, so only failures speak.
    func media(_ command: MediaCommand) async {
        do {
            try await link.media(command)
        } catch LinkError.rejected {
            notice = .failure("Your Mac Could Not Do That")
        } catch {
            notice = .failure("Could Not Reach Your Mac")
        }
    }

    func delete(_ transfer: Transfer) {
        link.removeTransfer(id: transfer.id)
    }

    func open(_ transfer: Transfer, openURL: (URL) -> Void) {
        switch transfer.item {
        case .file(let url): preview = url
        case .link(let url): openURL(url)
        case .text(let text):
            copyToClipboard(.text(text))
            notice = .info("Text Copied")
        case nil:
            // Arrived items have a file; sample or unfinished ones do not.
            if transfer.direction == .fromMac, transfer.state != .done { sheet = .incoming(transfer.id) }
        }
    }

    private func run(_ activity: Activity, success: String, _ work: () async throws -> Void) async {
        guard self.activity == nil else { return }
        self.activity = activity
        defer { self.activity = nil }
        do {
            try await work()
            notice = .info(success)
            buzz(.success)
        } catch LinkError.clipboardEmpty {
            notice = .failure("Nothing On The Clipboard")
        } catch LinkError.rejected {
            notice = .failure("Your Mac Could Not Do That")
            buzz(.error)
        } catch {
            notice = .failure("Could Not Reach Your Mac")
            buzz(.error)
        }
    }

    private func buzz(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard settings.hapticsEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }
}
