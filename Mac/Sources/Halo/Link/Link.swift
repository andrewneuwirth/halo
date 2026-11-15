import SwiftUI
import AppKit
import AudioToolbox
import CoreAudio
import HaloLink
import MacToolsKit

/// The iPhone link (../Link): shows the pairing code in the notch, puts what the phone sends into the
/// tray and the pasteboard, pushes Now Playing, and does what the phone asks (media, lock, timer).
/// No tab: it shows through its flash pill and opens on itself from "Pair iPhone" in the right-click menu.
@MainActor @Observable
final class LinkModule: HaloModule, PhoneLink, HaloLinkHostDelegate {
    /// Where things come from and go. `app()` for Halo; `--link-check` swaps in throwaway ones.
    struct Setup {
        var device: LinkDevice
        var store: PairingStore
        /// Received files land here, then join the tray (which holds their URLs, like a drop).
        var inbox: URL
        var pasteboard: NSPasteboard

        static func app() -> Setup {
            let defaults = UserDefaults.standard
            let id = defaults.string(forKey: "linkDeviceID") ?? UUID().uuidString
            defaults.set(id, forKey: "linkDeviceID")
            return Setup(device: LinkDevice(id: id, name: Host.current().localizedName ?? "Mac"),
                         store: KeychainPairingStore(service: Migration.keychainService("link")),
                         inbox: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0],
                         pasteboard: .general)
        }
    }

    /// Whether an unpaired phone may ask for a code. Closed unless the owner chose Pair iPhone, so nobody
    /// on the Wi-Fi can make a code appear.
    enum Pairing: Equatable { case closed, open }

    /// The last thing worth a flash pill.
    enum Note: Equatable {
        case paired(String)
        case received(String)
        case sent(String)
        case notSent(String)
        case clipboard
    }

    let id = ModuleID.link
    let title = "iPhone"
    let symbol = "iphone"
    let priority = 90           // a code on screen beats music and the timer
    let showsTab = false
    static let pairingWindow: Duration = .seconds(120)

    let host: HaloLinkHost
    private(set) var pairing = Pairing.closed
    private(set) var note: Note?

    @ObservationIgnored let setup: Setup
    @ObservationIgnored private var halo: HaloContext?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    /// The host's event stream has one reader for its whole life: a cancelled reader would end the stream for good.
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var pairingTimeout: Task<Void, Never>?
    /// What was last pushed: `.none` before the first push, `.some(nil)` for "nothing playing".
    @ObservationIgnored private var pushed: NowPlaying?? = .none
    @ObservationIgnored private var artworkCache: (image: NSImage, jpeg: Data?)?

    init(_ setup: Setup = .app()) {
        self.setup = setup
        host = HaloLinkHost(device: setup.device, store: setup.store, inbox: setup.inbox)
        host.acceptsNewDevices = false
    }

    var signal: HaloSignal {
        if case .pairing = host.state { return .urgent }     // hold the code up until it is typed or cancelled
        return pairing == .open ? .ambient : .none
    }

    // MARK: PhoneLink

    var phoneName: String? {
        if case .connected(let peer) = host.state { peer.name } else { nil }
    }

    var isPairingOpen: Bool { pairing == .open }

    func openPairing() {
        pairing = .open
        host.acceptsNewDevices = true
        // A fresh start also lifts the lock that five wrong codes put on pairing.
        if phoneName == nil { tasks.append(Task { await listen() }) }
        halo?.notch.expand(id)
        pairingTimeout?.cancel()
        pairingTimeout = Task { [weak self] in
            try? await Task.sleep(for: Self.pairingWindow)
            if !Task.isCancelled { self?.closePairing() }
        }
    }

    func closePairing() {
        pairingTimeout?.cancel()
        pairing = .closed
        host.acceptsNewDevices = false
        if case .pairing = host.state { host.cancelPairing() }
    }

    func forgetPhone() {
        guard case .connected(let peer) = host.state else { return }
        try? host.forget(peerID: peer.id)
    }

    func sendToPhone(_ urls: [URL]) {
        Task {
            for url in urls {
                do {
                    try await host.sendFile(at: url)
                    show(.sent(url.lastPathComponent))
                } catch {
                    show(.notSent(url.lastPathComponent))
                }
            }
        }
    }

    // MARK: Life

    func start(_ halo: HaloContext) {
        self.halo = halo
        host.delegate = self
        running = true
        if events == nil { events = Task { for await event in host.events { handle(event) } } }
        tasks += [
            Task { await listen() },
            Task { await followState() },
        ]
        pushed = .none
        watchMedia()
    }

    func stop() {
        running = false
        tasks.forEach { $0.cancel() }
        tasks = []
        closePairing()
        host.stop()
    }

    private func listen() async {
        // A failure shows in host.state (the page offers Try Again).
        try? await host.start()
    }

    private func followState() async {
        var previous = host.state
        for await state in Observations({ self.host.state }) {
            defer { previous = state }
            // Only a new pairing flashes: a paired phone reconnects every time its app comes forward.
            guard case .connected(let peer) = state, case .pairing = previous else { continue }
            closePairing()
            show(.paired(peer.name))
        }
    }

    private func handle(_ event: LinkEvent) {
        switch event {
        case .file(let url):
            halo?.registry.modules.lazy.compactMap { $0 as? FileDropReceiver }.first?.receive([url])
            show(.received(url.lastPathComponent))
        case .shared(.url(let link)) where Self.isWebLink(link):
            NSWorkspace.shared.open(link)
            show(.received(link.host() ?? link.absoluteString))
        case .shared(let item), .clipboard(let item):
            // Text, a non-web link or an image from the phone: onto the Mac's clipboard.
            Self.write(item, to: setup.pasteboard)
            show(.clipboard)
        case .clipboardRequested:
            // An empty text answers "nothing there", so the phone does not wait for a reply that never comes.
            let item = Self.read(setup.pasteboard) ?? .text("")
            Task { try? await host.sendClipboard(item) }
        case .transfer, .nowPlaying:
            break
        }
    }

    private func show(_ note: Note) {
        self.note = note
        halo?.notch.flash(id)
    }

    // MARK: Now Playing

    /// Pushes on every change of Media (track, play state, seek, artwork), never on a clock.
    private func watchMedia() {
        guard let media = halo?.media else { return }
        withObservationTracking {
            _ = (media.state, media.artwork)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard self?.running == true else { return }
                self?.pushNowPlaying()
                self?.watchMedia()
            }
        }
        pushNowPlaying()
    }

    private func pushNowPlaying() {
        guard let media = halo?.media else { return }
        let now = media.track.map { track in
            NowPlaying(title: track.title, artist: track.artist ?? "", album: track.album ?? "",
                       artwork: jpeg(media.artwork), duration: track.duration ?? 0, position: track.elapsed,
                       asOf: track.stamp, isPlaying: track.playing, sourceApp: track.bundleID, volume: SystemVolume.read())
        }
        guard pushed != .some(now) else { return }
        pushed = .some(now)
        Task { await host.pushNowPlaying(now) }
    }

    /// Media keeps artwork at 256 px already; it travels as JPEG with every push, encoded once per image.
    private func jpeg(_ image: NSImage?) -> Data? {
        guard let image else { return nil }
        if let artworkCache, artworkCache.image === image { return artworkCache.jpeg }
        let data = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            .flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) }
        artworkCache = (image, data)
        return data
    }

    // MARK: HaloLinkHostDelegate

    func haloLink(_ host: HaloLinkHost, perform command: HaloLinkMediaCommand, from peer: LinkDevice) async -> Bool {
        if case .volume(let level) = command {
            guard SystemVolume.set(level) else { return false }
            pushNowPlaying()
            return true
        }
        guard let media = halo?.media, media.track != nil else { return false }   // nothing to control
        switch command {
        case .playPause: media.send(.toggle)
        case .next: media.send(.next)
        case .previous: media.send(.previous)
        case .seek(let seconds): media.send(.seek(seconds))
        case .volume: break
        }
        return true
    }

    func haloLink(_ host: HaloLinkHost, perform action: HaloLinkMacAction, from peer: LinkDevice) async -> Bool {
        switch action {
        case .lock:
            return Self.lockScreen()
        case .timer(let seconds, _):
            // shortcut: the notch timer has no label, so the phone's label is dropped; add one to TimerState if wanted.
            guard let timer = halo?.registry.modules.lazy.compactMap({ $0 as? TimerStarter }).first else { return false }
            timer.startTimer(seconds: seconds)
            return true
        case .focus:
            // Halo only reads Focus (FocusMonitor); macOS has no public call to switch it, so the phone hears "rejected".
            return false
        }
    }

    /// The menu bar's "Lock Screen": login.framework's SACLockScreenImmediate, looked up at run time.
    private static func lockScreen() -> Bool {
        typealias Lock = @convention(c) () -> Int32
        guard let framework = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let symbol = dlsym(framework, "SACLockScreenImmediate") else { return false }
        _ = unsafeBitCast(symbol, to: Lock.self)()
        return true
    }

    // MARK: Pasteboard

    nonisolated static func isWebLink(_ url: URL) -> Bool {
        url.scheme == "http" || url.scheme == "https"
    }

    static func read(_ board: NSPasteboard) -> LinkItem? {
        if let string = board.string(forType: .string), !string.isEmpty {
            if let url = URL(string: string), isWebLink(url), url.host() != nil { return .url(url) }
            return .text(string)
        }
        if let png = board.data(forType: .png) { return .image(png, type: "public.png") }
        if let tiff = board.data(forType: .tiff),
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            return .image(png, type: "public.png")
        }
        return nil
    }

    static func write(_ item: LinkItem, to board: NSPasteboard) {
        board.clearContents()
        switch item {
        case .text(let text): board.setString(text, forType: .string)
        case .url(let url): board.setString(url.absoluteString, forType: .string)
        case .image(let data, let type): board.setData(data, forType: NSPasteboard.PasteboardType(type))
        }
    }

    /// "482913" -> "482 913", easier to read off the notch.
    nonisolated static func spaced(_ code: String) -> String {
        code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
    }

    // MARK: Views

    func compactLeading(_ slot: PillSlot) -> AnyView { AnyView(LinkPill(module: self, leading: true)) }
    func compactTrailing(_ slot: PillSlot) -> AnyView { AnyView(LinkPill(module: self, leading: false)) }
    func expanded() -> AnyView { AnyView(LinkPage(module: self)) }

    func selfCheck() {
        precondition(Self.spaced("482913") == "482 913" && Self.spaced("12") == "12", "link: code spacing")
        precondition(Self.isWebLink(URL(string: "https://a.com")!) && !Self.isWebLink(URL(string: "file:///etc/hosts")!),
                     "link: only web links open by themselves")
    }
}

/// The Mac's output volume, 0...1, through CoreAudio (public API, no AppleScript).
enum SystemVolume {
    private static var address = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                            mScope: kAudioDevicePropertyScopeOutput,
                                                            mElement: kAudioObjectPropertyElementMain)

    private static func output() -> AudioDeviceID? {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var where_ = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    static func read() -> Double? {
        guard let device = output() else { return nil }
        var volume = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr ? Double(volume) : nil
    }

    static func set(_ level: Double) -> Bool {
        guard let device = output() else { return false }
        var volume = Float32(min(max(level, 0), 1))
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume) == noErr
    }
}

/// Both collapsed slots: the code while pairing, "waiting" wings while pairing is open, else the last note.
private struct LinkPill: View {
    let module: LinkModule
    let leading: Bool

    var body: some View {
        if case .pairing(_, let code?) = module.host.state {
            if leading { label("iphone", "Code") } else { Text(LinkModule.spaced(code)) }
        } else if module.pairing == .open {
            Image(systemName: leading ? "iphone" : "antenna.radiowaves.left.and.right")
                .accessibilityLabel("Waiting For iPhone")
        } else {
            switch module.note {
            case .paired(let name): if leading { label("iphone", name) } else { Text("Paired") }
            case .received(let name): if leading { label("arrow.down.circle", "iPhone") } else { Text(name) }
            case .sent(let name): if leading { label("arrow.up.circle", "Sent") } else { Text(name) }
            case .notSent(let name): if leading { label("exclamationmark.triangle", "Not Sent") } else { Text(name) }
            case .clipboard: if leading { label("doc.on.clipboard", "iPhone") } else { Text("Copied") }
            case nil: EmptyView()
            }
        }
    }

    private func label(_ symbol: String, _ name: String) -> some View {
        HStack(spacing: MT.Space.s4) {
            Image(systemName: symbol)
            Text(name)
        }
    }
}

private struct LinkPage: View {
    let module: LinkModule

    var body: some View {
        Group {
            switch module.host.state {
            case .pairing(let peer, let code?):
                VStack(spacing: MT.Space.s6) {
                    Text("Pairing Code")
                        .font(HaloType.label).textCase(.uppercase).tracking(HaloType.labelTracking)
                        .foregroundStyle(Color.mtInkMuted)
                    Text(LinkModule.spaced(code)).font(HaloType.display).foregroundStyle(Color.mtInk)
                        .accessibilityLabel(code.map(String.init).joined(separator: " "))
                    Text("Type it on \(peer.name).").font(HaloType.body).foregroundStyle(Color.mtInkMuted).lineLimit(2)
                    HaloChip("Cancel") { module.closePairing() }
                }
            case .connected(let peer):
                HaloEmptyState("iphone", peer.name,
                               detail: "Connected. Hover a file in the tray to send it to your iPhone.")
            case .failed:
                HaloEmptyState("exclamationmark.triangle", "iPhone Link Is Off",
                               detail: "Halo could not listen on this network.", actionTitle: "Try Again") { module.openPairing() }
            case .idle, .discovering, .connecting, .pairing:
                if module.pairing == .open {
                    HaloEmptyState("antenna.radiowaves.left.and.right", "Waiting For iPhone",
                                   detail: "Open Halo on your iPhone, on the same Wi-Fi.", actionTitle: "Cancel") { module.closePairing() }
                } else {
                    HaloEmptyState("iphone", "No iPhone Connected",
                                   detail: "Pair one to send files, the clipboard and Now Playing.", actionTitle: "Pair iPhone") { module.openPairing() }
                }
            }
        }
        .animation(HaloMotion.nudge, value: module.host.state)
    }
}
