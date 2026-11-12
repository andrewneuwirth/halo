import Foundation
import Observation
import UIKit

/// A fake Mac, so every screen works in the simulator. Pairing code: 123456.
@Observable
final class MockLinkService: LinkService {
    /// Where a launch starts. `-mock <name>` picks one (see HaloPhoneApp).
    enum Scenario: String, Sendable {
        /// Search, then pair (or connect if already paired). The default.
        case live
        case searching, pairing, connected, notFound, localNetworkDenied
        /// Connected, with a transfer frozen part way for screenshots.
        case transferring
        /// Connected, then a file arrives from the Mac.
        case incoming
    }

    struct Delays: Sendable {
        var discovery: Duration = .seconds(1.5)
        var reply: Duration = .milliseconds(600)
        var tick: Duration = .milliseconds(180)
        static let none = Delays(discovery: .zero, reply: .zero, tick: .zero)
    }

    static let correctCode = "123456"
    static let macName = "Alex's MacBook Pro"

    private(set) var state: ConnectionState = .idle
    private(set) var pairedMacName: String?
    private(set) var nowPlaying: NowPlayingState = .unavailable
    private(set) var focus: MacFocus = .unknown
    private(set) var transfers: [Transfer] = []

    @ObservationIgnored private var scenario: Scenario
    @ObservationIgnored private let delays: Delays
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var discovery: Task<Void, Never>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var running: [Transfer.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var trackIndex = 0

    init(scenario: Scenario = .live, delays: Delays = Delays(), defaults: UserDefaults = .standard) {
        self.scenario = scenario
        self.delays = delays
        self.defaults = defaults
        pairedMacName = defaults.string(forKey: "pairedMacName")
    }

    // MARK: Connection

    func start() {
        discovery?.cancel()
        disconnect()
        switch scenario {
        case .searching:
            state = .searching
        case .pairing:
            state = .pairing
        case .connected:
            connect()
            transfers = Self.sampleHistory
        case .transferring:
            connect()
            transfers = [Self.sample("Trip To Lisbon.mov", .video, .toMac, 184_000_000, .inProgress(0.42), ago: 0),
                         Self.sample("IMG_2041.heic", .photo, .toMac, 3_100_000, .inProgress(0.86), ago: 0)] + Self.sampleHistory
        case .incoming:
            connect()
            transfers = Self.sampleHistory
            simulateIncoming(.photo)
        case .live, .notFound, .localNetworkDenied:
            state = .searching
            let scenario = scenario
            self.scenario = .live   // a failure happens once; Try Again then finds the Mac
            discovery = Task { [weak self, delays] in
                try? await Task.sleep(for: delays.discovery)
                guard let self, !Task.isCancelled else { return }
                switch scenario {
                case .notFound: state = .failed(.macNotFound)
                case .localNetworkDenied: state = .failed(.localNetworkDenied)
                default: if pairedMacName == nil { state = .pairing } else { connect() }
                }
            }
        }
    }

    func pair(code: String) async throws {
        guard state == .pairing else { throw LinkError.notConnected }
        try? await Task.sleep(for: delays.reply)
        guard code == Self.correctCode else { throw LinkError.wrongCode }
        pairedMacName = Self.macName
        defaults.set(Self.macName, forKey: "pairedMacName")
        connect()
    }

    func forgetMac() {
        pairedMacName = nil
        defaults.removeObject(forKey: "pairedMacName")
        scenario = .live
        start()
    }

    private func connect() {
        state = .connected(macName: Self.macName)
        pairedMacName = Self.macName
        focus = .off
        nowPlaying = .track(Self.tracks[trackIndex])
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.advancePlayback()
            }
        }
        for transfer in transfers where transfer.state == .waiting { run(transfer.id) }
    }

    private func disconnect() {
        clock?.cancel()
        running.values.forEach { $0.cancel() }
        running = [:]
        nowPlaying = .unavailable
        focus = .unknown
        for index in transfers.indices {
            if case .inProgress = transfers[index].state { transfers[index].state = .failed }
        }
    }

    private var isConnected: Bool {
        if case .connected = state { true } else { false }
    }

    private func reply() async throws {
        guard isConnected else { throw LinkError.notConnected }
        try? await Task.sleep(for: delays.reply)
        guard isConnected else { throw LinkError.macDidNotRespond }
    }

    // MARK: Now Playing

    private func advancePlayback() {
        guard case .track(var track) = nowPlaying, track.playback == .playing else { return }
        track.elapsed += 1
        if track.elapsed >= track.duration { return step(by: 1) }
        nowPlaying = .track(track)
    }

    private func step(by offset: Int) {
        guard case .track(let current) = nowPlaying else { return }
        trackIndex = (trackIndex + offset + Self.tracks.count) % Self.tracks.count
        var next = Self.tracks[trackIndex]
        next.volume = current.volume
        next.playback = current.playback
        nowPlaying = .track(next)
    }

    func media(_ command: MediaCommand) async throws {
        guard isConnected, case .track(var track) = nowPlaying else { throw LinkError.notConnected }
        switch command {
        case .next: return step(by: 1)
        // Like every player: Previous restarts the song unless it has only just begun.
        case .previous: if track.elapsed > 3 { track.elapsed = 0 } else { return step(by: -1) }
        case .togglePlayPause: track.playback = track.playback == .playing ? .paused : .playing
        case .seek(let time): track.elapsed = min(max(time, 0), track.duration)
        case .setVolume(let volume): track.volume = min(max(volume, 0), 1)
        }
        nowPlaying = .track(track)
    }

    // MARK: Actions and clipboard

    func action(_ action: MacAction) async throws {
        try await reply()
        if case .focus(let on) = action { focus = on ? .on : .off }
    }

    func sendClipboard() async throws {
        // `has...` checks do not read the contents, so they never raise the paste prompt.
        let board = UIPasteboard.general
        guard board.hasStrings || board.hasURLs || board.hasImages else { throw LinkError.clipboardEmpty }
        try await reply()
    }

    func fetchMacClipboard() async throws -> ClipboardContent {
        try await reply()
        return .text("Halo roadmap: iPhone companion app, per-app EQ, custom lock screen.")
    }

    // MARK: Transfers

    func send(items: [SendItem]) async {
        for item in items {
            let transfer = Transfer(id: UUID(), name: item.name, kind: item.kind, direction: .toMac,
                                    byteCount: item.byteCount, state: .waiting, date: .now, item: item)
            transfers.insert(transfer, at: 0)
            if isConnected { run(transfer.id) }
        }
    }

    func removeTransfer(id: Transfer.ID) {
        running.removeValue(forKey: id)?.cancel()
        transfers.removeAll { $0.id == id }
    }

    private func run(_ id: Transfer.ID, onDone: (@MainActor () -> SendItem?)? = nil) {
        running[id] = Task { [weak self, delays] in
            for step in 0...12 {
                guard let self, !Task.isCancelled, let index = transfers.firstIndex(where: { $0.id == id }) else { return }
                transfers[index].state = .inProgress(Double(step) / 12)
                try? await Task.sleep(for: delays.tick)
            }
            guard let self, !Task.isCancelled, let index = transfers.firstIndex(where: { $0.id == id }) else { return }
            if let onDone { transfers[index].item = onDone() }
            transfers[index].state = onDone != nil && transfers[index].item == nil ? .failed : .done
            running[id] = nil
        }
    }

    /// For tests: waits until every running transfer has finished.
    func waitForTransfers() async {
        for task in running.values { await task.value }
    }

    // MARK: Debug menu

    enum IncomingSample: Sendable { case photo, document }

    /// A file "sent from the Mac": progress ticks, then a real file lands in ReceivedFiles.directory.
    func simulateIncoming(_ sample: IncomingSample) {
        guard isConnected else { return }
        let name = sample == .photo ? "Screenshot From Mac.png" : "Meeting Notes.txt"
        let transfer = Transfer(id: UUID(), name: name, kind: sample == .photo ? .photo : .file, direction: .fromMac,
                                byteCount: sample == .photo ? 2_400_000 : 1_200, state: .inProgress(0), date: .now, item: nil)
        transfers.insert(transfer, at: 0)
        run(transfer.id) {
            let url = ReceivedFiles.directory.appending(path: name)
            let data = sample == .photo ? Self.artwork(0x338cfa, 0xb98fdd) : Data("Notes from the Mac.\n".utf8)
            return (try? data.write(to: url)) != nil ? .file(url) : nil
        }
    }

    func simulateFailure(_ failure: LinkFailure) {
        discovery?.cancel()
        disconnect()
        state = .failed(failure)
    }

    // MARK: Sample data

    private static func sample(_ name: String, _ kind: SendItem.Kind, _ direction: Transfer.Direction, _ bytes: Int64?,
                               _ state: Transfer.State, ago minutes: Double) -> Transfer {
        Transfer(id: UUID(), name: name, kind: kind, direction: direction, byteCount: bytes, state: state,
                 date: Date.now.addingTimeInterval(-minutes * 60), item: nil)
    }

    private static var sampleHistory: [Transfer] {
        [sample("Boarding Pass.pdf", .file, .fromMac, 412_000, .done, ago: 12),
         sample("apple.com", .link, .toMac, nil, .done, ago: 95)]
    }

    private static let tracks: [NowPlayingTrack] = [
        NowPlayingTrack(title: "Midnight City", artist: "M83", artwork: artwork(0xfa5c5c, 0x807ef2),
                        duration: 243, elapsed: 64, playback: .playing, volume: 0.6),
        NowPlayingTrack(title: "Everything In Its Right Place", artist: "Radiohead", artwork: artwork(0x1fb6c9, 0x338cfa),
                        duration: 251, elapsed: 0, playback: .playing, volume: 0.6),
        NowPlayingTrack(title: "Dreams", artist: "Fleetwood Mac", artwork: artwork(0xed8f5c, 0xf2b545),
                        duration: 257, elapsed: 0, playback: .playing, volume: 0.6),
    ]

    /// Stand-in cover art: two colours and a disc.
    private static func artwork(_ top: UInt32, _ bottom: UInt32) -> Data {
        let size = CGSize(width: 300, height: 300)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            let colors = [UIColor(hex: top).cgColor, UIColor(hex: bottom).cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil)!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 300, y: 300), options: [])
            UIColor.white.withAlphaComponent(0.25).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 90, y: 90, width: 120, height: 120))
        }
    }
}
