import Foundation
import Testing
@testable import HaloPhone

/// LiveLinkService against a real Mac side over Bonjour. Skipped unless HALO_E2E_DIR is set:
///   (cd ../Mac && swift run Halo --link-check "$DIR")            # headless Link module, pairing open
///   TEST_RUNNER_HALO_E2E_DIR="$DIR" xcodebuild test ... -only-testing:HaloPhoneTests/LiveLinkEndToEnd
/// The Mac side's own log (stdout) shows what arrived there: tray, pasteboard, timer.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HALO_E2E_DIR"] != nil))
struct LiveLinkEndToEnd {
    struct TimedOut: Error { let what: String }

    private func until(_ what: String, _ seconds: Double = 30, _ condition: () -> Bool) async throws {
        let end = Date.now.addingTimeInterval(seconds)
        while !condition() {
            guard Date.now < end else { throw TimedOut(what: what) }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @Test func pairSendReceiveClipboardMediaAndTimer() async throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["HALO_E2E_DIR"]))
        let defaults = try #require(UserDefaults(suiteName: "e2e-\(UUID().uuidString)"))
        let link = LiveLinkService(defaults: defaults)
        link.readClipboard = { .text("iPhone clipboard from the e2e test") }

        // Pair with the code the Mac side wrote down.
        link.start()
        try await until("pairing") { link.state == .pairing }
        try await until("code file", 10) { FileManager.default.fileExists(atPath: folder.appending(path: "code").path) }
        let code = try String(contentsOf: folder.appending(path: "code"), encoding: .utf8)
        try await link.pair(code: code)
        #expect(link.state == .connected(macName: "Halo Link Check"))
        #expect(link.pairedMacName == "Halo Link Check")

        // Clipboard both ways (before the shared text below, which lands on the Mac's clipboard too).
        #expect(try await link.fetchMacClipboard() == .text("Mac clipboard from the link check"))
        try await link.sendClipboard()

        // iPhone to Mac: a file and a piece of text.
        let outgoing = FileManager.default.temporaryDirectory.appending(path: "phone-to-mac.txt")
        try Data("Sent by the HaloPhone e2e test.\n".utf8).write(to: outgoing)
        await link.send(items: [.file(outgoing), .text("Text from the e2e test")])
        try await until("sent") { link.transfers.filter { $0.direction == .toMac }.allSatisfy { $0.state == .done } }
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "inbox/phone-to-mac.txt").path))

        // Mac to iPhone: the Mac side sends mac-to-phone.txt a second after connecting.
        try await until("received") {
            link.transfers.contains { $0.direction == .fromMac && $0.state == .done && $0.name == "mac-to-phone.txt" }
        }
        let arrived = try #require(link.transfers.first { $0.direction == .fromMac })
        guard case .file(let url) = arrived.item else { Issue.record("no file"); return }
        #expect(url.deletingLastPathComponent().resolvingSymlinksInPath().path
                == ReceivedFiles.directory.resolvingSymlinksInPath().path)
        #expect(try String(contentsOf: url, encoding: .utf8) == "Sent by Halo --link-check.\n")

        // Media: nothing plays in the headless check, so play/pause is declined; volume goes to its current level.
        await #expect(throws: LinkError.rejected) { try await link.media(.togglePlayPause) }
        let volume = try #require(Double(String(contentsOf: folder.appending(path: "volume"), encoding: .utf8)))
        if volume >= 0 { try await link.media(.setVolume(volume)) }

        // Actions: a timer starts; Focus cannot be switched on a Mac. Lock is never run here.
        try await link.action(.timer(seconds: 600, label: "E2E"))
        await #expect(throws: LinkError.rejected) { try await link.action(.focus(on: true)) }
    }
}
