import Foundation

enum HaloPaths {
    /// ~/Library/Application Support/Halo, created on first use.
    static let support: URL = made(.applicationSupportDirectory, "Halo")
    /// ~/Library/Caches/com.example.halo, created on first use.
    static let caches: URL = made(.cachesDirectory, "com.example.halo")

    private static func made(_ directory: FileManager.SearchPathDirectory, _ name: String) -> URL {
        let url = FileManager.default.urls(for: directory, in: .userDomainMask)[0].appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

enum Shell {
    /// Runs a tool off the main thread. nil when it cannot launch or exits non-zero. Never blocks the UI.
    static func run(_ executable: String, _ arguments: [String]) async -> Data? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            // Read before waiting: a tool that fills the pipe would otherwise never exit.
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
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
