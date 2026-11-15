import SwiftUI
import AppKit
import HaloLink

/// `Halo --link-check <folder>`: the Link module without the notch, for an end-to-end run against the iPhone app.
/// Pairing is open for the whole run. Nothing touches the real pasteboard, Keychain, tray file or Downloads:
/// a named pasteboard, keys in memory, and files under <folder>. Writes <folder>/code while a code is up,
/// <folder>/volume once a phone connects, then sends <folder>/mac-to-phone.txt to it. Logs to stdout.
@MainActor
enum LinkCheck {
    static func run(_ folder: URL) {
        let inbox = folder.appendingPathComponent("inbox")
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let outgoing = folder.appendingPathComponent("mac-to-phone.txt")
        try? Data("Sent by Halo --link-check.\n".utf8).write(to: outgoing)

        let board = NSPasteboard(name: NSPasteboard.Name("app.newitools.halo.link-check"))
        LinkModule.write(.text("Mac clipboard from the link check"), to: board)
        let link = LinkModule(.init(device: LinkDevice(id: "halo-link-check", name: "Halo Link Check"),
                                    store: InMemoryPairingStore(), inbox: inbox, pasteboard: board))
        let timer = TimerModule(), tray = TrayRecorder()
        let registry = ModuleRegistry([timer, tray, link])
        let halo = HaloContext(notch: NotchController(registry: registry), media: Media(), registry: registry)
        link.start(halo)
        link.openPairing()

        Task {
            for await state in Observations({ link.host.state }) {
                print("state: \(state)")
                if case .pairing(_, let code?) = state { try? Data(code.utf8).write(to: folder.appendingPathComponent("code")) }
                guard case .connected = state else { continue }
                try? Data(String(SystemVolume.read() ?? -1).utf8).write(to: folder.appendingPathComponent("volume"))
                try? await Task.sleep(for: .seconds(1))
                link.sendToPhone([outgoing])
            }
        }
        Task { for await note in Observations({ link.note }) { print("note: \(String(describing: note))") } }
        Task { for await state in Observations({ timer.state }) { print("timer: \(state)") } }
        Task {
            var seen = board.changeCount
            while true {
                try? await Task.sleep(for: .milliseconds(300))
                guard board.changeCount != seen else { continue }
                seen = board.changeCount
                print("pasteboard: \(String(describing: LinkModule.read(board)))")
            }
        }
        // Never outlive the test that started it; the timer is cleared so it never rings.
        Task {
            try? await Task.sleep(for: .seconds(600))
            timer.reset()
            exit(0)
        }
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { timer.reset(); exit(0) }
        term.resume()
        withExtendedLifetime(term) { RunLoop.main.run() }
    }
}

/// Stands in for the tray: logs what would be added to it.
@MainActor
private final class TrayRecorder: HaloModule, FileDropReceiver {
    let id = ModuleID.tray
    let title = "Tray"
    let symbol = "tray"
    func start(_ halo: HaloContext) {}
    func expanded() -> AnyView { AnyView(EmptyView()) }
    func receive(_ urls: [URL]) { print("tray: \(urls.map(\.lastPathComponent))") }
}
