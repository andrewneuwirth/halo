// Try HaloLink by hand: `swift run halolink-demo host` in one terminal, `swift run halolink-demo client` in another.
import Foundation
import HaloLink
import Observation

@MainActor final class Printer: HaloLinkHostDelegate {
    func haloLink(_ host: HaloLinkHost, perform command: MediaCommand, from peer: LinkDevice) async -> Bool {
        print("media command from \(peer.name): \(command)")
        return true
    }
    func haloLink(_ host: HaloLinkHost, perform action: MacAction, from peer: LinkDevice) async -> Bool {
        print("action from \(peer.name): \(action) (the demo only prints it)")
        return true
    }
}

func show(_ event: LinkEvent) {
    switch event {
    case .file(let url): print("received file: \(url.path)")
    case .shared(let item): print("received: \(item)")
    case .clipboard(let item): print("clipboard: \(item)")
    case .clipboardRequested: print("the other side asks for the clipboard: answer with `clip <text>`")
    case .transfer(let transfer):
        if case .running = transfer.state { break }
        print("transfer \(transfer.name): \(transfer.state)")
    case .nowPlaying(let nowPlaying): print("now playing: \(nowPlaying.map { "\($0.title) by \($0.artist), \($0.isPlaying ? "playing" : "paused")" } ?? "nothing")")
    }
}

setvbuf(stdout, nil, _IOLBF, 0)   // lines appear at once when piped too
let mode = CommandLine.arguments.dropFirst().first
guard mode == "host" || mode == "client" else {
    print("""
    usage: halolink-demo host | client
      host:   file <path> | clip <text> | getclip | np <title>
      client: <6-digit code> | file <path> | text <text> | link <url> | clip <text> | getclip
              play | next | prev | seek <seconds> | vol <0-1> | lock | timer <seconds> <label> | focus
    """)
    exit(64)
}
let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("halolink-demo-\(mode!)")
let store = KeychainPairingStore(service: "halolink-demo-\(mode!)")
let lines = FileHandle.standardInput.bytes.lines
print("inbox: \(inbox.path)")

func report(_ work: () async throws -> Void) async {
    do { try await work() } catch { print("failed: \(error)") }
}

if mode == "host" {
    let host = HaloLinkHost(device: LinkDevice(id: "demo-host", name: Host.current().localizedName ?? "Mac"), store: store, inbox: inbox)
    let printer = Printer()
    host.delegate = printer
    Task { for await event in host.events { show(event) } }
    Task { for await state in Observations({ host.state }) { print("state: \(state)") } }
    try await host.start()
    for try await line in lines {
        let (word, rest) = split(line)
        await report {
            switch word {
            case "file": try await host.sendFile(at: URL(fileURLWithPath: rest))
            case "clip": try await host.sendClipboard(.text(rest))
            case "getclip": try await host.requestClipboard()
            case "np": await host.pushNowPlaying(NowPlaying(title: rest, artist: "Demo", duration: 180, isPlaying: true, sourceApp: "halolink-demo"))
            default: print("unknown: \(word)")
            }
        }
    }
} else {
    let client = HaloLinkClient(device: LinkDevice(id: "demo-client", name: "Demo Phone"), store: store, inbox: inbox)
    Task { for await event in client.events { show(event) } }
    Task { for await state in Observations({ client.state }) { print("state: \(state)") } }
    Task {
        // Paired Macs connect by themselves; a new one needs this first connect, then the code.
        for await hosts in Observations({ client.hosts }) {
            if client.state == .discovering, let first = hosts.first { client.connect(to: first) }
        }
    }
    client.startDiscovery()
    for try await line in lines {
        let (word, rest) = split(line)
        await report {
            switch word {
            case "file": try await client.sendFile(at: URL(fileURLWithPath: rest))
            case "text": try await client.send(.text(rest))
            case "link": try await client.send(.url(URL(string: rest) ?? URL(fileURLWithPath: rest)))
            case "clip": try await client.sendClipboard(.text(rest))
            case "getclip": try await client.requestClipboard()
            case "play": try await client.send(.playPause)
            case "next": try await client.send(.next)
            case "prev": try await client.send(.previous)
            case "seek": try await client.send(.seek(seconds: Double(rest) ?? 0))
            case "vol": try await client.send(.volume(Double(rest) ?? 0.5))
            case "lock": try await client.perform(.lock)
            case "timer":
                let (seconds, label) = split(rest)
                try await client.perform(.timer(seconds: Int(seconds) ?? 60, label: label))
            case "focus": try await client.perform(.focus(on: nil))
            default: Int(word) != nil ? client.submitPairingCode(word) : print("unknown: \(word)")
            }
        }
    }
}

func split(_ line: String) -> (String, String) {
    let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
    return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
}
