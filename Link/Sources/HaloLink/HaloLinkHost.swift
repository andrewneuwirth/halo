import Foundation
import Network
import Observation

/// What the phone asks the Mac to do. The package never does these itself: return whether you did.
@MainActor
public protocol HaloLinkHostDelegate: AnyObject {
    func haloLink(_ host: HaloLinkHost, perform command: MediaCommand, from peer: LinkDevice) async -> Bool
    func haloLink(_ host: HaloLinkHost, perform action: MacAction, from peer: LinkDevice) async -> Bool
}

/// The Mac side: advertises over Bonjour, pairs phones with a 6-digit code, serves one phone at a time.
@MainActor @Observable
public final class HaloLinkHost {
    public private(set) var state: LinkState = .idle
    /// The listening port, once started.
    public private(set) var port: UInt16?
    @ObservationIgnored public weak var delegate: HaloLinkHostDelegate?
    /// Turn off to refuse phones that are not paired yet, so nobody on the network can make a code appear.
    @ObservationIgnored public var acceptsNewDevices = true
    public let events: AsyncStream<LinkEvent>

    private let device: LinkDevice
    private let store: PairingStore
    private let inbox: URL
    private let eventSink: AsyncStream<LinkEvent>.Continuation

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var pairing: (channel: Channel, peer: LinkDevice, code: String)?
    @ObservationIgnored private var failure: LinkError?
    @ObservationIgnored private var handshakes = 0
    @ObservationIgnored private var wrongCodes = 0
    @ObservationIgnored private var lastNowPlaying: NowPlaying?
    /// Changes on every start and stop, so a handshake that outlives one cannot join the next.
    @ObservationIgnored private var run = UUID()

    /// `inbox` is where received files land (unfinished ones wait in `inbox/.partial`).
    public init(device: LinkDevice, store: PairingStore, inbox: URL) {
        self.device = device
        self.store = store
        self.inbox = inbox
        (events, eventSink) = AsyncStream.makeStream()
    }

    /// Starts listening; returns once the port is open. `advertise: false` skips Bonjour (tests).
    public func start(port: UInt16 = 0, advertise: Bool = true) async throws {
        stop()
        let listener = try NWListener(using: Wire.parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        if advertise {
            var txt = NWTXTRecord()
            txt["id"] = device.id
            txt["name"] = device.name
            txt["v"] = String(HaloLink.protocolVersion)
            listener.service = NWListener.Service(name: device.name, type: HaloLink.serviceType, txtRecord: txt)
        }
        let run = run
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection, run) }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            // The handler is serial and replaces itself, so the continuation resumes once.
            listener.stateUpdateHandler = { [weak self] state in
                let result: Result<Void, Error>
                switch state {
                case .ready: result = .success(())
                case .failed(let error): result = .failure(LinkError.network(error.localizedDescription))
                default: return
                }
                listener.stateUpdateHandler = { [weak self] state in
                    guard case .failed(let error) = state else { return }
                    Task { @MainActor in self?.listenerFailed(.network(error.localizedDescription), run) }
                }
                continuation.resume(with: result)
            }
            listener.start(queue: .main)
        }
        guard run == self.run else { return listener.cancel() }
        self.listener = listener
        self.port = listener.port?.rawValue
        updateState()
    }

    public func stop() {
        run = UUID()
        listener?.cancel()
        listener = nil
        port = nil
        failure = nil
        wrongCodes = 0
        pairing?.channel.cancel()
        pairing = nil
        disconnect()
    }

    /// Drops the connected phone; it stays paired.
    public func disconnect() {
        session?.close()
        session = nil
        updateState()
    }

    /// Dismisses the code on screen and refuses that phone.
    public func cancelPairing() {
        pairing?.channel.cancel()
    }

    /// Unpairs: the phone must enter a new code next time.
    public func forget(peerID: String) throws {
        try store.setKey(nil, for: peerID)
        if session?.peer.id == peerID { disconnect() }
    }

    // MARK: To the phone

    /// Streams the file to the phone; returns once the phone has verified its checksum.
    public func sendFile(at url: URL, id: UUID = UUID()) async throws {
        try await live().sendFile(at: url, id: id)
    }

    public func cancelTransfer(_ id: UUID) async {
        await session?.cancel(id)
    }

    public func sendClipboard(_ item: LinkItem) async throws {
        try await live().send(.clipboard(item))
    }

    /// The phone answers with a `.clipboard` event, if its app is in front.
    public func requestClipboard() async throws {
        try await live().send(.clipboardRequest)
    }

    /// Remembers the state and pushes it to the phone now, and again whenever one connects.
    public func pushNowPlaying(_ nowPlaying: NowPlaying?) async {
        lastNowPlaying = nowPlaying
        try? await session?.send(.nowPlaying(nowPlaying))
    }

    // MARK: Connections

    private func live() throws -> Session {
        guard let session else { throw LinkError.notConnected }
        return session
    }

    private func updateState() {
        if let pairing { state = .pairing(pairing.peer, code: pairing.code) }
        else if let session { state = .connected(session.peer) }
        else if let failure { state = .failed(failure) }
        else { state = listener == nil ? .idle : .discovering }
    }

    private func listenerFailed(_ error: LinkError, _ run: UUID) {
        guard run == self.run else { return }
        stop()
        failure = error
        updateState()
    }

    private func accept(_ connection: NWConnection, _ run: UUID) {
        // Unauthenticated connections are capped and timed out.
        guard run == self.run, handshakes < 8 else { return connection.cancel() }
        handshakes += 1
        let channel = Channel(connection)
        Task {
            let watchdog = Task {
                try await Task.sleep(for: Wire.handshakeTimeout)
                channel.cancel()
            }
            defer {
                watchdog.cancel()
                handshakes -= 1
            }
            do {
                try await channel.start()
                let peer = try await Handshake.host(channel, device: device, store: store) { [weak self] peer in
                    await self?.beginPairing(peer, channel, run) ?? .failure(.notConnected)
                }
                guard run == self.run else { return channel.cancel() }
                if pairing?.channel === channel {
                    pairing = nil
                    wrongCodes = 0
                }
                adopt(Session(peer: peer, channel: channel, inbox: inbox, events: eventSink))
            } catch {
                channel.cancel()
                guard pairing?.channel === channel else { return }
                pairing = nil
                if (error as? LinkError) == .pairingFailed { wrongCodes += 1 }
                updateState()
            }
        }
    }

    private func beginPairing(_ peer: LinkDevice, _ channel: Channel, _ run: UUID) -> Result<String, LinkError> {
        guard run == self.run, acceptsNewDevices else { return .failure(.notPaired) }
        // A code is good for one try, and five wrong tries stop pairing until the next start().
        guard wrongCodes < 5 else { return .failure(.pairingLocked) }
        guard pairing == nil else { return .failure(.busy) }
        let code = String(format: "%06d", Int.random(in: 0..<1_000_000))
        pairing = (channel, peer, code)
        updateState()
        return .success(code)
    }

    private func adopt(_ session: Session) {
        self.session?.close()
        self.session = session
        updateState()
        Task {
            if let lastNowPlaying { try? await session.send(.nowPlaying(lastNowPlaying)) }
            // One at a time, in order; the phone's call returns when the delegate has answered.
            let requests = Task {
                for await message in session.inbound {
                    switch message {
                    case .mediaCommand(let id, let command):
                        let done = await delegate?.haloLink(self, perform: command, from: session.peer) ?? false
                        try? await session.send(.ack(id: id, error: done ? nil : .rejected))
                    case .action(let id, let action):
                        let done = await delegate?.haloLink(self, perform: action, from: session.peer) ?? false
                        try? await session.send(.ack(id: id, error: done ? nil : .rejected))
                    default:
                        break
                    }
                }
            }
            _ = await session.run()
            requests.cancel()
            if self.session === session {
                self.session = nil
                updateState()
            }
        }
    }
}
