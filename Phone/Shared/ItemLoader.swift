import Foundation
import UniformTypeIdentifiers

/// Turns what another app hands over (share sheet or drop) into a `SendItem`.
/// Everything here is nonisolated on purpose: NSItemProvider calls back on its own queue.
nonisolated enum ItemLoader {
    /// `makeFolder` returns a fresh folder for one file (an inbox slot, or a temp folder).
    static func load(_ provider: NSItemProvider, makeFolder: @Sendable @escaping () throws -> URL) async -> SendItem? {
        let isFile = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            || [UTType.image, .movie, .audio, .pdf, .archive].contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        if !isFile, provider.canLoadObject(ofClass: URL.self), let url = await object(URL.self, from: provider) {
            return .link(url)
        }
        if !isFile, provider.canLoadObject(ofClass: String.self), let text = await object(String.self, from: provider) {
            return .text(text)
        }
        // Prefer a real media type over the generic one so the copy keeps a useful extension.
        let preferred = [UTType.movie, .image, .audio, .pdf].first { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        guard let type = preferred?.identifier ?? provider.registeredTypeIdentifiers.first else { return nil }
        let suggested = provider.suggestedName
        return await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                // The URL is only valid inside this callback, so copy now.
                guard let url, let folder = try? makeFolder() else { return continuation.resume(returning: nil) }
                let copy = folder.appending(path: suggested.map { name in
                    url.pathExtension.isEmpty || name.hasSuffix("." + url.pathExtension) ? name : name + "." + url.pathExtension
                } ?? url.lastPathComponent)
                do {
                    try FileManager.default.copyItem(at: url, to: copy)
                    continuation.resume(returning: .file(copy))
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func object<T: _ObjectiveCBridgeable & Sendable>(_ type: T.Type, from provider: NSItemProvider) async -> T?
    where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: type) { value, _ in continuation.resume(returning: value) }
        }
    }

    static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Outbox/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
