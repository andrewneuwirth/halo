import Foundation
import Network

struct Hello: Codable {
    enum Mode: Codable {
        /// Paired already: an ephemeral X25519 public key.
        case session(key: Data)
        /// First meeting: the host's hello carries its CPace share, the client's carries none.
        case pair(share: Data?)
    }
    var version = HaloLink.protocolVersion
    var device: LinkDevice
    var nonce: Data
    var mode: Mode
}

struct TransferOffer: Codable {
    var id: UUID
    var name: String
    var size: Int64
    var sha256: Data
}

/// Every message on the wire, one binary property list per frame.
enum Message: Codable {
    case hello(Hello)
    case pair(share: Data)
    /// Answers the request with the same id; `id` is nil for the handshake's key confirmation.
    case ack(id: UUID?, error: LinkError?)
    case transferOffer(TransferOffer)
    /// `offset` is how much of the file the receiver already holds.
    case transferAccept(id: UUID, offset: Int64)
    case transferChunk(id: UUID, offset: Int64, data: Data)
    case transferDone(id: UUID)
    case transferCancel(id: UUID)
    case clipboard(LinkItem)
    case clipboardRequest
    case share(LinkItem)
    case nowPlaying(NowPlaying?)
    case mediaCommand(id: UUID, MediaCommand)
    case action(id: UUID, MacAction)
    case error(LinkError)
}

enum Wire {
    static let chunkSize = 256 * 1024
    /// Before authentication a peer may only send a hello or a pair message.
    static let handshakeFrameLimit = 16 * 1024
    /// After it, the largest frame is a clipboard image or artwork.
    static let sessionFrameLimit = 32 * 1024 * 1024
    static let handshakeTimeout: Duration = .seconds(120)

    static func encode(_ message: Message) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(message)
    }

    static func decode(_ data: Data) throws -> Message {
        do { return try PropertyListDecoder().decode(Message.self, from: data) }
        catch { throw LinkError.protocolViolation }
    }

    /// A frame: 4-byte big-endian length, then the payload.
    static func frame(_ payload: Data) -> Data {
        var length = UInt32(payload.count).bigEndian
        return Data(bytes: &length, count: 4) + payload
    }

    static var parameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }
}

/// Turns the byte stream back into frames, however the bytes were split on the way.
struct FrameDecoder {
    var limit: Int
    private var buffer = Data()

    init(limit: Int) { self.limit = limit }

    mutating func append(_ data: Data) { buffer.append(data) }

    mutating func next() throws -> Data? {
        guard buffer.count >= 4 else { return nil }
        let length = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard length <= limit else { throw LinkError.protocolViolation }
        guard buffer.count >= 4 + length else { return nil }
        let payload = Data(buffer.dropFirst(4).prefix(length))
        buffer = Data(buffer.dropFirst(4 + length))
        return payload
    }
}
