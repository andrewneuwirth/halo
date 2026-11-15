import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Send To Mac" in any app's share sheet. It copies the items into the App Group inbox and
/// confirms; the app sends them when it comes to the front and whenever it connects (HomeModel.drainInbox).
// shortcut: no direct send from the extension (it would need its own HaloLinkClient, the shared Keychain
// pairing is already in place); add it if waiting for the app to open ever annoys.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let host = UIHostingController(rootView: ShareView(model: model) { [weak self] in self?.finish() })
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        // No auto close: the sheet shows what was added and where it goes, and Done closes it.
        Task { await model.save(providers) }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}

@Observable
final class ShareModel {
    enum Phase: Equatable {
        case saving
        /// The Mac was connected when the app last looked.
        case added(count: Int, macName: String)
        case queued(count: Int)
        case failed
    }
    private(set) var phase: Phase = .saving
    /// What was added, in order; the first one is shown.
    private(set) var items: [SendItem] = []
    private(set) var thumbnail: CGImage?

    func save(_ providers: [NSItemProvider]) async {
        guard let inbox = SharedInbox.appGroup else { return phase = .failed }
        for provider in providers {
            guard let item = await ItemLoader.load(provider, makeFolder: { try inbox.newSlot() }),
                  (try? inbox.add(item)) != nil else { continue }
            items.append(item)
        }
        guard let first = items.first else { return phase = .failed }
        thumbnail = first.thumbnail()
        phase = SharedInbox.reachableMacName.map { .added(count: items.count, macName: $0) } ?? .queued(count: items.count)
    }
}
