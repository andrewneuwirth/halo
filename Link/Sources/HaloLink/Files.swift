import CryptoKit
import Foundation

enum Files {
    /// Streams the file through the hash, a megabyte at a time.
    static func sha256(of url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) {}
        return Data(hash.finalize())
    }

    static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    /// Where an unfinished incoming file waits; named by its hash so a retry finds it.
    static func partialURL(inbox: URL, sha256: Data) -> URL {
        inbox.appendingPathComponent(".partial", isDirectory: true)
            .appendingPathComponent(sha256.map { String(format: "%02x", $0) }.joined() + ".part")
    }

    /// The peer chooses the name, so it is reduced to a plain, visible file name; a taken name gets a number.
    static func destination(inbox: URL, name: String) -> URL {
        var clean = (name as NSString).lastPathComponent.replacingOccurrences(of: "/", with: "_")
        while clean.hasPrefix(".") { clean.removeFirst() }
        if clean.isEmpty { clean = "file" }
        let base = (clean as NSString).deletingPathExtension, ext = (clean as NSString).pathExtension
        var url = inbox.appendingPathComponent(clean)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = inbox.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return url
    }
}
