import Foundation

/// The App Group folder where the share extension leaves items for the app.
/// One sub-folder ("slot") per item, named so they sort oldest first. A slot holds the file itself,
/// or `text.halotext` / `link.halolink` for text and links. No manifest to keep in step.
nonisolated struct SharedInbox: Sendable {
    /// From Info.plist, which takes it from Config/Halo.xcconfig's HALO_ID_PREFIX.
    static let groupID = Bundle.main.object(forInfoDictionaryKey: "HaloAppGroup") as? String ?? "group.app.newitools.halo.phone"
    let directory: URL

    /// nil when the App Group entitlement is missing.
    static var appGroup: SharedInbox? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)
            .map { SharedInbox(directory: $0.appending(path: "Inbox")) }
    }

    /// The Mac the app last saw connected, so the extension can say whether an item will send soon or is queued.
    static var reachableMacName: String? {
        get { UserDefaults(suiteName: groupID)?.string(forKey: "reachableMacName") }
        set { UserDefaults(suiteName: groupID)?.set(newValue, forKey: "reachableMacName") }
    }

    func newSlot() throws -> URL {
        // Microseconds: two items added in the same millisecond must still sort in the order they were added.
        let name = String(format: "%018.0f-%@", Date().timeIntervalSince1970 * 1_000_000, UUID().uuidString)
        let slot = directory.appending(path: name)
        try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
        return slot
    }

    func add(_ item: SendItem) throws {
        switch item {
        case .file(let url):
            // Already loaded straight into a slot by ItemLoader: nothing to copy.
            guard !url.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path) else { return }
            try FileManager.default.copyItem(at: url, to: newSlot().appending(path: url.lastPathComponent))
        case .text(let text):
            try Data(text.utf8).write(to: newSlot().appending(path: "text.halotext"))
        case .link(let url):
            try Data(url.absoluteString.utf8).write(to: newSlot().appending(path: "link.halolink"))
        }
    }

    var count: Int {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path).count) ?? 0
    }

    /// Empties the inbox. Files move to `outbox` (the app's own folder) so the inbox never grows.
    func drain(to outbox: URL) -> [SendItem] {
        let files = FileManager.default
        let slots = ((try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var items: [SendItem] = []
        for slot in slots {
            defer { try? files.removeItem(at: slot) }
            guard let file = try? files.contentsOfDirectory(at: slot, includingPropertiesForKeys: nil).first else { continue }
            switch file.pathExtension {
            case "halotext":
                if let text = try? String(contentsOf: file, encoding: .utf8) { items.append(.text(text)) }
            case "halolink":
                if let url = (try? String(contentsOf: file, encoding: .utf8)).flatMap(URL.init(string:)) { items.append(.link(url)) }
            default:
                let home = outbox.appending(path: slot.lastPathComponent)
                let moved = home.appending(path: file.lastPathComponent)
                do {
                    try files.createDirectory(at: home, withIntermediateDirectories: true)
                    try files.moveItem(at: file, to: moved)
                    items.append(.file(moved))
                } catch { continue }
            }
        }
        return items
    }
}
