import Foundation
import Observation

// The ONE seam between the UI and the network. The app talks only to this protocol;
// LiveLinkService wraps the HaloLink package; MockLinkService fakes a Mac for screenshots and tests.

/// The whole connection, as one value. No Bool flags beside it.
nonisolated enum ConnectionState: Equatable, Sendable {
    case idle
    case searching
    /// A Mac was found and is showing a 6 digit code in its notch.
    case pairing
    case connected(macName: String)
    case failed(LinkFailure)
}

nonisolated enum LinkFailure: Equatable, Sendable {
    case macNotFound
    case localNetworkDenied
    case connectionLost
    /// A Mac was found, but it is not taking new iPhones until "Pair iPhone" is chosen on it.
    case pairingClosed
}

nonisolated enum LinkError: Error, Equatable, Sendable {
    case notConnected
    case wrongCode
    case clipboardEmpty
    case macDidNotRespond
    /// The Mac heard the request and declined it (nothing playing, Focus cannot be switched).
    case rejected
}

nonisolated enum NowPlayingState: Equatable, Sendable {
    /// Not connected, or the Mac has not reported yet.
    case unavailable
    case nothingPlaying
    case track(NowPlayingTrack)
}

nonisolated struct NowPlayingTrack: Equatable, Sendable {
    enum Playback: Equatable, Sendable { case playing, paused }
    var title: String
    var artist: String
    var artwork: Data?
    var duration: TimeInterval
    var elapsed: TimeInterval
    var playback: Playback
    /// The Mac's output volume, 0 to 1.
    var volume: Double
}

nonisolated enum MediaCommand: Equatable, Sendable {
    case previous
    case togglePlayPause
    case next
    case seek(to: TimeInterval)
    case setVolume(Double)
}

nonisolated enum MacAction: Equatable, Sendable {
    case lock
    case timer(seconds: Int, label: String)
    case focus(on: Bool)
}

nonisolated enum MacFocus: Equatable, Sendable { case unknown, off, on }

nonisolated enum ClipboardContent: Equatable, Sendable {
    case text(String)
    case link(URL)
    case image(Data)
}

nonisolated struct Transfer: Identifiable, Equatable, Sendable {
    enum Direction: Equatable, Sendable { case toMac, fromMac }
    enum State: Equatable, Sendable {
        /// Queued until the Mac is reachable.
        case waiting
        /// 0 to 1.
        case inProgress(Double)
        case done
        case failed
    }

    let id: UUID
    var name: String
    var kind: SendItem.Kind
    var direction: Direction
    var byteCount: Int64?
    var state: State
    var date: Date
    /// What to open or share. For a file from the Mac this is set once it has fully arrived,
    /// and the file lives in `ReceivedFiles.directory`.
    var item: SendItem?
}

/// Where a LinkService puts files that arrive from the Mac: Documents/Received,
/// which the Files app shows under "Halo".
nonisolated enum ReceivedFiles {
    static var directory: URL {
        let folder = URL.documentsDirectory.appending(path: "Received")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

@MainActor
protocol LinkService: AnyObject, Observable {
    /// The single source of truth for the connection.
    var state: ConnectionState { get }
    /// The Mac this phone is paired with, remembered across launches. nil until pairing succeeds.
    var pairedMacName: String? { get }
    var nowPlaying: NowPlayingState { get }
    var focus: MacFocus { get }
    /// Both directions, newest first. Progress lives in each transfer's `state`.
    var transfers: [Transfer] { get }

    /// Starts (or restarts) looking for the Mac. Also what "Try Again" calls.
    func start()
    /// Throws `LinkError.wrongCode` when the code does not match the one on the Mac.
    func pair(code: String) async throws
    func forgetMac()

    /// Returns once the items are queued; progress and failure show up in `transfers`.
    /// Items sent while the Mac is unreachable wait and go out when it connects.
    func send(items: [SendItem]) async
    /// Sends this iPhone's clipboard. Throws `LinkError.clipboardEmpty` when there is nothing to send.
    func sendClipboard() async throws
    func fetchMacClipboard() async throws -> ClipboardContent
    func media(_ command: MediaCommand) async throws
    func action(_ action: MacAction) async throws
    func removeTransfer(id: Transfer.ID)
}
