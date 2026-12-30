import Carbon.HIToolbox
import Foundation

enum HaloPaths {
    /// ~/Library/Application Support/Halo, created on first use.
    static let support: URL = made(.applicationSupportDirectory, "Halo")
    /// ~/Library/Caches/<bundle id>, created on first use.
    static let caches: URL = made(.cachesDirectory, Bundle.main.bundleIdentifier ?? "app.newitools.Halo")
    /// `--demo <folder>`, for screenshots: the tray, notes, weather and agent inbox are read from <folder> instead
    /// (so no real files, notes, place or alerts show) and Now Playing shows a sample track. nil normally.
    static let demo: URL? = CommandLine.arguments.firstIndex(of: "--demo")
        .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? URL(fileURLWithPath: CommandLine.arguments[$0 + 1]) : nil }
    /// Where the user's data lives: `support`, or the demo folder. Sleep and update files always stay in `support`.
    static var data: URL { demo ?? support }

    private static func made(_ directory: FileManager.SearchPathDirectory, _ name: String) -> URL {
        let url = FileManager.default.urls(for: directory, in: .userDomainMask)[0].appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

enum Shell {
    /// Runs a tool off the main thread. nil when it cannot launch or exits non-zero. Never blocks the UI.
    static func run(_ executable: String, _ arguments: [String]) async -> Data? {
        guard let result = await capture(executable, arguments), result.status == 0 else { return nil }
        return result.out
    }

    /// Like `run`, but keeps the exit status and stderr (tools such as `npm outdated` exit 1 with a good answer).
    /// `path` replaces PATH for tools that find others through it (npm needs node). nil when it cannot launch.
    static func capture(_ executable: String, _ arguments: [String], path: String? = nil,
                        environment: [String: String] = [:]) async -> (status: Int32, out: Data, err: String)? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            var env = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            if let path { env["PATH"] = path }
            process.environment = env
            let output = Pipe()
            process.standardOutput = output
            // stderr to a file: a second pipe could fill while stdout is being read, and both would hang.
            let errFile = FileManager.default.temporaryDirectory.appending(path: "halo-shell-\(UUID().uuidString)")
            FileManager.default.createFile(atPath: errFile.path, contents: nil)
            defer { try? FileManager.default.removeItem(at: errFile) }
            process.standardError = (try? FileHandle(forWritingTo: errFile)) ?? FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            // Read before waiting: a tool that fills the pipe would otherwise never exit.
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let err = (try? String(contentsOf: errFile, encoding: .utf8)) ?? ""
            return (process.terminationStatus, data, err)
        }.value
    }
}

/// Append-only diagnostic logs in ~/Library/Logs/Halo/<name>.log (LockScreen, HUD). Rare events only, never per frame.
enum HaloLog {
    static let folder: URL = {
        let url = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Halo")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func write(_ name: String, _ message: String) {
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
        let line = Data("\(stamp) \(message)\n".utf8)
        let url = folder.appending(path: name + ".log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: url)
        }
    }
}

/// A global shortcut, live until released. Carbon hot keys need no Accessibility grant. nil if the keys are taken.
@MainActor
final class HotKey {
    private let id: UInt32
    private let action: () -> Void
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init?(id: UInt32, key code: Int, modifiers: Int, action: @escaping () -> Void) {
        self.id = id
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            let hotKey = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated {
                // Every handler sees every Halo shortcut: pass on the ones that belong to another.
                guard pressed.id == hotKey.id else { return OSStatus(eventNotHandledErr) }
                hotKey.action()
                return noErr
            }
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard RegisterEventHotKey(UInt32(code), UInt32(modifiers), EventHotKeyID(signature: OSType(0x48414C4F), id: id),   // "HALO"
                                  GetApplicationEventTarget(), 0, &key) == noErr else { return nil }
    }

    isolated deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
}
