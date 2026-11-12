import SwiftUI
import AppKit
import MacToolsKit
import Quartz

/// Files held in the notch. Holds URLs only: never moves, copies or reads the files.
@MainActor @Observable
final class TrayStore {
    private(set) var files: [URL] = []
    @ObservationIgnored private var file: URL?      // nil: memory only (self-check, before start)

    /// Reads the saved list and persists every later change to the same file.
    func open(_ file: URL) {
        self.file = file
        // shortcut: paths, so a renamed or moved file drops out; store url.bookmarkData() if that annoys.
        let paths = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        files = paths.map { URL(fileURLWithPath: $0) }
        prune()
    }

    func add(_ urls: [URL]) { set(Self.merged(urls, into: files)) }
    func remove(_ url: URL) { set(files.filter { $0 != url }) }
    func clear() { set([]) }
    func prune() { set(files.filter { FileManager.default.fileExists(atPath: $0.path) }) }

    /// File URLs only, deduped by standardized path, newest first. A file dropped again moves to the front.
    nonisolated static func merged(_ incoming: [URL], into existing: [URL]) -> [URL] {
        var seen = Set<String>()
        return (incoming.filter(\.isFileURL).map(\.standardizedFileURL) + existing)
            .filter { seen.insert($0.path).inserted }
    }

    private func set(_ new: [URL]) {
        guard new != files else { return }
        files = new
        guard let file, let data = try? JSONEncoder().encode(new.map(\.path)) else { return }
        try? data.write(to: file, options: .atomic)
    }
}

@MainActor @Observable
final class TrayModule: HaloModule, FileDropReceiver {
    let id = ModuleID.tray
    let title = "Tray"
    let symbol = "tray"
    let priority = 0
    @ObservationIgnored private let store = TrayStore()
    @ObservationIgnored private var dragWatch: Task<Void, Never>?
    @ObservationIgnored private var halo: HaloContext?

    init() {}

    func start(_ halo: HaloContext) {
        self.halo = halo
        store.open(HaloPaths.support.appendingPathComponent("tray.json"))
    }

    func stop() { dragWatch?.cancel() }

    func receive(_ urls: [URL]) { store.add(urls) }

    func expanded() -> AnyView {
        AnyView(TrayView(store: store, phone: halo?.registry.phone) { [weak self] in self?.watchDragOut() })
    }

    /// A drag session swallows the mouse up, so poll the button, then drop a file that was moved away.
    private func watchDragOut() {
        dragWatch?.cancel()
        dragWatch = Task { [store] in
            repeat {
                try? await Task.sleep(for: HaloMotion.dropSettle)
                if Task.isCancelled { return }
            } while NSEvent.pressedMouseButtons != 0
            store.prune()
        }
    }

    func selfCheck() {
        let a = URL(fileURLWithPath: "/tmp/a.txt"), b = URL(fileURLWithPath: "/tmp/b.txt")
        let c = URL(fileURLWithPath: "/tmp/c.txt")
        precondition(TrayStore.merged([a, b], into: []) == [a, b], "tray: dropped order is kept")
        precondition(TrayStore.merged([c], into: [a, b]) == [c, a, b], "tray: newest first")
        precondition(TrayStore.merged([b], into: [a, b]) == [b, a], "tray: a repeat moves to the front")
        precondition(TrayStore.merged([URL(fileURLWithPath: "/tmp/x/../a.txt"), a], into: []) == [a],
                     "tray: dedupe by standardized path")
        precondition(TrayStore.merged([URL(string: "https://example.com/a.txt")!], into: [a]) == [a],
                     "tray: file URLs only")
    }
}

// Tile sizes from spec 3.11; nothing else in Halo uses them.
private enum TrayLayout {
    static let tile = CGSize(width: 72, height: 92)
    static let icon: CGFloat = 40
}

private struct TrayView: View {
    let store: TrayStore
    let phone: (any PhoneLink)?
    let dragStarted: () -> Void

    var body: some View {
        Group {
            if store.files.isEmpty {
                HaloEmptyState("tray", "Tray Is Empty", detail: "Drag files onto the notch to hold them here.")
                    .transition(.opacity)
            } else {
                VStack(spacing: MT.Space.s8) {
                    HStack {
                        Text(store.files.count == 1 ? "1 File" : "\(store.files.count) Files")
                            .font(HaloType.label).textCase(.uppercase).tracking(HaloType.labelTracking)
                            .foregroundStyle(Color.mtInkMuted)
                            .contentTransition(.numericText())
                        Spacer()
                        HaloChip("Clear") { store.clear() }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: MT.Space.s8) {
                            ForEach(store.files, id: \.self) { url in
                                // Send To iPhone only while one is connected; folders cannot be sent.
                                let send = phone?.phoneName != nil && !url.hasDirectoryPath ? phone : nil
                                TrayTile(url: url, phone: send, dragStarted: dragStarted) { store.remove(url) }
                                    .transition(.scale(scale: HaloMetrics.contentRestScale).combined(with: .opacity))
                            }
                        }
                    }
                    .frame(height: TrayLayout.tile.height)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(.opacity)
            }
        }
        .animation(HaloMotion.nudge, value: store.files)
        .onAppear { store.prune() }
    }
}

private struct TrayTile: View {
    let url: URL
    let phone: (any PhoneLink)?
    let dragStarted: () -> Void
    let remove: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(spacing: MT.Space.s4) {
            // Workspace icon, never QuickLook: reading file contents would prompt for Desktop and Documents.
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: TrayLayout.icon, height: TrayLayout.icon)
            Text(url.lastPathComponent)
                .font(HaloType.caption).foregroundStyle(Color.mtInk)
                .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
        }
        .padding(MT.Space.s6)
        .frame(width: TrayLayout.tile.width, height: TrayLayout.tile.height, alignment: .top)
        .background(RoundedRectangle(cornerRadius: MT.Radius.row, style: .continuous)
            .fill(hover ? Color.mtFillHover : .clear))
        .contentShape(RoundedRectangle(cornerRadius: MT.Radius.row, style: .continuous))
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .onDrag {
            dragStarted()
            return NSItemProvider(contentsOf: url) ?? NSItemProvider()
        }
        .overlay(alignment: .topTrailing) {
            if hover {
                HaloIconButton("xmark", label: "Remove \(url.lastPathComponent)", size: .small, action: remove)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topLeading) {
            if hover, let phone {
                HaloIconButton("iphone.and.arrow.forward", label: "Send to iPhone", size: .small) { phone.sendToPhone([url]) }
                    .transition(.opacity)
            }
        }
        // Over the name while hovered; the name is in the tooltip and the accessibility label.
        .overlay(alignment: .bottom) {
            if hover {
                HStack(spacing: 0) {
                    HaloIconButton("eye", label: "Quick Look", size: .small) { FilePreview.show(url) }
                    if !url.hasDirectoryPath {
                        HaloIconButton("dot.radiowaves.up.forward", label: "AirDrop", size: .small) { FilePreview.airDrop(url) }
                    }
                }
                .background(Capsule().fill(Color.black))
                .transition(.opacity)
            }
        }
        .onHover { hover = $0 }
        .animation(MT.Motion.allowed(MT.Motion.quick), value: hover)
        .help(url.path)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(url.lastPathComponent)
        .accessibilityAction(named: "Open") { NSWorkspace.shared.open(url) }
        .accessibilityAction(named: "Remove", remove)
        .accessibilityAction(named: "Send to iPhone") { phone?.sendToPhone([url]) }
        .accessibilityAction(named: "Quick Look") { FilePreview.show(url) }
        .accessibilityAction(named: "AirDrop") { FilePreview.airDrop(url) }
    }
}

/// Quick Look and AirDrop for a tray file. Both open a system window, so Halo comes forward for it
/// (it is never the active app otherwise). Reading the file happens only here, on the owner's click.
@MainActor
private final class FilePreview: NSObject, QLPreviewPanelDataSource {
    private static let shared = FilePreview()
    private var url: URL?

    static func show(_ url: URL) {
        guard let panel = QLPreviewPanel.shared() else { return }
        shared.url = url
        NSApp.activate()
        panel.dataSource = shared
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    static func airDrop(_ url: URL) {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: [url]) else { return }
        NSApp.activate()
        service.perform(withItems: [url])
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { url as NSURL? }
    }
}
