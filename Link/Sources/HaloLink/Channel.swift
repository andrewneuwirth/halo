import CryptoKit
import Foundation
import Network

/// One TCP connection carrying frames: plain during the handshake, encrypted after `secure`.
actor Channel {
    private let connection: NWConnection
    private var decoder = FrameDecoder(limit: Wire.handshakeFrameLimit)
    private var sealer: CipherState?
    private var opener: CipherState?

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func start() async throws {
        let connection = connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            // The handler is serial and removes itself, so the continuation resumes once.
            connection.stateUpdateHandler = { state in
                let result: Result<Void, Error>
                switch state {
                case .ready: result = .success(())
                case .failed(let error), .waiting(let error): result = .failure(LinkError.network(error.localizedDescription))
                case .cancelled: result = .failure(LinkError.connectionLost)
                default: return
                }
                connection.stateUpdateHandler = nil
                if case .failure = result { connection.cancel() }
                continuation.resume(with: result)
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    func secure(send: SymmetricKey, receive: SymmetricKey) {
        sealer = CipherState(key: send)
        opener = CipherState(key: receive)
        decoder.limit = Wire.sessionFrameLimit
    }

    /// Returns once the bytes are handed to the network stack, which is what holds a sender back
    /// when the receiver is slow. The result is the message as encoded, for the handshake transcript.
    @discardableResult
    func send(_ message: Message) async throws -> Data {
        let plain = try Wire.encode(message)
        guard plain.count + 16 <= Wire.sessionFrameLimit else { throw LinkError.tooLarge }
        // Sealing and queueing happen with no suspension between them, so frames leave in counter order.
        let frame = Wire.frame(try sealer?.seal(plain) ?? plain)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if error == nil { continuation.resume() } else { continuation.resume(throwing: LinkError.connectionLost) }
            })
        }
        return plain
    }

    /// Only one task may receive at a time.
    func receive() async throws -> (message: Message, encoded: Data) {
        while true {
            if let frame = try decoder.next() {
                let plain = try opener?.open(frame) ?? frame
                return (try Wire.decode(plain), plain)
            }
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: Wire.chunkSize) { data, _, _, _ in
                    if let data, !data.isEmpty { continuation.resume(returning: data) }
                    else { continuation.resume(throwing: LinkError.connectionLost) }
                }
            }
            decoder.append(data)
        }
    }

    nonisolated func cancel() {
        connection.cancel()
    }
}
