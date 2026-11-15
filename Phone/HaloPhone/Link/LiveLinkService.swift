import Foundation
import Observation
import UIKit
import HaloLink

// The real link: HaloLinkClient (../Link) mapped onto LinkService. The only file that imports HaloLink.
// HaloLink's own `Transfer`, `MediaCommand`, `MacAction` and `LinkError` are reached through its
// `HaloLink...` aliases; the plain names here are the app's.

@Observable
final class LiveLinkService: LinkService {
    private(set) var state: ConnectionState = .idle
    private(set) var pairedMacName: String?
    private(set) var nowPlaying: NowPlayingState = .unavailable
    private(set) var focus: MacFocus = .unknown
    private(set) var transfers: [Transfer] = []

    /// Reads this iPhone's clipboard, only on the person's tap. Tests swap it so they never touch UIPasteboard.
    @ObservationIgnored var readClipboard: @MainActor () -> ClipboardContent? = LiveLinkService.pasteboard

    /// Pairing keys live in the Keychain under the App Group, which also works as a keychain access group,
    /// so the share extension can read them too.
    static let keychainService = Bundle.main.object(forInfoDictionaryKey: "HaloKeychainService") as? String ?? "app.newitools.halo.link"
    static let discoveryTimeout: Duration = .seconds(10)
    static let pairingRetry: Duration = .seconds(3)
    static let replyTimeout: Duration = .seconds(8)

    /// One volume send at a time; a drag coalesces into the newest value while one is out.
    private enum VolumeSend { case idle, sending(next: Double?) }

    @ObservationIgnored private let client: HaloLinkClient
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var following: [Task<Void, Never>] = []
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var sender: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var volume = VolumeSend.idle
    @ObservationIgnored private var clipboardReply: CheckedContinuation<LinkItem, Error>?
    @ObservationIgnored private var macNowPlaying: NowPlaying?

    init(defaults: UserDefaults = .standard,
         store: PairingStore = KeychainPairingStore(service: LiveLinkService.keychainService, accessGroup: SharedInbox.groupID)) {
        self.defaults = defaults
        let id = defaults.string(forKey: "linkDeviceID") ?? UUID().uuidString
        defaults.set(id, forKey: "linkDeviceID")
        client = HaloLinkClient(device: LinkDevice(id: id, name: UIDevice.current.name), store: store,
                                inbox: ReceivedFiles.directory)
        pairedMacName = defaults.string(forKey: "pairedMacName")
    }

    private var pairedMacID: String? { defaults.string(forKey: "pairedMacID") }

    private var isConnected: Bool {
        if case .connected = client.state { true } else { false }
    }

    // MARK: Connection

    func start() {
        if following.isEmpty { follow() }
        state = .searching
        client.startDiscovery()
        retry?.cancel()
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.discoveryTimeout)
            guard !Task.isCancelled, let self, state == .searching else { return }
            state = .failed(.macNotFound)   // still browsing: a Mac that turns up later connects by itself
        }
    }

    private func follow() {
        following = [
            Task { [weak self] in
                guard let client = self?.client else { return }
                for await (link, hosts) in Observations({ (client.state, client.hosts) }) { self?.linkChanged(link, hosts) }
            },
            Task { [weak self] in
                guard let client = self?.client else { return }
                for await event in client.events { self?.handle(event) }
            },
            // iOS drops the connection while the app is in the background: look again when it is back.
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
                    guard let self, !isConnected else { continue }
                    start()
                }
            },
        ]
    }

    private func linkChanged(_ link: LinkState, _ hosts: [DiscoveredHost]) {
        switch link {
        case .connected(let mac):
            timeout?.cancel()
            retry?.cancel()
            state = .connected(macName: mac.name)
            pairedMacName = mac.name
            defaults.set(mac.name, forKey: "pairedMacName")
            defaults.set(mac.id, forKey: "pairedMacID")
            pump()
        case .pairing(_, code: nil):
            state = .pairing
        case .pairing:
            break   // a code is only ever shown on the Mac
        case .discovering, .connecting, .idle:
            switch state {
            // Keep saying what is wrong until something real happens; a submitted code is still pairing.
            case .failed(.pairingClosed), .failed(.macNotFound), .failed(.localNetworkDenied): break
            case .pairing where link == .connecting: break
            default: state = link == .idle ? .idle : .searching
            }
            if link == .discovering { knock(hosts) }
        case .failed(let error):
            failed(error)
        }
        if !isConnected { macNowPlaying = nil }
        updateNowPlaying()
    }

    /// A Mac this phone has never paired with (or that forgot it) only shows a code when asked: connect to it.
    /// Paired Macs need nothing: HaloLinkClient connects to them by itself.
    private func knock(_ hosts: [DiscoveredHost]) {
        guard !hosts.contains(where: client.isPaired),
              let host = hosts.first(where: { pairedMacID == nil || $0.id == pairedMacID }) else { return }
        client.connect(to: host)
    }

    private func failed(_ error: HaloLinkError) {
        switch error {
        case .localNetworkDenied:
            state = .failed(.localNetworkDenied)
            return
        case .pairingFailed:
            break   // wrong code (pair() throws it); ask again at once so the Mac shows a fresh code
        case .notPaired, .pairingLocked, .busy:
            state = .failed(.pairingClosed)
        default:
            if state != .failed(.pairingClosed) { state = .failed(.macNotFound) }
        }
        // Look again shortly: the Mac may open pairing, come back or free up.
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: error == .pairingFailed ? .zero : Self.pairingRetry)
            if !Task.isCancelled { self?.client.startDiscovery() }
        }
    }

    func pair(code: String) async throws {
        guard case .pairing(_, code: nil) = client.state else { throw LinkError.notConnected }
        client.submitPairingCode(code)
        for await link in Observations({ self.client.state }) {
            switch link {
            case .connected:
                linkChanged(link, client.hosts)   // now, so the caller reads the new pairedMacName
                return
            case .failed(.pairingFailed): throw LinkError.wrongCode
            case .failed, .idle, .discovering: throw LinkError.notConnected
            case .connecting, .pairing: continue
            }
        }
        throw LinkError.notConnected
    }

    func forgetMac() {
        if let id = pairedMacID { try? client.forget(hostID: id) }
        client.disconnect()
        pairedMacName = nil
        defaults.removeObject(forKey: "pairedMacName")
        defaults.removeObject(forKey: "pairedMacID")
        start()
    }

    // MARK: Transfers

    func send(items: [SendItem]) async {
        for item in items {
            transfers.insert(Transfer(id: UUID(), name: item.name, kind: item.kind, direction: .toMac,
                                      byteCount: item.byteCount, state: .waiting, date: .now, item: item), at: 0)
        }
        pump()
    }

    /// Sends waiting items oldest first, one at a time, while connected.
    private func pump() {
        guard sender == nil, isConnected else { return }
        sender = Task { [weak self] in
            while let self, isConnected,
                  let next = transfers.last(where: { $0.direction == .toMac && $0.state == .waiting }) {
                await deliver(next)
            }
            self?.sender = nil
        }
    }

    private func deliver(_ transfer: Transfer) async {
        setState(.inProgress(0), of: transfer.id)
        do {
            switch transfer.item {
            case .file(let url): try await client.sendFile(at: url, id: transfer.id)
            case .text(let text): try await client.send(.text(text))
            case .link(let url): try await client.send(.url(url))
            case nil: throw LinkError.notConnected
            }
            setState(.done, of: transfer.id)
        } catch {
            setState(.failed, of: transfer.id)
        }
    }

    func removeTransfer(id: Transfer.ID) {
        if let transfer = transfers.first(where: { $0.id == id }), case .inProgress = transfer.state {
            Task { await client.cancelTransfer(id) }
        }
        transfers.removeAll { $0.id == id }
    }

    private func setState(_ new: Transfer.State, of id: Transfer.ID) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        transfers[index].state = new
    }

    /// Progress both ways. A file from the Mac appears on its first event and gets its URL when verified.
    private func progress(_ event: HaloLinkTransfer) {
        let fraction = { (bytes: Int64) in event.size > 0 ? min(Double(bytes) / Double(event.size), 1) : 1 }
        if !transfers.contains(where: { $0.id == event.id }), event.direction == .receiving {
            transfers.insert(Transfer(id: event.id, name: event.name, kind: SendItem.file(URL(filePath: event.name)).kind,
                                      direction: .fromMac, byteCount: event.size, state: .inProgress(0), date: .now, item: nil), at: 0)
        }
        guard let index = transfers.firstIndex(where: { $0.id == event.id }) else { return }
        switch event.state {
        case .running(let bytes):
            transfers[index].state = .inProgress(fraction(bytes))
        case .finished(let url?):
            transfers[index].item = .file(url)
            transfers[index].state = .inProgress(1)
            // A small file can arrive within one update; HomeModel opens the incoming sheet only for an
            // unfinished one, so .done lands a moment later.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                self?.setState(.done, of: event.id)
            }
        case .finished(nil):
            break   // sending: deliver() marks it done
        case .failed:
            if event.direction == .receiving { transfers[index].state = .failed }
        }
    }

    // MARK: Events

    private func handle(_ event: LinkEvent) {
        switch event {
        case .transfer(let transfer):
            progress(transfer)
        case .clipboard(let item):
            clipboardReply?.resume(returning: item)
            clipboardReply = nil
        case .clipboardRequested:
            // Only while in front, and only what the person put there; reading may show the paste prompt.
            guard UIApplication.shared.applicationState == .active, let content = readClipboard() else { return }
            Task { try? await client.sendClipboard(Self.item(content)) }
        case .nowPlaying(let now):
            macNowPlaying = now
            updateNowPlaying()
        case .file, .shared:
            break   // files arrive through .transfer; the Mac never shares text
        }
    }

    // MARK: Clipboard

    func sendClipboard() async throws {
        guard let content = readClipboard() else { throw LinkError.clipboardEmpty }
        try await reply { try await self.client.sendClipboard(Self.item(content)) }
    }

    func fetchMacClipboard() async throws -> ClipboardContent {
        guard isConnected else { throw LinkError.notConnected }
        clipboardReply?.resume(throwing: LinkError.macDidNotRespond)
        clipboardReply = nil
        let wait = Task { [weak self] in
            try? await Task.sleep(for: Self.replyTimeout)
            guard !Task.isCancelled else { return }
            self?.clipboardReply?.resume(throwing: LinkError.macDidNotRespond)
            self?.clipboardReply = nil
        }
        defer { wait.cancel() }
        let item = try await withCheckedThrowingContinuation { continuation in
            clipboardReply = continuation
            Task {
                do { try await client.requestClipboard() } catch {
                    clipboardReply?.resume(throwing: LinkError.notConnected)
                    clipboardReply = nil
                }
            }
        }
        switch item {
        case .text(let text) where text.isEmpty: throw LinkError.clipboardEmpty   // the Mac's "nothing there"
        case .text(let text): return .text(text)
        case .url(let url): return .link(url)
        case .image(let data, _): return .image(data)
        }
    }

    private static func pasteboard() -> ClipboardContent? {
        let board = UIPasteboard.general
        // `has...` checks do not read, so they never raise the paste prompt.
        if board.hasURLs, let url = board.url { return .link(url) }
        if board.hasStrings, let text = board.string, !text.isEmpty { return .text(text) }
        if board.hasImages, let data = board.image?.pngData() { return .image(data) }
        return nil
    }

    private static func item(_ content: ClipboardContent) -> LinkItem {
        switch content {
        case .text(let text): .text(text)
        case .link(let url): .url(url)
        case .image(let data): .image(data, type: "public.png")
        }
    }

    // MARK: Media and actions

    func media(_ command: MediaCommand) async throws {
        switch command {
        case .previous: try await reply { try await self.client.send(.previous) }
        case .togglePlayPause: try await reply { try await self.client.send(.playPause) }
        case .next: try await reply { try await self.client.send(.next) }
        case .seek(let time): try await reply { try await self.client.send(.seek(seconds: time)) }
        case .setVolume(let level): try await setVolume(level)
        }
    }

    /// A slider drag sends many values: one goes out, the newest waits, the ones in between are dropped.
    private func setVolume(_ level: Double) async throws {
        if case .sending = volume { volume = .sending(next: level); return }
        volume = .sending(next: level)
        defer { volume = .idle }
        while case .sending(let next?) = volume {
            volume = .sending(next: nil)
            try await reply { try await self.client.send(.volume(next)) }
        }
    }

    func action(_ action: MacAction) async throws {
        switch action {
        case .lock: try await reply { try await self.client.perform(.lock) }
        case .timer(let seconds, let label): try await reply { try await self.client.perform(.timer(seconds: seconds, label: label)) }
        case .focus(let on):
            try await reply { try await self.client.perform(.focus(on: on)) }
            focus = on ? .on : .off   // the Mac said it did it
        }
    }

    /// Maps HaloLink's errors onto the app's.
    private func reply(_ work: () async throws -> Void) async throws {
        guard isConnected else { throw LinkError.notConnected }
        do {
            try await work()
        } catch HaloLinkError.rejected {
            throw LinkError.rejected
        } catch HaloLinkError.notConnected {
            throw LinkError.notConnected
        } catch {
            throw LinkError.macDidNotRespond
        }
    }

    // MARK: Now Playing

    /// The Mac pushes only on change; the position moves on here once a second while playing.
    private func updateNowPlaying() {
        clock?.cancel()
        guard isConnected else { nowPlaying = .unavailable; return }
        guard let now = macNowPlaying else { nowPlaying = .nothingPlaying; return }
        let elapsed = now.position + (now.isPlaying ? Date.now.timeIntervalSince(now.asOf) : 0)
        nowPlaying = .track(NowPlayingTrack(
            title: now.title, artist: now.artist, artwork: now.artwork, duration: now.duration,
            elapsed: now.duration > 0 ? min(max(elapsed, 0), now.duration) : max(elapsed, 0),
            playback: now.isPlaying ? .playing : .paused, volume: now.volume ?? 0.5))
        guard now.isPlaying else { return }
        clock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.updateNowPlaying() }
        }
    }
}
