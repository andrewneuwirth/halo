import AppKit
import Observation

enum FocusState: Equatable { case off, on(name: String, symbol: String), unknown }

private let focusDB = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/DoNotDisturb/DB")

/// Reads the system's Focus files. They sit behind Full Disk Access: without it every read is `.unknown`.
@MainActor @Observable
final class FocusMonitor {
    private(set) var state: FocusState = .unknown
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var onChange: ((FocusState) -> Void)?

    /// `onChange` is not called for the first read, nor for a change to or from `.unknown`.
    func start(onChange: @escaping (FocusState) -> Void) {
        self.onChange = onChange
        state = Self.read()
        watch()
    }

    func stop() {
        source?.cancel()
        source = nil
        onChange = nil
    }

    /// Re-reads now, and starts watching if access arrived since launch.
    func refresh() {
        watch()
        let new = Self.read()
        guard new != state else { return }
        let old = state
        state = new
        if old != .unknown, new != .unknown { onChange?(new) }
    }

    // The files are replaced atomically, so the folder is watched, not the files.
    private func watch() {
        guard source == nil else { return }
        let descriptor = open(focusDB.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    nonisolated static func read() -> FocusState {
        guard let assertions = try? Data(contentsOf: focusDB.appendingPathComponent("Assertions.json")) else { return .unknown }
        return parse(assertions: assertions,
                     modes: try? Data(contentsOf: focusDB.appendingPathComponent("ModeConfigurations.json")))
    }

    // shortcut: a schedule-driven Focus can read as on slightly outside its hours; check the record's lifetime if it shows.
    nonisolated static func parse(assertions: Data, modes: Data?) -> FocusState {
        func store(_ data: Data?) -> [String: Any]? {
            guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return (json["data"] as? [[String: Any]])?.first
        }
        guard let assertionStore = store(assertions) else { return .unknown }
        guard let record = (assertionStore["storeAssertionRecords"] as? [[String: Any]])?.first else { return .off }

        let id = (record["assertionDetails"] as? [String: Any])?["assertionDetailsModeIdentifier"] as? String
        let configurations = store(modes)?["modeConfigurations"] as? [String: Any]
        let mode = (configurations?[id ?? ""] as? [String: Any])?["mode"] as? [String: Any]
        let symbol = mode?["symbolImageName"] as? String ?? ""
        // A mode can carry a symbol that is not a public SF Symbol.
        let known = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil
        return .on(name: mode?["name"] as? String ?? "Focus", symbol: known ? symbol : "moon.fill")
    }
}
