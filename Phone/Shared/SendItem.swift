import Foundation
import UniformTypeIdentifiers
import ImageIO

/// One thing to send to the Mac. Shared by the app and the share extension.
nonisolated enum SendItem: Sendable, Equatable {
    case file(URL)
    case text(String)
    case link(URL)

    enum Kind: Sendable, Equatable { case photo, video, file, link, text }

    var kind: Kind {
        switch self {
        case .text: .text
        case .link: .link
        case .file(let url):
            switch UTType(filenameExtension: url.pathExtension) {
            case let type? where type.conforms(to: .image): .photo
            case let type? where type.conforms(to: .audiovisualContent): .video
            default: .file
            }
        }
    }

    var name: String {
        switch self {
        case .file(let url): url.lastPathComponent
        case .link(let url): url.host() ?? url.absoluteString
        case .text(let text): String(text.prefix(60))
        }
    }

    var byteCount: Int64? {
        switch self {
        case .file(let url): (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        case .text(let text): Int64(text.utf8.count)
        case .link: nil
        }
    }

    /// A small preview of an image file, read with ImageIO so the full image is never decoded. nil for anything else.
    func thumbnail(maxPixelSize: Int = 160) -> CGImage? {
        guard case .file(let url) = self, kind == .photo,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
