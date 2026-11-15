import Foundation
import Testing
@testable import HaloPhone

@MainActor
private func makeDefaults() -> UserDefaults {
    let name = "halo-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@MainActor
private func makeHome(_ scenario: MockLinkService.Scenario) -> (HomeModel, MockLinkService) {
    let defaults = makeDefaults()
    let mock = MockLinkService(scenario: scenario, delays: .none, defaults: defaults)
    let model = HomeModel(link: mock, settings: AppSettings(defaults: defaults))
    model.inbox = nil
    mock.start()
    return (model, mock)
}

@MainActor
struct PairingTests {
    @Test func wrongCodeIsRejectedAndClearsTheField() async {
        let (_, mock) = makeHome(.pairing)
        let pairing = PairingModel(link: mock)
        pairing.code = "000000"
        await pairing.submit()
        #expect(pairing.phase == .wrongCode(typed: "000000"))
        #expect(pairing.code.isEmpty)
        #expect(mock.state == .pairing)
        pairing.code = "1"
        #expect(pairing.phase == .entering)
    }

    @Test func rightCodeConnectsAndRemembersTheMac() async {
        let (_, mock) = makeHome(.pairing)
        let pairing = PairingModel(link: mock)
        pairing.code = "12a3 456789"
        #expect(pairing.code == "123456")
        await pairing.submit()
        #expect(pairing.phase == .paired(macName: MockLinkService.macName))
        #expect(mock.state == .connected(macName: MockLinkService.macName))
        #expect(mock.pairedMacName == MockLinkService.macName)
    }

    @Test func keypadTypesDeletesAndPastes() {
        let (_, mock) = makeHome(.pairing)
        let pairing = PairingModel(link: mock)
        for digit in [4, 8, 2] { pairing.type(digit) }
        pairing.deleteLast()
        #expect(pairing.code == "48")
        pairing.paste("Code: 482 917")
        #expect(pairing.code == "482917")
        pairing.type(1)
        #expect(pairing.code == "482917")
        pairing.paste("no digits")
        #expect(pairing.code == "482917")
    }

    @Test func incompleteCodeDoesNothing() async {
        let (_, mock) = makeHome(.pairing)
        let pairing = PairingModel(link: mock)
        pairing.code = "123"
        await pairing.submit()
        #expect(pairing.phase == .entering)
    }
}

@MainActor
struct HomeTests {
    @Test func pairingStateOpensThePairingSheet() {
        let (model, _) = makeHome(.pairing)
        model.connectionChanged()
        #expect(model.sheet == .pairing)
    }

    @Test func everyConnectionStateHasAHeader() {
        #expect(ConnectionStatus(.searching).title == "Looking For Your Mac")
        #expect(ConnectionStatus(.pairing).action == .enterCode)
        #expect(ConnectionStatus(.connected(macName: "M")).tone == .good)
        #expect(ConnectionStatus(.failed(.macNotFound)).action == .tryAgain)
        #expect(ConnectionStatus(.failed(.localNetworkDenied)).action == .openSettings)
        #expect(ConnectionStatus(.failed(.pairingClosed)).action == .tryAgain)
    }

    @Test func sendingShowsProgressThenFinishes() async {
        let (model, mock) = makeHome(.connected)
        let before = mock.transfers.count
        await model.send([.text("hello"), .link(URL(string: "https://example.com")!)])
        #expect(model.sending.count == 2)
        await mock.waitForTransfers()
        #expect(model.sending.isEmpty)
        #expect(mock.transfers.count == before + 2)
        #expect(mock.transfers.prefix(2).allSatisfy { $0.state == .done })
    }

    @Test func itemsSentWhileSearchingWaitAndSayso() async {
        let (model, mock) = makeHome(.searching)
        await model.send([.text("later")])
        #expect(mock.transfers.first?.state == .waiting)
        #expect(model.notice == .info("Queued Until Your Mac Is Back"))
    }

    @Test func actionsFailHonestlyWhenNotConnected() async {
        let (model, _) = makeHome(.searching)
        await model.lockMac()
        #expect(model.notice == .failure("Could Not Reach Your Mac"))
        #expect(model.activity == nil)
    }

    @Test func focusToggles() async {
        let (model, mock) = makeHome(.connected)
        await model.toggleFocus()
        #expect(mock.focus == .on)
        await model.toggleFocus()
        #expect(mock.focus == .off)
    }

    @Test func macClipboardLandsOnThePhone() async {
        let (model, _) = makeHome(.connected)
        var copied: ClipboardContent?
        model.copyToClipboard = { copied = $0 }
        await model.fetchMacClipboard()
        #expect(copied != nil)
        #expect(model.notice == .info("Mac Clipboard Copied"))
    }

    @Test func mediaCommandsChangeTheTrack() async throws {
        let (_, mock) = makeHome(.connected)
        guard case .track(let first) = mock.nowPlaying else { Issue.record("no track"); return }
        try await mock.media(.togglePlayPause)
        try await mock.media(.setVolume(0.2))
        try await mock.media(.next)
        guard case .track(let second) = mock.nowPlaying else { Issue.record("no track"); return }
        #expect(second.title != first.title)
        #expect(second.playback == .paused)
        #expect(second.volume == 0.2)
    }

    @Test func incomingItemOpensItsSheetOnceAndArrivesAsAFile() async {
        let (model, mock) = makeHome(.connected)
        mock.simulateIncoming(.document)
        model.transfersChanged()
        guard case .incoming(let id) = model.sheet else { Issue.record("no incoming sheet"); return }
        let saver: @Sendable (URL, Bool) async -> PhotoSaveResult = { _, _ in .denied }
        let incoming = IncomingModel(transferID: id, link: mock, settings: model.settings, savePhoto: saver)
        await mock.waitForTransfers()
        #expect(incoming.phase == .ready)
        #expect(incoming.fileURL != nil)
        #expect(!incoming.canSaveToPhotos)
        model.sheet = nil
        model.transfersChanged()
        #expect(model.sheet == nil)
    }

    @Test func photosDeniedIsItsOwnState() async {
        let (model, mock) = makeHome(.connected)
        mock.simulateIncoming(.photo)
        await mock.waitForTransfers()
        let saver: @Sendable (URL, Bool) async -> PhotoSaveResult = { _, _ in .denied }
        let incoming = IncomingModel(transferID: mock.transfers[0].id, link: mock, settings: model.settings, savePhoto: saver)
        await incoming.saveToPhotos()
        #expect(incoming.phase == .photosDenied)
    }

    @Test func forgetGoesBackToPairing() async {
        let (_, mock) = makeHome(.pairing)
        try? await mock.pair(code: MockLinkService.correctCode)
        mock.forgetMac()
        #expect(mock.pairedMacName == nil)
        #expect(mock.nowPlaying == .unavailable)
    }
}

struct SharedInboxTests {
    @Test func itemsComeOutInOrderAndTheInboxEmpties() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "inbox-test-\(UUID().uuidString)")
        let inbox = SharedInbox(directory: root.appending(path: "Inbox"))
        let source = root.appending(path: "photo.png")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: source)

        try inbox.add(.text("hello"))
        try inbox.add(.link(URL(string: "https://apple.com")!))
        try inbox.add(.file(source))
        #expect(inbox.count == 3)

        let items = inbox.drain(to: root.appending(path: "Outbox"))
        #expect(items.count == 3)
        #expect(items[0] == .text("hello"))
        #expect(items[1] == .link(URL(string: "https://apple.com")!))
        guard case .file(let moved) = items[2] else { Issue.record("not a file"); return }
        #expect(moved.lastPathComponent == "photo.png")
        #expect(try Data(contentsOf: moved) == Data([1, 2, 3]))
        #expect(items[2].kind == .photo)
        #expect(inbox.count == 0)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }
}

@MainActor
struct FirstRunTests {
    @Test func stepsStartLookingOnlyOnAllowLocalNetwork() {
        let defaults = makeDefaults()
        let mock = MockLinkService(scenario: .searching, delays: .none, defaults: defaults)
        let setup = FirstRunModel(link: mock, defaults: defaults)
        #expect(setup.step == .openMac)
        setup.next()
        #expect(setup.step == .allowNetwork)
        #expect(mock.state == .idle)
        setup.next()
        #expect(setup.step == .typeCode)
        #expect(mock.state == .searching)
        setup.finish()
        #expect(defaults.bool(forKey: FirstRunModel.doneKey))
    }
}
