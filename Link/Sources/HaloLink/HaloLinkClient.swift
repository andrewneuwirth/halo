import Foundation
import Network
import Observation

/// The iPhone side: finds Macs over Bonjour, pairs with a typed code, then talks to one Mac.
@MainActor @Observable
public final class HaloLinkClient {
    public private(set) var state: LinkState = .idle
    /// Macs on the network right now, by name.
    public private(set) var hosts: [DiscoveredHost] = []
    /// What the connected Mac is playing.
    public private(set) var nowPlaying: NowPlaying?
    /// Connect to a paired Mac as soon as it is found, and again after the connection drops.
    @ObservationIgnored public var autoConnect = true
    public let events: AsyncStream<LinkEvent>

    private let device: LinkDevice
    private let store: PairingStore
    private let inbox: URL
    private let eventSink: AsyncStream<LinkEvent>.Continuation

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var channel: Channel?
    @ObservationIgnored private var codeEntry: CheckedContinuation<String, Error>?
    /// Changes on every connect and disconnect, so an older attempt cannot write state.
    @ObservationIgnored private var attempt = UUID()

    /// `inbox` is where received files land (unfinished ones wait in `inbox/.partial`).
    public init(device: LinkDevice, store: PairingStore, inbox: URL) {
        self.device = device
        self.store = store
        self.inbox = inbox
        (events, eventSink) = AsyncStream.makeStream()
    }

    // MARK: Finding and connecting

    public func startDiscovery() {
        browser?.cancel()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: HaloLink.serviceType, domain: nil), using: Wire.parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let hosts = results.compactMap(DiscoveredHost.init).sorted { $0.name < $1.name }
            Task { @MainActor in self?.found(hosts, from: browser) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let error):
                Task { @MainActor in self?.browserFailed(.network(error.localizedDescription), browser) }
            // Local Network turned off: the browser waits with a policy denial instead of failing.
            case .waiting(.dns(let code)) where code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied):
                Task { @MainActor in self?.browserFailed(.localNetworkDenied, browser) }
            default:
                break
            }
        }
        browser.start(queue: .main)
        self.browser = browser
        if session == nil, channel == nil { state = .discovering }
    }

    /// Stops browsing and drops the connection.
    public func stop() {
        browser?.cancel()
        browser = nil
        hosts = []
        disconnect()
    }

    /// Connects, pairing first if this Mac is new: then `state` becomes `.pairing` and waits for `submitPairingCode`.
    public func connect(to host: DiscoveredHost) {
        disconnect()
        state = .connecting
        let attempt = attempt
        Task { await run(host, attempt) }
    }

    /// The code the Mac is showing. A wrong one ends in `.failed(.pairingFailed)`; connect again for a new code.
    public func submitPairingCode(_ code: String) {
        guard codeEntry != nil else { return }
        state = .connecting
        resolveCode(.success(code.filter(\.isNumber)))
    }

    /// Drops the connection (or the attempt); the Mac stays paired.
    public func disconnect() {
        attempt = UUID()
        resolveCode(.failure(LinkError.cancelled))
        channel?.cancel()
        channel = nil
        session = nil
        nowPlaying = nil
        state = browser == nil ? .idle : .discovering
    }

    public func isPaired(_ host: DiscoveredHost) -> Bool {
        (try? store.key(for: host.id)) != nil
    }

    /// Unpairs: the next connection asks for a new code.
    public func forget(hostID: String) throws {
        try store.setKey(nil, for: hostID)
        if session?.peer.id == hostID { disconnect() }
    }

    // MARK: To the Mac

    /// Streams a file (a photo is a file) to the Mac; returns once the Mac has verified its checksum.
    public func sendFile(at url: URL, id: UUID = UUID()) async throws {
        try await live().sendFile(at: url, id: id)
    }

    public func cancelTransfer(_ id: UUID) async {
        await session?.cancel(id)
    }

    /// Sends text or a link.
    public func send(_ item: LinkItem) async throws {
        try await live().send(.share(item))
    }

    public func sendClipboard(_ item: LinkItem) async throws {
        try await live().send(.clipboard(item))
    }

    /// The Mac answers with a `.clipboard` event.
    public func requestClipboard() async throws {
        try await live().send(.clipboardRequest)
    }

    /// Returns once the Mac has done it; throws `.rejected` if it would not.
    public func send(_ command: MediaCommand) async throws {
        let id = UUID()
        try await live().request(id, .mediaCommand(id: id, command))
    }

    /// Returns once the Mac has done it; throws `.rejected` if it would not.
    public func perform(_ action: MacAction) async throws {
        let id = UUID()
        try await live().request(id, .action(id: id, action))
    }

    // MARK: Connection

    private func live() throws -> Session {
        guard let session else { throw LinkError.notConnected }
        return session
    }

    private func found(_ hosts: [DiscoveredHost], from browser: NWBrowser) {
        guard browser === self.browser else { return }
        self.hosts = hosts
        connectIfWanted()
    }

    private func browserFailed(_ error: LinkError, _ browser: NWBrowser) {
        guard browser === self.browser else { return }
        self.browser = nil
        hosts = []
        if session == nil, channel == nil { state = .failed(error) }
    }

    private func connectIfWanted() {
        guard autoConnect, state == .discovering, let host = hosts.first(where: isPaired) else { return }
        connect(to: host)
    }

    private func run(_ host: DiscoveredHost, _ attempt: UUID) async {
        var reason: LinkError
        var wasConnected = false
        do {
            let key = try store.key(for: host.id)
            var session: Session
            do {
                session = try await open(host, key: key, attempt)
            } catch LinkError.notPaired where key != nil {
                // The Mac forgot this phone: pair again. The old key is only replaced if that succeeds.
                session = try await open(host, key: nil, attempt)
            }
            guard attempt == self.attempt else { return session.close() }
            self.session = session
            wasConnected = true
            state = .connected(session.peer)
            let updates = Task {
                for await message in session.inbound {
                    guard case .nowPlaying(let nowPlaying) = message, attempt == self.attempt else { continue }
                    self.nowPlaying = nowPlaying
                    eventSink.yield(.nowPlaying(nowPlaying))
                }
            }
            reason = await session.run()
            updates.cancel()
        } catch {
            reason = (error as? LinkError) ?? .network(error.localizedDescription)
        }
        guard attempt == self.attempt else { return }
        channel = nil
        session = nil
        nowPlaying = nil
        if wasConnected, browser != nil {
            state = .discovering
            // shortcut: one fixed 2 s pause before reconnecting, no backoff; add one if a flapping Mac ever matters.
            try? await Task.sleep(for: .seconds(2))
            if attempt == self.attempt { connectIfWanted() }
        } else {
            state = .failed(reason)
        }
    }

    private func open(_ host: DiscoveredHost, key: Data?, _ attempt: UUID) async throws -> Session {
        guard attempt == self.attempt else { throw LinkError.cancelled }
        let channel = Channel(NWConnection(to: host.endpoint, using: Wire.parameters))
        self.channel = channel
        do {
            try await channel.start()
            let peer = try await Handshake.client(channel, device: device, store: store, key: key) { [weak self] peer in
                guard let self else { throw LinkError.cancelled }
                return try await self.askForCode(peer, attempt)
            }
            return Session(peer: peer, channel: channel, inbox: inbox, events: eventSink)
        } catch {
            channel.cancel()
            throw error
        }
    }

    private func askForCode(_ peer: LinkDevice, _ attempt: UUID) async throws -> String {
        guard attempt == self.attempt else { throw LinkError.cancelled }
        state = .pairing(peer, code: nil)
        // The Mac gives up after the same time.
        let timeout = Task {
            try await Task.sleep(for: Wire.handshakeTimeout)
            if attempt == self.attempt { resolveCode(.failure(LinkError.timeout)) }
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { codeEntry = $0 }
    }

    private func resolveCode(_ result: Result<String, Error>) {
        codeEntry?.resume(with: result)
        codeEntry = nil
    }
}
