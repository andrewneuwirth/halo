import SwiftUI
import CryptoKit
import MacToolsKit

struct LyricLine: Equatable { var time: Double; var text: String }

enum LyricsState: Equatable {
    case none                               // no track, or not looked up
    case loading(key: String)
    case synced(key: String, [LyricLine])
    case plain(key: String, String)
    case instrumental(key: String)
    case missing(key: String)
}

extension LyricsState {
    var key: String? {
        switch self {
        case .none: nil
        case .loading(let key), .synced(let key, _), .plain(let key, _), .instrumental(let key), .missing(let key): key
        }
    }
}

/// "[mm:ss.xx] text". A line may carry several stamps; "[ar:...]" tags and "<mm:ss.xx>" word stamps are dropped.
func parseLRC(_ lrc: String) -> [LyricLine] {
    // [0-9], not \d: \d also matches non-ASCII digits, which Double() cannot read.
    let stamp = #/\[([0-9]{1,3}):([0-9]{1,2})(?:[.:]([0-9]{1,3}))?\]/#
    let wordStamp = #/<[0-9]+:[0-9]+(?:\.[0-9]+)?>/#
    var lines: [LyricLine] = []
    for raw in lrc.split(whereSeparator: \.isNewline) {
        let times = raw.matches(of: stamp).map { match -> Double in
            let fraction = match.3.map { (Double($0) ?? 0) / pow(10, Double($0.count)) } ?? 0
            return (Double(match.1) ?? 0) * 60 + (Double(match.2) ?? 0) + fraction
        }
        guard !times.isEmpty else { continue }
        let text = raw.replacing(stamp, with: "").replacing(wordStamp, with: "")
            .trimmingCharacters(in: .whitespaces)
        lines += times.map { LyricLine(time: $0, text: text) }
    }
    return lines.sorted { $0.time < $1.time }
}

func currentIndex(_ lines: [LyricLine], at position: Double) -> Int? {
    lines.lastIndex { $0.time <= position }
}

/// The lrclib fields Halo uses; also the shape of the disk cache file.
private struct LRCRecord: Codable {
    var duration: Double?
    var instrumental: Bool?
    var plainLyrics: String?
    var syncedLyrics: String?

    func state(key: String) -> LyricsState {
        if let synced = syncedLyrics.map(parseLRC), !synced.isEmpty { return .synced(key: key, synced) }
        if let plain = plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines), !plain.isEmpty {
            return .plain(key: key, plain)
        }
        return instrumental == true ? .instrumental(key: key) : .missing(key: key)
    }
}

/// Lookup and cache. One lookup per track. A real not-found is remembered until the next launch;
/// a failed lookup (offline, 429, 5xx) is not, so reopening the tab or replaying the song tries again.
@MainActor @Observable
final class Lyrics {
    private(set) var state: LyricsState = .none
    @ObservationIgnored private var memory: [String: LyricsState] = [:]

    /// Run from the view's `.task(id: track.key)`: a track change cancels this task, and that is the stale-result token.
    func load(_ track: Track?) async {
        guard let track else { state = .none; return }
        let key = track.key
        if let known = memory[key] ?? Self.cached(key) {
            memory[key] = known
            state = known
            return
        }
        // Browser videos have no artist or duration: nothing to match on.
        guard let artist = track.artist, !artist.isEmpty, let duration = track.duration else {
            state = .missing(key: key)
            return
        }
        state = .loading(key: key)
        try? await Task.sleep(for: Self.settle)
        guard !Task.isCancelled else { return }
        // YouTube Music's auto-generated channels are named "<Artist> - Topic".
        let name = artist.hasSuffix(" - Topic") ? String(artist.dropLast(8)) : artist
        let record: LRCRecord?
        do {
            record = try await Self.fetch(title: track.title, artist: name, album: track.album, duration: duration)
        } catch {
            if !Task.isCancelled { state = .missing(key: key) }
            return
        }
        guard !Task.isCancelled else { return }
        let found = record?.state(key: key) ?? .missing(key: key)
        // Halo runs for weeks: start over rather than grow for ever. Hits come back from the disk cache.
        if memory.count >= Self.remembered { memory.removeAll() }
        memory[key] = found
        state = found
        if let record, found != .missing(key: key) { Self.store(record, key) }
    }

    /// Skipping through songs should fire no requests.
    private static let settle: Duration = .milliseconds(600)
    private static let remembered = 200

    private struct LookupFailed: Error {}

    /// nil = lrclib has no such song. Throws when it could not be asked, so that is never taken for a miss.
    private static func fetch(title: String, artist: String, album: String?, duration: Double) async throws -> LRCRecord? {
        let names = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        var exact = names
        if let album, !album.isEmpty { exact.append(URLQueryItem(name: "album_name", value: album)) }
        exact.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))

        guard let first = await get("get", exact) else { throw LookupFailed() }
        if first.status == 200 { return try? JSONDecoder().decode(LRCRecord.self, from: first.data) }
        // Only a clean "not found" falls back to search.
        guard first.status == 404, let second = await get("search", names), second.status == 200 else { throw LookupFailed() }
        guard let results = try? JSONDecoder().decode([LRCRecord].self, from: second.data) else { return nil }
        let close: [(record: LRCRecord, gap: Double)] = results.compactMap { record in
            guard record.syncedLyrics != nil, let length = record.duration, abs(length - duration) <= 3 else { return nil }
            return (record, abs(length - duration))
        }
        return close.min { $0.gap < $1.gap }?.record
    }

    private static func get(_ path: String, _ query: [URLQueryItem]) async -> (data: Data, status: Int)? {
        guard var parts = URLComponents(string: "https://lrclib.net/api/" + path) else { return nil }
        parts.queryItems = query
        // URLComponents leaves "+" alone and servers read it as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Halo/0.1", forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: request),
              let http = result.1 as? HTTPURLResponse else { return nil }
        return (result.0, http.statusCode)
    }

    // MARK: Disk cache (hits only, no expiry: lyrics do not change)

    private static func file(_ key: String) -> URL {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return HaloPaths.caches.appendingPathComponent("lyrics").appendingPathComponent(name + ".json")
    }

    private static func cached(_ key: String) -> LyricsState? {
        guard let data = try? Data(contentsOf: file(key)),
              let record = try? JSONDecoder().decode(LRCRecord.self, from: data) else { return nil }
        return record.state(key: key)
    }

    private static func store(_ record: LRCRecord, _ key: String) {
        let url = file(key)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(record).write(to: url, options: .atomic)
    }
}

@MainActor @Observable
final class LyricsModule: HaloModule, NotchCaption, MenuContributor {
    let id = ModuleID.lyrics
    let title = "Lyrics"
    let symbol = "quote.bubble"
    let priority = 0
    @ObservationIgnored private var halo: HaloContext?
    @ObservationIgnored private let lyrics = Lyrics()

    /// The current synced line while a song plays and the setting is on; the shell shows it under the notch.
    private(set) var caption: String?
    private(set) var underNotch = UserDefaults.standard.object(forKey: "lyricsUnderNotch") as? Bool ?? true
    @ObservationIgnored private var follow: Task<Void, Never>?

    init() {}

    func start(_ halo: HaloContext) {
        self.halo = halo
        running = true
        watchTrack()
    }

    func stop() {
        running = false
        follow?.cancel()
        caption = nil
    }

    /// False after stop, so the observation loop ends instead of doubling up on the next start.
    @ObservationIgnored private var running = false

    func menuItems() -> [NSMenuItem] {
        [MenuAction("Lyrics Under The Notch", on: underNotch) { [weak self] in
            guard let self else { return }
            self.underNotch.toggle()
            UserDefaults.standard.set(self.underNotch, forKey: "lyricsUnderNotch")
            self.rearm()
        }]
    }

    /// Re-arms on every change of the track (a new song, play, pause, a seek), never on a clock.
    private func watchTrack() {
        withObservationTracking { _ = halo?.media.track } onChange: { [weak self] in
            Task { @MainActor in
                guard self?.running == true else { return }
                self?.rearm()
                self?.watchTrack()
            }
        }
        rearm()
    }

    /// Looks the song up (one request per track, cached), then sleeps until each next line.
    /// The cancelled task is the token: a line can never land on another song.
    private func rearm() {
        follow?.cancel()
        guard underNotch, let track = halo?.media.track, track.playing else {
            if caption != nil { caption = nil }
            return
        }
        follow = Task { [weak self, lyrics] in
            if lyrics.state.key != track.key { await lyrics.load(track) }
            while !Task.isCancelled {
                guard case .synced(let key, let lines) = lyrics.state, key == track.key else { break }
                let position = track.position()
                let line = currentIndex(lines, at: position).map { lines[$0].text }
                let shown = line?.isEmpty == false ? line : nil
                if self?.caption != shown { self?.caption = shown }
                guard let next = lines.first(where: { $0.time > position }) else { return }
                try? await Task.sleep(for: .seconds((next.time - position) / max(track.rate, 0.1) + 0.02))
            }
            if !Task.isCancelled, self?.caption != nil { self?.caption = nil }
        }
    }

    func expanded() -> AnyView {
        guard let halo else { return AnyView(HaloEmptyState("quote.bubble", "Nothing Playing")) }
        return AnyView(LyricsView(media: halo.media, lyrics: lyrics))
    }

    func selfCheck() {
        let lines = parseLRC("[00:01.33] A\n[ar:x]\n[00:07.27][01:10.5] B\n[00:09.99] ")
        precondition(lines.count == 4)
        precondition(zip(lines.map(\.time), [1.33, 7.27, 9.99, 70.5]).allSatisfy { abs($0 - $1) < 1e-9 })
        precondition(lines.map(\.text) == ["A", "B", "", "B"])
        precondition(currentIndex(lines, at: 0.5) == nil)
        precondition(currentIndex(lines, at: 8) == 1 && currentIndex(lines, at: 500) == 3)
        precondition(parseLRC("[00:02.000] <00:02.10>Sí <00:02.50>señor").first == LyricLine(time: 2, text: "Sí señor"))
        precondition(LRCRecord(instrumental: true).state(key: "k") == .instrumental(key: "k"))
        precondition(LRCRecord(plainLyrics: "La").state(key: "k") == .plain(key: "k", "La"))
        precondition(LRCRecord().state(key: "k") == .missing(key: "k"))
    }
}

// MARK: Views

private struct LyricsView: View {
    let media: Media
    let lyrics: Lyrics
    @Environment(\.haloMetrics) private var metrics

    var body: some View {
        let track = media.track
        // A result for another track is never drawn: until this track's lookup starts, show loading.
        let shown: LyricsState = track.map { lyrics.state.key == $0.key ? lyrics.state : .loading(key: $0.key) } ?? .none
        ZStack {
            switch shown {
            case .none:
                HaloEmptyState("quote.bubble", "Nothing Playing")
            case .loading:
                loading
            case .synced(_, let lines):
                if let track {
                    TimelineView(.animation(minimumInterval: 0.25, paused: !track.playing)) { context in
                        SyncedLines(lines: lines,
                                    current: currentIndex(lines, at: track.position(at: context.date)) ?? -1,
                                    seek: { media.send(.seek($0)) })
                    }
                }
            case .plain(_, let text):
                VStack(alignment: .leading, spacing: MT.Space.s6) {
                    Text("Not Synced")
                        .font(HaloType.label).textCase(.uppercase).tracking(HaloType.labelTracking)
                        .foregroundStyle(Color.mtInkMuted)
                    ScrollView {
                        Text(text).font(HaloType.body).foregroundStyle(Color.mtInk)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            case .instrumental:
                HaloEmptyState("pianokeys", "Instrumental")
            case .missing:
                HaloEmptyState("text.badge.xmark", "No Lyrics Found")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(HaloMotion.nudge, value: shown)
        .task(id: track?.key) { await lyrics.load(media.track) }
    }

    private var loading: some View {
        VStack(spacing: MT.Space.s10) {
            ForEach([0.6, 0.8, 0.5], id: \.self) { fraction in
                Capsule().fill(Color.mtFillInset)
                    .frame(width: metrics.content.width * fraction, height: MT.Space.s8)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Loading Lyrics")
    }
}

/// Previous, current and next line. Rows are keyed by line index, so a line change slides the stack up one row.
private struct SyncedLines: View {
    let lines: [LyricLine]
    let current: Int                    // -1 before the first stamp
    let seek: (Double) -> Void

    var body: some View {
        // Before the first stamp the current row is an interlude with no line behind it.
        let window = (current - 1...current + 1).filter { lines.indices.contains($0) || ($0 == -1 && current == -1) }
        VStack(spacing: MT.Space.s8) {
            ForEach(window, id: \.self) { index in
                row(index)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                            removal: .move(edge: .top).combined(with: .opacity)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(MT.Motion.allowed(MT.Motion.panel), value: current)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                     .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }

    private func row(_ index: Int) -> some View {
        let text = index >= 0 ? lines[index].text : ""
        let isCurrent = index == current
        return Button {
            if index >= 0 { seek(lines[index].time) }
        } label: {
            Group {
                if text.isEmpty {
                    HStack(spacing: MT.Space.s4) {
                        ForEach(0..<3, id: \.self) { _ in
                            Circle().fill(Color.mtInkMuted).frame(width: MT.Space.s4, height: MT.Space.s4)
                        }
                    }
                    .padding(.vertical, MT.Space.s6)
                } else {
                    Text(text)
                        .font(isCurrent ? HaloType.lyric : HaloType.body)
                        .foregroundStyle(isCurrent ? Color.mtInk : Color.mtInkMuted)
                        .lineLimit(isCurrent ? 2 : 1)
                        .multilineTextAlignment(.center)
                        .contentTransition(.interpolate)    // the size and weight change rides the slide instead of popping
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text.isEmpty ? "Interlude" : text)
    }
}
