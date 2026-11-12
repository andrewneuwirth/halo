import Foundation

/// An authenticated connection: runs transfers, matches replies to requests, and hands the rest on.
actor Session {
    nonisolated let peer: LinkDevice
    /// What the owner must answer or show: nowPlaying, mediaCommand, action.
    nonisolated let inbound: AsyncStream<Message>

    private let channel: Channel
    private let inbox: URL
    private let events: AsyncStream<LinkEvent>.Continuation
    private let inboundSink: AsyncStream<Message>.Continuation

    private struct Incoming {
        var offer: TransferOffer
        var part: URL
        var handle: FileHandle
        var received: Int64
    }

    private enum Phase { case open, closed }
    private var phase = Phase.open
    /// Requests awaiting `ack` (value 0) or `transferAccept` (the resume offset), by id.
    private var waiting: [UUID: CheckedContinuation<Int64, Error>] = [:]
    private var incoming: [UUID: Incoming] = [:]
    private var sending: Set<UUID> = []
    private var cancelled: Set<UUID> = []

    init(peer: LinkDevice, channel: Channel, inbox: URL, events: AsyncStream<LinkEvent>.Continuation) {
        self.peer = peer
        self.channel = channel
        self.inbox = inbox
        self.events = events
        (inbound, inboundSink) = AsyncStream.makeStream()
    }

    /// Receives until the connection ends, and returns why.
    func run() async -> LinkError {
        var reason = LinkError.connectionLost
        do {
            while true { try await handle(try await channel.receive().message) }
        } catch {
            reason = (error as? LinkError) ?? reason
        }
        phase = .closed
        channel.cancel()
        for continuation in waiting.values { continuation.resume(throwing: LinkError.connectionLost) }
        waiting = [:]
        // Unfinished files stay in .partial, so the next attempt resumes.
        for id in Array(incoming.keys) { dropIncoming(id, .connectionLost) }
        inboundSink.finish()
        return reason
    }

    nonisolated func close() {
        channel.cancel()
    }

    func send(_ message: Message) async throws {
        guard phase == .open else { throw LinkError.notConnected }
        try await channel.send(message)
    }

    /// Sends and waits for the reply that carries `id`.
    @discardableResult
    func request(_ id: UUID, _ message: Message) async throws -> Int64 {
        try await withCheckedThrowingContinuation { continuation in
            guard phase == .open else { return continuation.resume(throwing: LinkError.notConnected) }
            // Registered before the send, so a fast reply always finds it.
            waiting[id] = continuation
            Task {
                do { try await channel.send(message) }
                catch { resolve(id, .failure(error)) }
            }
        }
    }

    private func resolve(_ id: UUID, _ result: Result<Int64, Error>) {
        waiting.removeValue(forKey: id)?.resume(with: result)
    }

    // MARK: Sending a file

    func sendFile(at url: URL, id: UUID) async throws {
        guard let size = Files.size(of: url), let hash = try? await Task.detached(operation: { try Files.sha256(of: url) }).value else {
            throw LinkError.fileUnavailable
        }
        var transfer = Transfer(id: id, name: url.lastPathComponent, size: size, direction: .sending, state: .running(bytes: 0))
        sending.insert(id)
        defer {
            sending.remove(id)
            cancelled.remove(id)
        }
        do {
            var offset = try await request(id, .transferOffer(TransferOffer(id: id, name: transfer.name, size: size, sha256: hash)))
            guard (0...size).contains(offset) else { throw LinkError.protocolViolation }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(offset))
            while offset < size {
                if cancelled.contains(id) || Task.isCancelled { throw LinkError.cancelled }
                guard let data = try handle.read(upToCount: Wire.chunkSize), !data.isEmpty else { throw LinkError.fileUnavailable }
                // Suspends until the network has taken the chunk: one chunk in memory at a time.
                try await channel.send(.transferChunk(id: id, offset: offset, data: data))
                offset += Int64(data.count)
                transfer.state = .running(bytes: offset)
                events.yield(.transfer(transfer))
            }
            // The receiver answers once it has checked the SHA-256 of what it wrote.
            try await request(id, .transferDone(id: id))
            transfer.state = .finished(nil)
            events.yield(.transfer(transfer))
        } catch {
            let reason = (error as? LinkError) ?? .fileUnavailable
            if reason == .cancelled { _ = try? await channel.send(.transferCancel(id: id)) }
            transfer.state = .failed(reason)
            events.yield(.transfer(transfer))
            throw reason
        }
    }

    /// Stops a transfer in either direction.
    func cancel(_ id: UUID) async {
        if incoming[id] != nil {
            dropIncoming(id, .cancelled)
            _ = try? await channel.send(.transferCancel(id: id))
        } else if sending.contains(id) {
            cancelled.insert(id)
            resolve(id, .failure(LinkError.cancelled))
        }
    }

    // MARK: Receiving

    private func handle(_ message: Message) async throws {
        switch message {
        case .hello, .pair:
            throw LinkError.protocolViolation
        case .error(let error):
            throw error
        case .ack(let id, let error):
            if let id { resolve(id, error.map { .failure($0) } ?? .success(0)) }
        case .transferAccept(let id, let offset):
            resolve(id, .success(offset))
        case .transferOffer(let offer):
            try await accept(offer)
        case .transferChunk(let id, let offset, let data):
            // No entry means this side cancelled; chunks already on their way are dropped.
            guard var transfer = incoming[id] else { break }
            do {
                guard offset == transfer.received, offset + Int64(data.count) <= transfer.offer.size else { throw LinkError.protocolViolation }
                try transfer.handle.write(contentsOf: data)
            } catch {
                dropIncoming(id, (error as? LinkError) ?? .fileUnavailable)
                try await channel.send(.transferCancel(id: id))
                break
            }
            transfer.received += Int64(data.count)
            incoming[id] = transfer
            events.yield(.transfer(progress(transfer, .running(bytes: transfer.received))))
        case .transferDone(let id):
            try await finish(id)
        case .transferCancel(let id):
            if sending.contains(id) {
                cancelled.insert(id)
                resolve(id, .failure(LinkError.cancelled))
            }
            dropIncoming(id, .cancelled)
        case .clipboard(let item):
            events.yield(.clipboard(item))
        case .clipboardRequest:
            events.yield(.clipboardRequested)
        case .share(let item):
            events.yield(.shared(item))
        case .nowPlaying, .mediaCommand, .action:
            inboundSink.yield(message)
        }
    }

    private func accept(_ offer: TransferOffer) async throws {
        let part = Files.partialURL(inbox: inbox, sha256: offer.sha256)
        do {
            guard offer.size >= 0, offer.sha256.count == 32 else { throw LinkError.protocolViolation }
            try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Resume from what an earlier attempt left; the final hash check covers those bytes too.
            var have = Files.size(of: part) ?? -1
            if have < 0 || have > offer.size {
                guard FileManager.default.createFile(atPath: part.path, contents: nil) else { throw LinkError.fileUnavailable }
                have = 0
            }
            let handle = try FileHandle(forWritingTo: part)
            try handle.seekToEnd()
            incoming[offer.id] = Incoming(offer: offer, part: part, handle: handle, received: have)
            try await channel.send(.transferAccept(id: offer.id, offset: have))
        } catch let error as LinkError where error == .connectionLost {
            throw error
        } catch {
            dropIncoming(offer.id, .fileUnavailable)
            try await channel.send(.transferCancel(id: offer.id))
        }
    }

    private func finish(_ id: UUID) async throws {
        guard let transfer = incoming.removeValue(forKey: id) else { return }
        try? transfer.handle.close()
        let part = transfer.part
        var failure: LinkError?
        var destination: URL?
        // The run loop waits here, so nothing else from the peer is handled until the file is checked.
        let hash = try? await Task.detached(operation: { try Files.sha256(of: part) }).value
        if transfer.received != transfer.offer.size || hash != transfer.offer.sha256 {
            try? FileManager.default.removeItem(at: part)
            failure = .checksumMismatch
        } else {
            do {
                let url = Files.destination(inbox: inbox, name: transfer.offer.name)
                try FileManager.default.moveItem(at: part, to: url)
                destination = url
            } catch {
                failure = .fileUnavailable
            }
        }
        events.yield(.transfer(progress(transfer, failure.map { .failed($0) } ?? .finished(destination))))
        if let destination { events.yield(.file(destination)) }
        try await channel.send(.ack(id: id, error: failure))
    }

    private func dropIncoming(_ id: UUID, _ reason: LinkError) {
        guard let transfer = incoming.removeValue(forKey: id) else { return }
        try? transfer.handle.close()
        events.yield(.transfer(progress(transfer, .failed(reason))))
    }

    private func progress(_ transfer: Incoming, _ state: Transfer.State) -> Transfer {
        Transfer(id: transfer.offer.id, name: transfer.offer.name, size: transfer.offer.size, direction: .receiving, state: state)
    }
}
