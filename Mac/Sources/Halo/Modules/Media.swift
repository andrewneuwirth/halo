import SwiftUI
import AppKit
import CoreImage
import ImageIO

struct Track: Equatable {
    var title: String
    var artist: String?
    var album: String?
    var duration: Double?          // seconds
    var elapsed: Double            // seconds, measured at `stamp`
    var stamp: Date
    var rate: Double               // 0 when paused
    var playing: Bool
    var bundleID: String           // parentApplicationBundleIdentifier ?? bundleIdentifier

    /// Identity token for lyrics and artwork.
    var key: String { "\(title)|\(artist ?? "")|\(album ?? "")" }

    /// The stream only reports on change, so the live position is worked out from the last snapshot.
    func position(at now: Date = .now) -> Double {
        let position = max(elapsed + now.timeIntervalSince(stamp) * rate, 0)
        return duration.map { min(position, $0) } ?? position
    }
}

enum MediaState: Equatable {
    case starting                  // stream launched, no line yet
    case idle                      // nothing playing
    case active(Track)             // playing or paused
    case unavailable               // adapter missing, or the stream keeps dying (it is retried every minute)
}

/// Artwork as Halo keeps it: a small decoded copy and its tint, both made off the main thread.
struct Artwork {
    var image: NSImage
    var tint: Color?
}

/// What one stream line says about artwork: nothing new, or a new image (nil: there is none).
enum ArtworkChange { case same, now(Artwork?) }

enum MediaCommand: Equatable {
    case play, pause, toggle, next, previous, seek(Double)   // seek in seconds

    fileprivate var arguments: [String] {
        switch self {
        case .play: ["send", "0"]
        case .pause: ["send", "1"]
        case .toggle: ["send", "2"]
        case .next: ["send", "4"]
        case .previous: ["send", "5"]
        case .seek(let seconds): ["seek", String(Int(max(seconds, 0) * 1_000_000))]
        }
    }
}

/// Now-playing state for the whole Mac, read through the bundled open-source mediaremote-adapter:
/// /usr/bin/perl may still talk to MediaRemote, so it loads the framework and prints JSON.
/// Private API by proxy: a macOS update can end it, and then the state is .unavailable.
@MainActor @Observable
final class Media {
    private(set) var state: MediaState = .starting
    private(set) var artwork: NSImage?          // separate from Track so a late image does not churn it
    private(set) var tint: Color?               // average artwork colour, lifted for contrast on black
    /// Shuffle and repeat of Music or Spotify, read by AppleScript. nil for every other source
    /// (browsers), before the first read, and when Automation is denied: no buttons then.
    private(set) var modes: PlayerModes?

    var track: Track? {
        if case .active(let track) = state { return track }
        return nil
    }

    @ObservationIgnored private var payload: [String: Any] = [:]     // never holds artworkData
    @ObservationIgnored private var adapterArtwork: Artwork?         // the stream's latest; a lookup never lands here
    @ObservationIgnored private var stream: Process?
    @ObservationIgnored private var launched = ContinuousClock.now
    @ObservationIgnored private var restarts = 0                     // deaths in a row of a stream under 30 s old
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var lookup: Task<Void, Never>?
    @ObservationIgnored private var modeRead: Task<Void, Never>?
    @ObservationIgnored private var playerObservers: [NSObjectProtocol] = []

    private static let perl = URL(fileURLWithPath: "/usr/bin/perl")

    /// Script and framework paths. nil under `swift run`, which has no bundle.
    private static var adapter: [String]? {
        guard let script = Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl"),
              let framework = Bundle.main.privateFrameworksURL?.appendingPathComponent("MediaRemoteAdapter.framework"),
              FileManager.default.fileExists(atPath: framework.path) else { return nil }
        return [script.path, framework.path]
    }

    init() {}

    func start() {
        if HaloPaths.demo != nil { showSample(); return }
        if playerObservers.isEmpty {
            // Both players announce every change here (Music leaves the modes out), so re-read on each one.
            for name in PlayerScript.notifications {
                playerObservers.append(DistributedNotificationCenter.default().addObserver(
                    forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.readModes() }
                    })
            }
        }
        guard stream == nil else { return }
        guard let adapter = Self.adapter else { state = .unavailable; return }
        let process = Process(), output = Pipe()
        process.executableURL = Self.perl
        process.arguments = adapter + ["stream", "--micros", "--debounce=100"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] ended in
            Task { @MainActor in self?.streamEnded(ended) }
        }
        do { try process.run() } catch { state = .unavailable; return }
        stream = process
        launched = .now
        adapterArtwork = nil        // the new reader starts from no artwork too
        // A read error only ends the loop: the termination handler owns restart and failure.
        // Detached: a line can be hundreds of KB of artwork, parsed and decoded off the main thread.
        // Lines are applied in order, so an image can never land on a later track.
        _ = Task.detached { [weak self] in
            var seen = 0
            // Far past a pipe chunk, so read lines, never chunks.
            for try await line in output.fileHandleForReading.bytes.lines {
                guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      var new = object["payload"] as? [String: Any] else { continue }
                let diff = object["diff"] as? Bool ?? false
                let artwork = Self.takeArtwork(from: &new, diff: diff, seen: &seen)
                await self?.apply(new, diff: diff, artwork: artwork)
            }
        }
    }

    func stop() {
        playerObservers.forEach(DistributedNotificationCenter.default().removeObserver)
        playerObservers = []
        modeRead?.cancel()
        lookup?.cancel()
        retry?.cancel()
        stream?.terminationHandler = nil
        stream?.terminate()
        stream = nil
    }

    func send(_ command: MediaCommand) {
        guard HaloPaths.demo == nil, let adapter = Self.adapter else { return }
        // Flip at once so the button answers the click; the stream then settles it.
        if var track = self.track {
            switch command {
            case .toggle: track = Self.flipped(track, playing: !track.playing)
            case .play: track = Self.flipped(track, playing: true)
            case .pause: track = Self.flipped(track, playing: false)
            case .seek(let seconds): track.elapsed = max(seconds, 0); track.stamp = .now
            case .next, .previous: break
            }
            if state != .active(track) { state = .active(track) }
        }
        let process = Process()
        process.executableURL = Self.perl
        process.arguments = adapter + command.arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    /// Shuffle on or off in Music or Spotify. Shown at once; the next read settles it.
    func setShuffle(_ on: Bool) {
        guard let bundle = track?.bundleID, var modes else { return }
        modes.shuffle = on
        self.modes = modes
        Task { await PlayerScript.set(bundle, shuffle: on); readModes() }
    }

    /// Off, then all, then one (Spotify has no one: off, all).
    func cycleRepeat() {
        guard let bundle = track?.bundleID, var modes else { return }
        modes.repeating = PlayerScript.next(after: modes.repeating, in: bundle)
        self.modes = modes
        let wanted = modes.repeating
        Task { await PlayerScript.set(bundle, repeating: wanted); readModes() }
    }

    /// Asks the current player for its modes. The cancelled task and the bundle id are the token.
    private func readModes() {
        modeRead?.cancel()
        guard let bundle = track?.bundleID, PlayerScript.scriptable(bundle) else {
            if modes != nil { modes = nil }
            return
        }
        modeRead = Task { [weak self] in
            let read = await PlayerScript.read(bundle)
            guard !Task.isCancelled, let self, self.track?.bundleID == bundle, self.modes != read else { return }
            self.modes = read
        }
    }

    func openSourceApp() {
        guard let id = track?.bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Stream

    private func streamEnded(_ ended: Process) {
        guard ended === stream else { return }   // a process stop() already let go of
        stream = nil
        // A stream prints a line right after launch even when it is about to crash, so only having
        // lived a while counts as healthy.
        if ContinuousClock.now - launched > Self.healthy { restarts = 0 }
        if restarts > 0 {
            lookup?.cancel()
            state = .unavailable
            setArtwork(nil)
        }
        restarts += 1
        // Never give up for good: Halo runs for weeks, and mediaremoted can be late at login or crash.
        let wait = restarts == 1 ? Self.retrySoon : Self.retryLater
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: wait)
            if !Task.isCancelled { self?.start() }
        }
    }

    private static let healthy: Duration = .seconds(30)
    private static let retrySoon: Duration = .seconds(2)
    private static let retryLater: Duration = .seconds(60)

    private func apply(_ new: [String: Any], diff: Bool, artwork: ArtworkChange) {
        payload = Self.merged(payload, new, diff: diff)
        if case .now(let latest) = artwork { adapterArtwork = latest }
        let old = track
        guard var next = Self.track(from: payload, now: .now) else {
            lookup?.cancel()
            setArtwork(nil)
            modeRead?.cancel()
            if modes != nil { modes = nil }
            if state != .idle { state = .idle }
            return
        }
        let changed = old?.key != next.key
        if let old, !changed {
            next = Self.carried(next, from: old, hasPosition: payload["elapsedTimeMicros"] != nil)
            next = Self.steadied(next, keeping: old)
        }
        // Artwork often lands a line after the title. A new track drops a looked-up image; an image
        // that merely went away mid-track stays up.
        if changed { setArtwork(adapterArtwork) } else if case .now(let latest?) = artwork { setArtwork(latest) }
        let source = old?.bundleID != next.bundleID
        if state != .active(next) { state = .active(next) }
        if source { readModes() }
        if changed { lookUpArtwork(for: next) }
    }

    /// A full payload replaces the kept one; a diff merges into it, and null removes a key.
    private static func merged(_ old: [String: Any], _ new: [String: Any], diff: Bool) -> [String: Any] {
        guard diff else { return new }
        var result = old
        for (key, value) in new { result[key] = value is NSNull ? nil : value }
        return result
    }

    private static func track(from payload: [String: Any], now: Date) -> Track? {
        guard let title = payload["title"] as? String,
              let bundle = payload["bundleIdentifier"] as? String else { return nil }
        func seconds(_ key: String) -> Double? { (payload[key] as? NSNumber).map { $0.doubleValue / 1_000_000 } }
        let playing = payload["playing"] as? Bool ?? false
        let reported = (payload["playbackRate"] as? NSNumber)?.doubleValue ?? 0
        return Track(
            title: title,
            artist: payload["artist"] as? String,
            album: payload["album"] as? String,
            duration: seconds("durationMicros").flatMap { $0 > 0 ? $0 : nil },
            elapsed: seconds("elapsedTimeMicros") ?? 0,
            stamp: seconds("timestampEpochMicros").map(Date.init(timeIntervalSince1970:)) ?? now,
            rate: playing ? (reported > 0 ? reported : 1) : 0,
            playing: playing,
            // Browsers report a helper process; the parent is the app the user knows.
            bundleID: payload["parentApplicationBundleIdentifier"] as? String ?? bundle)
    }

    /// On pause, browsers first report "paused" with an older position snapshot, then the real one, so the bar jumped
    /// back and forth. A paused report whose snapshot is older than Halo's and within 3 s of it keeps Halo's position
    /// (frozen now); a real seek (further away, or a newer snapshot) still moves it.
    static func steadied(_ next: Track, keeping old: Track, now: Date = .now) -> Track {
        guard !next.playing, next.stamp < old.stamp, abs(next.position(at: now) - old.position(at: now)) < 3 else { return next }
        var next = next
        next.elapsed = old.position(at: now)
        next.stamp = now
        return next
    }

    /// Firefox and Zen send duration and position only now and then (on pause, on setPositionState). A later line for
    /// the same track without them keeps the last duration and runs on from the last position at the current rate,
    /// so the scrubber stays up. A new track key starts clean (never called then).
    static func carried(_ next: Track, from old: Track, hasPosition: Bool, now: Date = .now) -> Track {
        var next = next
        if next.duration == nil { next.duration = old.duration }
        if !hasPosition {
            next.elapsed = old.position(at: now)
            next.stamp = now
        }
        return next
    }

    private static func flipped(_ track: Track, playing: Bool) -> Track {
        var track = track
        guard track.playing != playing else { return track }
        track.elapsed = track.position()
        track.stamp = .now
        track.playing = playing
        track.rate = playing ? 1 : 0
        return track
    }

    // MARK: Artwork

    /// `--demo`: a made-up track with gradient artwork, and no stream, so the real player is never read or sent to.
    private func showSample() {
        state = .active(Track(title: "Golden Hour", artist: "Demo Band", album: "Sample", duration: 214, elapsed: 83,
                              stamp: .now, rate: 1, playing: true, bundleID: "com.apple.Music"))
        let image = NSImage(size: NSSize(width: 256, height: 256), flipped: false) { rect in
            NSGradient(colors: [NSColor(red: 0.98, green: 0.36, blue: 0.45, alpha: 1), NSColor(red: 0.78, green: 0.29, blue: 0.93, alpha: 1),
                                NSColor(red: 0.42, green: 0.48, blue: 0.98, alpha: 1)])?.draw(in: rect, angle: -45)
            return true
        }
        setArtwork(image.tiffRepresentation.flatMap(Self.thumbnail))
    }

    private func setArtwork(_ new: Artwork?) {
        guard artwork !== new?.image else { return }
        artwork = new?.image
        tint = new?.tint
    }

    /// Artwork is only ever drawn at 20 pt and 64 pt, so a 256 px copy is plenty at 2x; a 3000 px cover is 36 MB decoded.
    private nonisolated static let artworkPixels = 256

    nonisolated static func thumbnail(_ data: Data) -> Artwork? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: artworkPixels,
              ] as CFDictionary) else { return nil }
        return Artwork(image: NSImage(cgImage: image, size: .zero), tint: tint(of: image))
    }

    /// Pulls `artworkData` out of a line's payload, so the base64 is never kept, and decodes it only
    /// when it differs from the last one (`seen`, a hash; 0 = none).
    nonisolated static func takeArtwork(from payload: inout [String: Any], diff: Bool, seen: inout Int) -> ArtworkChange {
        let value = payload.removeValue(forKey: "artworkData")
        if diff, value == nil { return .same }
        let base64 = value as? String ?? ""
        let hash = base64.isEmpty ? 0 : base64.hashValue
        guard hash != seen else { return .same }
        seen = hash
        return .now(Data(base64Encoded: base64).flatMap(thumbnail))
    }

    /// The adapter sent no image: ask the iTunes Search API once, then (browsers only) YouTube. The cancelled
    /// task and the track key are the token, so a slow answer never lands on a later track or over adapter artwork.
    /// Answers and misses are kept per key, so replaying or skipping back never asks again (misses for 30 min).
    private func lookUpArtwork(for track: Track) {
        lookup?.cancel()
        guard let artist = track.artist else { return }
        let key = track.key, title = track.title, browser = Self.browsers.contains(track.bundleID)
        if let kept = lookedUp[key], kept.art != nil || Date.now.timeIntervalSince(kept.at) < 30 * 60 {
            if let art = kept.art, artwork == nil { setArtwork(art) }
            return
        }
        lookup = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, self.artwork == nil, self.track?.key == key else { return }
            let found = await Self.findArtwork(title: title, artist: artist, browser: browser)
            // A network error looks like a miss, so it waits 30 min too: never a retry storm.
            guard !Task.isCancelled else { return }
            if self.lookedUp.count > 200 { self.lookedUp = [:] }
            self.lookedUp[key] = (found?.art, .now)
            guard let found, self.artwork == nil, self.track?.key == key else { return }
            self.setArtwork(found.art)
        }
    }

    @ObservationIgnored private var lookedUp: [String: (art: Artwork?, at: Date)] = [:]

    /// Browsers send only title and artist for web video (Zen sends no thumbnail at all).
    nonisolated static let browsers: Set<String> = [
        "app.zen-browser.zen", "org.mozilla.firefox", "com.google.Chrome", "com.apple.Safari",
        "company.thebrowser.Browser", "com.brave.Browser",
    ]

    /// iTunes first; a browser's track then falls back to the matching YouTube video's thumbnail.
    nonisolated static func findArtwork(title: String, artist: String, browser: Bool) async -> (art: Artwork, source: String)? {
        if let art = await storeArtwork(title: title, artist: artist) { return (art, "iTunes") }
        guard browser, !Task.isCancelled, let art = await videoArtwork(title: title, artist: artist) else { return nil }
        return (art, "YouTube")
    }

    private nonisolated static func storeArtwork(title: String, artist: String) async -> Artwork? {
        let song = cleanTitle(title, artist: artist), name = cleanArtist(artist)
        var search = URLComponents(string: "https://itunes.apple.com/search")
        search?.queryItems = [URLQueryItem(name: "term", value: "\(name) \(song)"),
                              URLQueryItem(name: "media", value: "music"),
                              URLQueryItem(name: "entity", value: "song"),
                              URLQueryItem(name: "limit", value: "5")]
        // The first result is often another version, so both names must match once cleaned.
        guard let url = search?.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let hit = results.first(where: {
                  sameSong($0["trackName"] as? String ?? "", by: $0["artistName"] as? String ?? "", as: title, by: artist)
              }),
              let small = hit["artworkUrl100"] as? String,
              let large = URL(string: small.replacingOccurrences(of: "100x100bb", with: "300x300bb")),
              let (bytes, _) = try? await URLSession.shared.data(from: large) else { return nil }
        return thumbnail(bytes)
    }

    /// YouTube's results page (no API key), first few videos only; the thumbnail of the first whose title is
    /// this song and which names this artist, in its title or as its channel.
    private nonisolated static func videoArtwork(title: String, artist: String) async -> Artwork? {
        var search = URLComponents(string: "https://www.youtube.com/results")
        search?.queryItems = [URLQueryItem(name: "search_query", value: "\(cleanArtist(artist)) \(cleanTitle(title, artist: artist))")]
        guard let url = search?.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en", forHTTPHeaderField: "Accept-Language")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let page = String(data: data, encoding: .utf8),
              let id = videoID(in: page, title: title, artist: artist),
              let thumb = URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"),
              let (bytes, _) = try? await URLSession.shared.data(from: thumb) else { return nil }
        return videoThumbnail(bytes)
    }

    /// shortcut: scrapes the page's embedded JSON by its key names; if YouTube renames them this finds nothing (no wrong art).
    nonisolated static func videoID(in page: String, title: String, artist: String) -> String? {
        func text(after key: String, in chunk: Substring) -> String? {
            guard let start = chunk.range(of: "\"\(key)\":{\"runs\":[{\"text\":\"") else { return nil }
            var raw = "", escaped = false
            for character in chunk[start.upperBound...] {
                if character == "\"" && !escaped { break }
                escaped = character == "\\" && !escaped
                raw.append(character)
            }
            return try? JSONSerialization.jsonObject(with: Data("\"\(raw)\"".utf8), options: .fragmentsAllowed) as? String
        }
        for chunk in page.components(separatedBy: "\"videoRenderer\":{\"videoId\":\"").dropFirst().prefix(8) {
            let id = chunk.prefix(while: { $0 != "\"" })
            guard id.count == 11, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
                  let video = text(after: "title", in: Substring(chunk)) else { continue }
            if sameSong(video, by: text(after: "ownerText", in: Substring(chunk)) ?? "", as: title, by: artist) { return String(id) }
        }
        return nil
    }

    /// A found song (title, artist or channel) is this track when the cleaned titles are equal and the artist
    /// is the found artist or channel, or is named in the found title.
    nonisolated static func sameSong(_ title: String, by artist: String, as wanted: String, by wantedArtist: String) -> Bool {
        let song = matchKey(cleanTitle(wanted, artist: wantedArtist)), name = matchKey(cleanArtist(wantedArtist))
        guard !song.isEmpty, !name.isEmpty, matchKey(cleanTitle(title, artist: wantedArtist)) == song else { return false }
        return matchKey(cleanArtist(artist)) == name || matchKey(title).contains(name)
    }

    /// Lowercased letters and digits only, accents folded: "Don't Stop" and "dont stop" are the same.
    nonisolated static func matchKey(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init)).lowercased()
    }

    /// YouTube channel names: "Adele - Topic", "AdeleVEVO", "Adele Official".
    nonisolated static func cleanArtist(_ artist: String) -> String {
        var name = artist.trimmingCharacters(in: .whitespaces)
        for tail in [" - Topic", "VEVO", " Official"] where name.count > tail.count && name.hasSuffix(tail) {
            name = String(name.dropLast(tail.count))
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// The song's own name out of a video title: "Artist - Song (Official Video) ft. X | Label" → "Song".
    nonisolated static func cleanTitle(_ title: String, artist: String?) -> String {
        var text = title
        // Everything after a pipe is channel or label noise.
        if let pipe = text.range(of: #"\s+[|｜]\s*"#, options: .regularExpression) { text = String(text[..<pipe.lowerBound]) }
        // Brackets that only describe the upload: (Official Video), [Official Audio], (Lyrics), (Visualizer), (HD) ...
        let noise = #"\s*[\(\[【]\s*[^\)\]】]*\b(official|video|audio|lyrics?|visuali[sz]er|hd|4k|mv|explicit)\b[^\)\]】]*[\)\]】]"#
        text = text.replacingOccurrences(of: noise, with: "", options: [.regularExpression, .caseInsensitive])
        // "Artist - Song" or "Song - Artist", only when that side really is the artist.
        if let artist {
            let name = matchKey(cleanArtist(artist))
            var parts = text.components(separatedBy: " - ").flatMap { $0.components(separatedBy: " – ") }
            if parts.count > 1, matchKey(parts.last!) == name { parts.removeLast() }
            else if parts.count > 1, matchKey(parts.first!) == name { parts.removeFirst() }
            text = parts.joined(separator: " - ")
        }
        // Featured artists, bracketed or not: "(feat. X)", "ft. X".
        text = text.replacingOccurrences(of: #"\s*[\(\[]\s*(feat|ft|featuring)\b\.?[^\)\]]*[\)\]]"#, with: "",
                                         options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"\s+(feat|ft|featuring)\b\.?\s.*$"#, with: "",
                                         options: [.regularExpression, .caseInsensitive])
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// hqdefault is 4:3 with the 16:9 frame letterboxed in it; keep the square centre (the art is drawn square or round).
    nonisolated static func videoThumbnail(_ data: Data) -> Artwork? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = CGFloat(full.width), height = CGFloat(full.height)
        let side = min(width * 9 / 16, height, width)
        guard let square = full.cropping(to: CGRect(x: (width - side) / 2, y: (height - side) / 2, width: side, height: side)) else { return nil }
        let pixels = min(Int(side), artworkPixels)
        guard let canvas = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        canvas.interpolationQuality = .high
        canvas.draw(square, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let small = canvas.makeImage() else { return nil }
        return Artwork(image: NSImage(cgImage: small, size: .zero), tint: tint(of: small))
    }

    private nonisolated static let renderer = CIContext(options: [.workingColorSpace: NSNull()])

    /// Average artwork colour with brightness forced up and saturation capped, so it reads on black.
    private nonisolated static func tint(of image: CGImage) -> Color? {
        let input = CIImage(cgImage: image)
        guard let average = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: input, kCIInputExtentKey: CIVector(cgRect: input.extent),
        ])?.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        renderer.render(average, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                        format: .RGBA8, colorSpace: nil)
        let colour = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                             blue: CGFloat(pixel[2]) / 255, alpha: 1)
        return Color(hue: colour.hueComponent, saturation: min(colour.saturationComponent, 0.6), brightness: 0.9)
    }

    // MARK: Self-check

    static func selfCheck() {
        let base: [String: Any] = [
            "title": "A", "artist": "B", "bundleIdentifier": "helper", "parentApplicationBundleIdentifier": "app",
            "playing": true, "playbackRate": 0, "durationMicros": 100_000_000, "elapsedTimeMicros": 10_000_000,
            "timestampEpochMicros": 1_000_000_000,
        ]
        let stamp = Date(timeIntervalSince1970: 1000)
        guard let sample = Self.track(from: base, now: stamp) else { preconditionFailure("a titled payload is a track") }
        precondition(sample.key == "A|B|" && sample.bundleID == "app" && sample.duration == 100 && sample.stamp == stamp)
        precondition(sample.rate == 1, "playing with a reported rate of 0 still moves")
        precondition(sample.position(at: stamp + 5) == 15 && sample.position(at: stamp + 500) == 100
                     && sample.position(at: stamp - 50) == 0, "position follows the clock and is clamped")

        let paused = merged(base, ["playing": false, "artist": NSNull()], diff: true)
        precondition(paused["artist"] == nil && paused["title"] != nil, "a diff merges and null removes")
        precondition(Self.track(from: paused, now: stamp)?.rate == 0)
        precondition(Self.track(from: merged(base, [:], diff: false), now: stamp) == nil, "an empty payload is idle")

        precondition(flipped(sample, playing: false).rate == 0 && flipped(sample, playing: true) == sample)
        // Pause: Halo froze at 20 s; a late report with an older snapshot (18 s) must not pull the bar back.
        var frozen = sample; frozen.elapsed = 20; frozen.stamp = stamp + 10; frozen.rate = 0; frozen.playing = false
        var stale = frozen; stale.elapsed = 18; stale.stamp = stamp
        precondition(steadied(stale, keeping: frozen, now: stamp + 11).position(at: stamp + 11) == 20, "a stale paused report keeps Halo's spot")
        var seek = stale; seek.elapsed = 60
        precondition(steadied(seek, keeping: frozen, now: stamp + 11).elapsed == 60, "a real seek still moves the bar")
        // Zen: a later line for the same track without duration or position keeps both and runs on while playing.
        var bare = base; bare["durationMicros"] = nil; bare["elapsedTimeMicros"] = nil; bare["timestampEpochMicros"] = nil
        guard let thin = Self.track(from: bare, now: stamp + 20) else { preconditionFailure() }
        let carriedOn = carried(thin, from: sample, hasPosition: false, now: stamp + 20)
        precondition(carriedOn.duration == 100 && carriedOn.position(at: stamp + 25) == 35, "a thin line keeps the scrubber running")
        var stopped = thin; stopped.playing = false; stopped.rate = 0
        precondition(carried(stopped, from: sample, hasPosition: false, now: stamp + 20).position(at: stamp + 40) == 30, "paused freezes it")
        precondition(carried(sample, from: carriedOn, hasPosition: true) == sample, "a line with position wins")

        // Browser titles: cleaned for the lookup, and only the same song by the same artist matches.
        precondition(cleanTitle("two faced - purc", artist: "purc") == "two faced")
        precondition(cleanTitle("Rick Astley - Never Gonna Give You Up (Official Music Video)", artist: "Rick Astley") == "Never Gonna Give You Up")
        precondition(cleanTitle("Song (feat. X) [Official Audio] | Label Records", artist: "Someone") == "Song")
        precondition(cleanTitle("Adele - Hello ft. Y (Lyrics)", artist: "AdeleVEVO") == "Hello")
        precondition(cleanTitle("Hello (Visualizer)", artist: nil) == "Hello" && cleanTitle("Up - Down", artist: "Me") == "Up - Down")
        precondition(cleanArtist("purc - Topic") == "purc" && cleanArtist("VEVO") == "VEVO")
        precondition(sameSong("two faced - purc", by: "purc", as: "two faced - purc", by: "purc"))
        precondition(sameSong("Two Faced", by: "purc - Topic", as: "two faced - purc", by: "purc"), "the artist's channel counts")
        precondition(sameSong("purc - two faced", by: "yoru boy songs", as: "two faced - purc", by: "purc"), "named in the title counts")
        precondition(!sameSong("two faced (slowed + reverb)", by: "purc", as: "two faced - purc", by: "purc"), "another version never matches")
        precondition(!sameSong("two faced", by: "Linkin Park", as: "two faced - purc", by: "purc"), "same name, other artist never matches")
        precondition(!sameSong("Juggernaut Drive x Two Faced - purc", by: "Inferno", as: "two faced - purc", by: "purc"))
        let page = #"x"videoRenderer":{"videoId":"AAAAAAAAAAA","title":{"runs":[{"text":"two faced (sped up)"}]},"ownerText":{"runs":[{"text":"purc"}]}"#
            + #""videoRenderer":{"videoId":"BBBBBBBBBBB","title":{"runs":[{"text":"two faced & more"}]}"#
            + #""videoRenderer":{"videoId":"CCCCCCCCCCC","title":{"runs":[{"text":"purc - two faced (Official Video)"}]}"#
        precondition(videoID(in: page, title: "two faced - purc", artist: "purc") == "CCCCCCCCCCC", "first matching video, escapes read")
        precondition(videoID(in: page, title: "other song", artist: "purc") == nil, "no matching video: no art")
        precondition(browsers.contains("app.zen-browser.zen") && !browsers.contains("com.apple.Music"))

        precondition(MediaCommand.seek(1.5).arguments == ["seek", "1500000"])
        precondition(MediaCommand.seek(-2).arguments == ["seek", "0"])
        PlayerScript.selfCheck()

        // A 600 px red square: comes back at 256 px with a tint; the base64 leaves the payload and decodes once.
        let side = 600
        guard let canvas = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { preconditionFailure() }
        canvas.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: side, height: side))
        guard let square = canvas.makeImage(),
              let png = NSBitmapImageRep(cgImage: square).representation(using: .png, properties: [:]) else { preconditionFailure() }
        var line: [String: Any] = ["title": "A", "artworkData": png.base64EncodedString()], seen = 0
        guard case .now(let small?) = takeArtwork(from: &line, diff: true, seen: &seen) else { preconditionFailure("artwork decodes") }
        precondition(small.image.size.width == CGFloat(artworkPixels) && small.tint != nil)
        precondition(line["artworkData"] == nil && line["title"] != nil)
        line["artworkData"] = png.base64EncodedString()
        if case .now = takeArtwork(from: &line, diff: false, seen: &seen) { preconditionFailure("the same image is not decoded twice") }
        var silent: [String: Any] = ["playing": false]
        if case .now = takeArtwork(from: &silent, diff: true, seen: &seen) { preconditionFailure("a diff without artwork changes nothing") }
        guard case .now(nil) = takeArtwork(from: &silent, diff: false, seen: &seen) else { preconditionFailure("a full line without artwork clears it") }
        // A 480x360 letterboxed thumbnail: the square centre of its 16:9 frame, at most 256 px.
        let wide = CGContext(data: nil, width: 480, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        wide.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); wide.fill(CGRect(x: 0, y: 0, width: 480, height: 360))
        guard let jpeg = NSBitmapImageRep(cgImage: wide.makeImage()!).representation(using: .jpeg, properties: [:]),
              let crop = videoThumbnail(jpeg) else { preconditionFailure("a thumbnail decodes") }
        precondition(crop.image.size == CGSize(width: artworkPixels, height: artworkPixels))
    }
}

// MARK: Shuffle and repeat

enum RepeatMode: Equatable { case off, one, all }
struct PlayerModes: Equatable { var shuffle: Bool; var repeating: RepeatMode }

/// Music and Spotify by AppleScript: MediaRemote does not report their modes. Needs the Automation
/// grant per app (one prompt each, the first time). Never launches a player that is not running.
private enum PlayerScript {
    static let music = "com.apple.Music", spotify = "com.spotify.client"
    static let notifications = ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"]
    /// NSAppleScript is not safe to run from two threads at once.
    private static let queue = DispatchQueue(label: "app.newitools.halo.playerscript")

    static func scriptable(_ bundle: String) -> Bool { bundle == music || bundle == spotify }

    static func read(_ bundle: String) async -> PlayerModes? {
        let body = bundle == music ? "return (shuffle enabled as text) & \",\" & (song repeat as text)"
                                   : "return (shuffling as text) & \",\" & (repeating as text)"
        return await run(bundle, body).flatMap { parse($0, spotify: bundle == spotify) }
    }

    static func set(_ bundle: String, shuffle: Bool) async {
        _ = await run(bundle, bundle == music ? "set shuffle enabled to \(shuffle)" : "set shuffling to \(shuffle)")
    }

    static func set(_ bundle: String, repeating: RepeatMode) async {
        let music = switch repeating { case .off: "off"; case .one: "one"; case .all: "all" }
        _ = await run(bundle, bundle == Self.music ? "set song repeat to \(music)" : "set repeating to \(repeating != .off)")
    }

    static func next(after mode: RepeatMode, in bundle: String) -> RepeatMode {
        switch mode {
        case .off: .all
        case .all: bundle == music ? .one : .off
        case .one: .off
        }
    }

    /// "false,off" from Music, "true,false" from Spotify.
    static func parse(_ text: String, spotify: Bool) -> PlayerModes? {
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let shuffle = Bool(parts[0]) else { return nil }
        let repeating: RepeatMode? = spotify ? Bool(parts[1]).map { $0 ? .all : .off }
                                             : ["off": .off, "one": .one, "all": .all][parts[1]]
        return repeating.map { PlayerModes(shuffle: shuffle, repeating: $0) }
    }

    private static func run(_ bundle: String, _ body: String) async -> String? {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else { return nil }
        let source = "tell application id \"\(bundle)\" to \(body)"
        return await withCheckedContinuation { done in
            queue.async {
                var error: NSDictionary?
                let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
                done.resume(returning: error == nil ? result?.stringValue ?? "" : nil)
            }
        }
    }

    static func selfCheck() {
        precondition(parse("false,off", spotify: false) == PlayerModes(shuffle: false, repeating: .off))
        precondition(parse("true, one", spotify: false) == PlayerModes(shuffle: true, repeating: .one))
        precondition(parse("true,true", spotify: true) == PlayerModes(shuffle: true, repeating: .all))
        precondition(parse("", spotify: false) == nil && parse("true,maybe", spotify: false) == nil)
        precondition(next(after: .all, in: music) == .one && next(after: .all, in: spotify) == .off)
        precondition(scriptable(music) && !scriptable("com.google.Chrome"))
    }
}
