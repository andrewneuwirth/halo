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
        Task {
            await model.save(providers)
            if model.phase != .failed {
                try? await Task.sleep(for: .seconds(1.6))
                finish()
            }
        }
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

    func save(_ providers: [NSItemProvider]) async {
        guard let inbox = SharedInbox.appGroup else { return phase = .failed }
        var count = 0
        for provider in providers {
            guard let item = await ItemLoader.load(provider, makeFolder: { try inbox.newSlot() }),
                  (try? inbox.add(item)) != nil else { continue }
            count += 1
        }
        guard count > 0 else { return phase = .failed }
        phase = SharedInbox.reachableMacName.map { .added(count: count, macName: $0) } ?? .queued(count: count)
    }
}

struct ShareView: View {
    let model: ShareModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: Theme.Space.s12) {
            switch model.phase {
            case .saving:
                ProgressView()
                Text("Getting It Ready").font(Theme.Font.title).foregroundStyle(Color.haloInk)
            case .added(let count, let macName):
                Image(systemName: "checkmark.circle.fill").font(Theme.Font.glyphLarge).foregroundStyle(Color.haloGood)
                Text(count == 1 ? "Added To Halo" : "\(count) Items Added To Halo").font(Theme.Font.title).foregroundStyle(Color.haloInk)
                Text("Open Halo to send to \(macName).").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            case .queued(let count):
                Image(systemName: "clock.fill").font(Theme.Font.glyphLarge).foregroundStyle(Color.haloWarn)
                Text(count == 1 ? "Queued For Your Mac" : "\(count) Items Queued For Your Mac").font(Theme.Font.title).foregroundStyle(Color.haloInk)
                Text("Your Mac is not reachable right now. Halo sends this when it connects.")
                    .font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            case .failed:
                Image(systemName: "xmark.circle.fill").font(Theme.Font.glyphLarge).foregroundStyle(Color.haloBad)
                Text("Could Not Add This").font(Theme.Font.title).foregroundStyle(Color.haloInk)
                Text("Halo could not read what was shared.").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                Button("Close", action: close).buttonStyle(.glass)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(Theme.Space.s26)
        .frame(maxWidth: 320)
        .glassCard()
        .padding(Theme.Space.screen)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .onTapGesture(perform: close)
        .accessibilityElement(children: .combine)
        .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.phase)
    }
}
