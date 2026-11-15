import Foundation
import Observation
import Photos

nonisolated enum PhotoSaveResult: Sendable { case saved, denied, failed }

nonisolated enum PhotoSaver {
    /// Add-only access: Halo never reads the library.
    static func save(_ url: URL, isVideo: Bool) async -> PhotoSaveResult {
        switch await PHPhotoLibrary.requestAuthorization(for: .addOnly) {
        case .authorized, .limited: break
        default: return .denied
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: isVideo ? .video : .photo, fileURL: url, options: nil)
            }
            return .saved
        } catch {
            return .failed
        }
    }
}

/// One item arriving from the Mac, from first byte to saved.
@Observable
final class IncomingModel {
    enum Phase: Equatable {
        case receiving(Double)
        /// Arrived; waiting for the person to choose.
        case ready
        case savingToPhotos
        case savedToPhotos
        case savedToFiles
        case photosDenied
        case failed
    }

    let transferID: Transfer.ID
    /// What the person did after it arrived. The receiving and failed phases come from the transfer itself.
    private var outcome: Phase?

    private let link: any LinkService
    private let settings: AppSettings
    private let savePhoto: @Sendable (URL, Bool) async -> PhotoSaveResult

    init(transferID: Transfer.ID, link: any LinkService, settings: AppSettings,
         savePhoto: @escaping @Sendable (URL, Bool) async -> PhotoSaveResult = PhotoSaver.save) {
        self.transferID = transferID
        self.link = link
        self.settings = settings
        self.savePhoto = savePhoto
    }

    var transfer: Transfer? { link.transfers.first { $0.id == transferID } }

    var phase: Phase {
        #if DEBUG
        // Screenshot hook: `-incomingProgress 0.67` holds the sheet at that point of receiving.
        let held = UserDefaults.standard.double(forKey: "incomingProgress")
        if held > 0 { return .receiving(held) }
        #endif
        guard let transfer else { return .failed }
        switch transfer.state {
        case .waiting: return .receiving(0)
        case .inProgress(let fraction): return .receiving(fraction)
        case .failed: return .failed
        case .done: return outcome ?? .ready
        }
    }

    var fileURL: URL? {
        if case .file(let url) = transfer?.item { url } else { nil }
    }

    var canSaveToPhotos: Bool { transfer?.kind == .photo || transfer?.kind == .video }

    /// Called when the file has fully arrived: applies the "Received Files" setting.
    func arrived() async {
        guard phase == .ready else { return }
        switch settings.destination {
        case .ask: break
        case .files: outcome = .savedToFiles   // it already sits in Halo's folder in Files
        case .photos: if canSaveToPhotos { await saveToPhotos() } else { outcome = .savedToFiles }
        }
    }

    func saveToPhotos() async {
        guard let fileURL, canSaveToPhotos else { return }
        outcome = .savingToPhotos
        switch await savePhoto(fileURL, transfer?.kind == .video) {
        case .saved: outcome = .savedToPhotos
        case .denied: outcome = .photosDenied
        case .failed: outcome = .failed
        }
    }
}
