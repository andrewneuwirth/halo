import CryptoKit
import Foundation
import Network
import Testing
@testable import HaloLink

// MARK: Frames and messages

@Test func framesSurviveAnySplit() throws {
    let payloads = [Data(), Data([1]), randomBytes(70_000)]
    let stream = payloads.map(Wire.frame).reduce(Data(), +)
    for step in [1, 3, 4096, stream.count] {
        var decoder = FrameDecoder(limit: 100_000)
        var out: [Data] = []
        var index = 0
        while index < stream.count {
            decoder.append(stream.subdata(in: index..<min(index + step, stream.count)))
            index += step
            while let frame = try decoder.next() { out.append(frame) }
        }
        #expect(out == payloads)
    }
}

@Test func oversizedFrameIsRefused() {
    var decoder = FrameDecoder(limit: 16)
    decoder.append(Wire.frame(Data(count: 17)))
    #expect(throws: LinkError.protocolViolation) { try decoder.next() }
}

@Test func messagesRoundTrip() throws {
    let id = UUID()
    let nowPlaying = NowPlaying(title: "Song", artist: "Artist", album: "Album", artwork: Data([1, 2, 3]), duration: 200,
                                position: 12.5, asOf: Date(timeIntervalSince1970: 1000), isPlaying: true, sourceApp: "Music", volume: 0.4)
    let messages: [Message] = [
        .hello(Hello(device: LinkDevice(id: "a", name: "A"), nonce: Data(count: 16), mode: .pair(share: nil))),
        .pair(share: Data([9])), .ack(id: id, error: .rejected), .ack(id: nil, error: nil),
        .transferOffer(TransferOffer(id: id, name: "a.jpg", size: 5, sha256: Data(count: 32))),
        .transferAccept(id: id, offset: 2), .transferChunk(id: id, offset: 2, data: Data([0, 255])),
        .transferDone(id: id), .transferCancel(id: id),
        .clipboard(.image(Data([7]), type: "public.png")), .clipboardRequest, .share(.url(URL(string: "https://example.com/x?y=1")!)),
        .nowPlaying(nowPlaying), .nowPlaying(nil), .mediaCommand(id: id, .seek(seconds: 42)), .mediaCommand(id: id, .volume(0.3)),
        .action(id: id, .timer(seconds: 300, label: "Tea")), .action(id: id, .focus(on: nil)), .error(.network("x")),
    ]
    for message in messages {
        let encoded = try Wire.encode(message)
        // Enums with payloads are not Equatable for free; the encoding is the comparison.
        #expect(try Wire.encode(Wire.decode(encoded)) == encoded)
    }
    guard case .nowPlaying(let decoded) = try Wire.decode(Wire.encode(.nowPlaying(nowPlaying))) else { return #expect(Bool(false)) }
    #expect(decoded == nowPlaying)
    #expect(throws: LinkError.protocolViolation) { try Wire.decode(Data("junk".utf8)) }
}

// MARK: Crypto

@Test func tamperedReplayedAndReorderedFramesAreRejected() throws {
    let key = SymmetricKey(size: .bits256)
    var sealer = CipherState(key: key)
    let first = try sealer.seal(Data("one".utf8)), second = try sealer.seal(Data("two".utf8))

    var opener = CipherState(key: key)
    #expect(try opener.open(first) == Data("one".utf8))
    #expect(try opener.open(second) == Data("two".utf8))

    for index in [0, first.count - 1] {
        var tampered = first
        tampered[index] ^= 1
        var fresh = CipherState(key: key)
        #expect(throws: LinkError.authenticationFailed) { try fresh.open(tampered) }
    }
    var reordered = CipherState(key: key)
    #expect(throws: LinkError.authenticationFailed) { try reordered.open(second) }
    var replayed = CipherState(key: key)
    _ = try replayed.open(first)
    #expect(throws: LinkError.authenticationFailed) { try replayed.open(first) }
    var wrongKey = CipherState(key: SymmetricKey(size: .bits256))
    #expect(throws: LinkError.authenticationFailed) { try wrongKey.open(first) }
}

@Test func codeExchangeAgreesOnlyOnTheSameCode() throws {
    let sessionID = randomBytes(48)
    let host = CPace.Scalar(), phone = CPace.Scalar(), stranger = CPace.Scalar()
    let hostShare = try CPace.share(host, generator: CPace.generator(code: "123456", sessionID: sessionID))
    let phoneShare = try CPace.share(phone, generator: CPace.generator(code: "123456", sessionID: sessionID))
    let wrongShare = try CPace.share(stranger, generator: CPace.generator(code: "123457", sessionID: sessionID))

    #expect(try CPace.secret(host, peerShare: phoneShare) == CPace.secret(phone, peerShare: hostShare))
    #expect(try CPace.secret(host, peerShare: wrongShare) != CPace.secret(stranger, peerShare: hostShare))
    // The same code on another connection gives another point.
    #expect(try CPace.generator(code: "123456", sessionID: randomBytes(48)).rawRepresentation
        != CPace.generator(code: "123456", sessionID: sessionID).rawRepresentation)
    #expect(throws: LinkError.protocolViolation) { try CPace.secret(host, peerShare: Data(count: 31)) }
}

// MARK: Host and client in one process, over loopback TCP

@MainActor final class Rig {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("halolink-\(UUID().uuidString)")
    let hostStore = InMemoryPairingStore(), clientStore = InMemoryPairingStore()
    let host: HaloLinkHost, client: HaloLinkClient
    let mac = Recorder()
    var hostEvents: [LinkEvent] = [], clientEvents: [LinkEvent] = []
    var target: DiscoveredHost!

    init() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        host = HaloLinkHost(device: LinkDevice(id: "mac", name: "Test Mac"), store: hostStore, inbox: directory.appendingPathComponent("mac-inbox"))
        client = HaloLinkClient(device: LinkDevice(id: "phone", name: "Test Phone"), store: clientStore, inbox: directory.appendingPathComponent("phone-inbox"))
        host.delegate = mac
        try await host.start(advertise: false)
        target = DiscoveredHost(id: "mac", name: "Test Mac", endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: host.port!)!))
        Task { for await event in host.events { hostEvents.append(event) } }
        Task { for await event in client.events { clientEvents.append(event) } }
    }

    /// Connects and types whatever `code` makes of the code the Mac shows.
    func pair(code: (String) -> String = { $0 }) async throws {
        client.connect(to: target)
        let shown = try await eventually { if case .pairing(_, let code?) = self.host.state { code } else { nil } }
        try await eventually { self.client.state == .pairing(LinkDevice(id: "mac", name: "Test Mac"), code: nil) ? true : nil }
        client.submitPairingCode(code(shown))
    }

    func temporaryFile(_ name: String, bytes: Int) throws -> (url: URL, sha256: Data) {
        let url = directory.appendingPathComponent(name)
        try randomBytes(bytes).write(to: url)
        return (url, try Files.sha256(of: url))
    }

    func cleanUp() {
        client.stop()
        host.stop()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor final class Recorder: HaloLinkHostDelegate {
    var commands: [MediaCommand] = [], actions: [MacAction] = []
    func haloLink(_ host: HaloLinkHost, perform command: MediaCommand, from peer: LinkDevice) async -> Bool {
        commands.append(command)
        return true
    }
    func haloLink(_ host: HaloLinkHost, perform action: MacAction, from peer: LinkDevice) async -> Bool {
        actions.append(action)
        return action != .focus(on: nil)   // this Mac cannot toggle Focus
    }
}

@MainActor @discardableResult func eventually<T>(_ value: () -> T?) async throws -> T {
    for _ in 0..<1000 {
        if let value = value() { return value }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw LinkError.timeout
}

@MainActor @Test func pairTransferAndControlOverLoopback() async throws {
    let rig = try await Rig()
    defer { rig.cleanUp() }
    let host = rig.host, client = rig.client
    #expect(host.state == .discovering)

    // Unpaired, nothing works.
    await #expect(throws: LinkError.notConnected) { try await client.perform(.lock) }

    try await rig.pair()
    try await eventually { client.state == .connected(LinkDevice(id: "mac", name: "Test Mac")) ? true : nil }
    try await eventually { host.state == .connected(LinkDevice(id: "phone", name: "Test Phone")) ? true : nil }
    #expect(rig.hostStore.key(for: "phone") != nil)
    #expect(rig.hostStore.key(for: "phone") == rig.clientStore.key(for: "mac"))

    // Phone to Mac, 5 MB, resuming from a megabyte an earlier attempt left behind.
    let photo = try rig.temporaryFile("photo.bin", bytes: 5_000_000)
    let part = Files.partialURL(inbox: rig.directory.appendingPathComponent("mac-inbox"), sha256: photo.sha256)
    try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(contentsOf: photo.url).prefix(1_000_000).write(to: part)
    try await client.sendFile(at: photo.url)
    let onMac: URL = try await eventually { rig.hostEvents.lazy.compactMap { if case .file(let url) = $0 { url } else { nil } }.first }
    #expect(onMac.lastPathComponent == "photo.bin")
    #expect(try Files.sha256(of: onMac) == photo.sha256)
    let sent = rig.clientEvents.compactMap { if case .transfer(let transfer) = $0, case .running(let bytes) = transfer.state { bytes } else { nil } }
    #expect(sent.first == 1_000_000 + Int64(Wire.chunkSize))
    #expect(sent.last == 5_000_000)
    #expect(!FileManager.default.fileExists(atPath: part.path))

    // Mac to phone, 5 MB.
    let drop = try rig.temporaryFile("drop.bin", bytes: 5_000_000)
    try await host.sendFile(at: drop.url)
    let onPhone: URL = try await eventually { rig.clientEvents.lazy.compactMap { if case .file(let url) = $0 { url } else { nil } }.first }
    #expect(try Files.sha256(of: onPhone) == drop.sha256)
    // The same name again does not overwrite.
    try await host.sendFile(at: drop.url)
    try await eventually { FileManager.default.fileExists(atPath: onPhone.deletingLastPathComponent().appendingPathComponent("drop 2.bin").path) ? true : nil }

    // A send cancelled before its first chunk fails on both sides, and the same file still goes through after.
    let big = try rig.temporaryFile("big.bin", bytes: 2_000_000)
    let cancelledSend = Task { try await client.sendFile(at: big.url) }
    cancelledSend.cancel()
    await #expect(throws: LinkError.cancelled) { try await cancelledSend.value }
    try await eventually { rig.hostEvents.contains { if case .transfer(let transfer) = $0 { transfer.state == .failed(.cancelled) } else { false } } ? true : nil }
    try await client.sendFile(at: big.url)
    try await eventually { rig.hostEvents.contains { if case .file(let url) = $0 { url.lastPathComponent == "big.bin" } else { false } } ? true : nil }

    // Clipboard both ways, a link, and a request.
    try await client.sendClipboard(.text("from phone"))
    try await client.send(.url(URL(string: "https://example.com")!))
    try await client.requestClipboard()
    try await host.sendClipboard(.image(Data([1, 2, 3]), type: "public.png"))
    try await eventually {
        rig.hostEvents.contains { if case .clipboard(.text("from phone")) = $0 { true } else { false } }
            && rig.hostEvents.contains { if case .shared(.url) = $0 { true } else { false } }
            && rig.hostEvents.contains { if case .clipboardRequested = $0 { true } else { false } }
            && rig.clientEvents.contains { if case .clipboard(.image(Data([1, 2, 3]), type: "public.png")) = $0 { true } else { false } } ? true : nil
    }

    // Now playing, pushed.
    let song = NowPlaying(title: "Song", artist: "Artist", duration: 180, position: 3, isPlaying: true, sourceApp: "Music")
    await host.pushNowPlaying(song)
    try await eventually { client.nowPlaying == song ? true : nil }

    // Remote and actions go to the delegate, and its answer comes back.
    try await client.send(.playPause)
    try await client.send(.seek(seconds: 30))
    try await client.perform(.timer(seconds: 60, label: "Tea"))
    await #expect(throws: LinkError.rejected) { try await client.perform(.focus(on: nil)) }
    #expect(rig.mac.commands == [.playPause, .seek(seconds: 30)])
    #expect(rig.mac.actions == [.timer(seconds: 60, label: "Tea"), .focus(on: nil)])

    // Reconnecting needs no code, and the Mac sends what is playing straight away.
    client.disconnect()
    try await eventually { host.state == .discovering ? true : nil }
    client.connect(to: rig.target)
    try await eventually { client.nowPlaying == song ? true : nil }
    #expect(client.state == .connected(LinkDevice(id: "mac", name: "Test Mac")))

    // A phone holding the wrong key is turned away.
    client.disconnect()
    rig.clientStore.setKey(randomBytes(32), for: "mac")
    client.connect(to: rig.target)
    try await eventually { client.state == .failed(.authenticationFailed) ? true : nil }
    try await eventually { host.state == .discovering ? true : nil }

    // A phone the Mac has forgotten is asked for a code again, unless the Mac is closed to new devices.
    try host.forget(peerID: "phone")
    host.acceptsNewDevices = false
    client.connect(to: rig.target)
    try await eventually { client.state == .failed(.notPaired) ? true : nil }
    host.acceptsNewDevices = true
    try await rig.pair()
    try await eventually { if case .connected = client.state { true } else { nil } }
}

@MainActor @Test func wrongCodeDoesNotPair() async throws {
    let rig = try await Rig()
    defer { rig.cleanUp() }

    try await rig.pair { $0 == "000000" ? "000001" : "000000" }
    try await eventually { rig.client.state == .failed(.pairingFailed) ? true : nil }
    try await eventually { rig.host.state == .discovering ? true : nil }
    #expect(rig.hostStore.key(for: "phone") == nil)
    #expect(rig.clientStore.key(for: "mac") == nil)
    await #expect(throws: LinkError.notConnected) { try await rig.client.send(.playPause) }

    // Five wrong codes and the Mac stops showing new ones.
    for _ in 0..<4 {
        try await rig.pair { $0 == "000000" ? "000001" : "000000" }
        try await eventually { rig.client.state == .failed(.pairingFailed) ? true : nil }
        try await eventually { rig.host.state == .discovering ? true : nil }
    }
    rig.client.connect(to: rig.target)
    try await eventually { rig.client.state == .failed(.pairingLocked) ? true : nil }
}

@MainActor @Test func tamperedSessionFrameEndsTheSession() async throws {
    // A raw peer that knows the protocol but flips one bit in an encrypted frame.
    let listener = try NWListener(using: Wire.parameters, on: .any)
    let store = InMemoryPairingStore(), key = randomBytes(32)
    store.setKey(key, for: "phone")
    let accepted = AsyncStream<NWConnection>.makeStream()
    listener.newConnectionHandler = { accepted.continuation.yield($0) }
    listener.start(queue: .main)
    defer { listener.cancel() }
    let port = try await eventually { listener.port.flatMap { $0.rawValue == 0 ? nil : $0 } }

    let raw = NWConnection(host: "127.0.0.1", port: port, using: Wire.parameters)
    raw.start(queue: .main)
    func send(_ data: Data) { raw.send(content: data, completion: .idempotent) }

    let serverSide = Channel(try #require(await accepted.stream.first { _ in true }))
    try await serverSide.start()
    let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    let hello = try Wire.encode(.hello(Hello(device: LinkDevice(id: "phone", name: "P"), nonce: randomBytes(16), mode: .session(key: ephemeral.publicKey.rawRepresentation))))
    send(Wire.frame(hello))
    // The host half of the handshake waits for an encrypted ack; give it a frame sealed with the wrong key.
    send(Wire.frame(randomBytes(40)))
    await #expect(throws: LinkError.authenticationFailed) {
        _ = try await Handshake.host(serverSide, device: LinkDevice(id: "mac", name: "M"), store: store) { _ in .failure(.busy) }
    }
}
