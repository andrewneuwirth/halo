import Foundation
import Network

public enum HaloLink {
    public static let serviceType = "_halolink._tcp"
    /// Sent in `hello`; both sides must match exactly.
    public static let protocolVersion = 1
}

// Unambiguous names for apps that declare their own `Transfer`, `MediaCommand`, `MacAction` or `LinkError`:
// the `HaloLink` enum hides the module name, so `HaloLink.Transfer` cannot be written there.
public typealias HaloLinkTransfer = Transfer
public typealias HaloLinkMediaCommand = MediaCommand
public typealias HaloLinkMacAction = MacAction
public typealias HaloLinkError = LinkError

/// A device on either end: this one, or the peer. `id` is stable for the life of the install.
public struct LinkDevice: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// The one connection state of a `HaloLinkHost` or `HaloLinkClient`.
public enum LinkState: Equatable, Sendable {
    case idle
    /// Host: listening and advertising. Client: browsing for Macs.
    case discovering
    /// Client only: connecting or authenticating.
    case connecting
    /// Host: show `code`. Client: `code` is nil, ask the user for it and call `submitPairingCode`.
    case pairing(LinkDevice, code: String?)
    case connected(LinkDevice)
    case failed(LinkError)
}

public enum LinkError: Error, Codable, Equatable, Sendable {
    case unsupportedVersion
    case notPaired
    /// The 6-digit code was wrong.
    case pairingFailed
    /// Too many wrong codes; the host refuses pairing until it is started again.
    case pairingLocked
    /// The host is already pairing with another device.
    case busy
    /// The stored key did not match, or a frame failed its integrity check.
    case authenticationFailed
    case notConnected
    case connectionLost
    case protocolViolation
    case timeout
    case cancelled
    /// The other side declined the command or action.
    case rejected
    case checksumMismatch
    case fileUnavailable
    /// A clipboard image or artwork over the 32 MB frame limit; send it as a file.
    case tooLarge
    /// iOS: the person turned Local Network off for this app (the browser reports a policy denial).
    case localNetworkDenied
    case network(String)
}

/// Clipboard contents, or a piece of text / a link sent to the other device.
public enum LinkItem: Codable, Equatable, Sendable {
    case text(String)
    case url(URL)
    /// `type` is a uniform type identifier, for example "public.png".
    case image(Data, type: String)
}

public struct NowPlaying: Codable, Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    /// Encoded image (JPEG or PNG). Keep it small: it is sent with every push.
    public var artwork: Data?
    public var duration: TimeInterval
    /// Position at `asOf`; while `isPlaying` the phone adds the time since then.
    public var position: TimeInterval
    public var asOf: Date
    public var isPlaying: Bool
    public var sourceApp: String
    /// 0...1, nil when unknown.
    public var volume: Double?

    public init(title: String, artist: String = "", album: String = "", artwork: Data? = nil,
                duration: TimeInterval = 0, position: TimeInterval = 0, asOf: Date = Date(),
                isPlaying: Bool, sourceApp: String = "", volume: Double? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.artwork = artwork
        self.duration = duration
        self.position = position
        self.asOf = asOf
        self.isPlaying = isPlaying
        self.sourceApp = sourceApp
        self.volume = volume
    }
}

public enum MediaCommand: Codable, Equatable, Sendable {
    case playPause
    case next
    case previous
    case seek(seconds: TimeInterval)
    /// 0...1
    case volume(Double)
}

public enum MacAction: Codable, Equatable, Sendable {
    case lock
    case timer(seconds: Int, label: String)
    /// nil toggles. Best effort: the Mac decides how.
    case focus(on: Bool?)
}

public struct Transfer: Equatable, Sendable {
    public enum Direction: Equatable, Sendable { case sending, receiving }
    public enum State: Equatable, Sendable {
        case running(bytes: Int64)
        /// The file's place in the inbox when receiving; nil when sending.
        case finished(URL?)
        case failed(LinkError)
    }
    public var id: UUID
    public var name: String
    public var size: Int64
    public var direction: Direction
    public var state: State
}

/// Everything that arrives from the other device, except what the host's delegate answers.
public enum LinkEvent: Sendable {
    /// A received file, verified, in the inbox directory.
    case file(URL)
    /// Text or a link sent with `HaloLinkClient.send(_:)`.
    case shared(LinkItem)
    case clipboard(LinkItem)
    /// The other device asks for this one's clipboard: answer with `sendClipboard`.
    case clipboardRequested
    case transfer(Transfer)
    /// Client only.
    case nowPlaying(NowPlaying?)
}

/// A Mac found on the network. `id` and `name` come from the TXT record and are only hints
/// until the handshake proves who answered.
public struct DiscoveredHost: Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var endpoint: NWEndpoint
    public init(id: String, name: String, endpoint: NWEndpoint) {
        self.id = id
        self.name = name
        self.endpoint = endpoint
    }

    init?(_ result: NWBrowser.Result) {
        guard case .bonjour(let txt) = result.metadata, let id = txt["id"], !id.isEmpty else { return nil }
        var name = txt["name"] ?? ""
        if name.isEmpty, case .service(let service, _, _, _) = result.endpoint { name = service }
        self.init(id: id, name: name, endpoint: result.endpoint)
    }
}
