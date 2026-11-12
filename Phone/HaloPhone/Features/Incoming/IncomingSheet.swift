import SwiftUI
import UniformTypeIdentifiers

/// An item arriving from the Mac: progress first, then Save To Photos / Save To Files / Share.
struct IncomingSheet: View {
    @State var model: IncomingModel
    let macName: String
    let accent: Color

    @State private var isExporting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: Theme.Space.s18) {
                    preview
                    VStack(spacing: Theme.Space.s4) {
                        Text(model.transfer?.name ?? "Item Removed").font(Theme.Font.section).foregroundStyle(Color.haloInk)
                        Text("From \(macName)").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    content
                }
                .padding(Theme.Space.screen)
                .frame(maxWidth: .infinity)
                .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.phase)
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .tint(accent)
        .presentationDetents([.medium, .large])
        .task(id: model.phase == .ready) { await model.arrived() }
        .fileExporter(isPresented: $isExporting, document: model.fileURL.map(ExportFile.init),
                      contentType: model.fileURL.flatMap { UTType(filenameExtension: $0.pathExtension) } ?? .data,
                      defaultFilename: model.fileURL?.lastPathComponent) { result in
            if case .success = result { model.exportedToFiles() }
        }
    }

    @ViewBuilder
    private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        if model.transfer?.kind == .photo, let image = model.fileURL.flatMap({ UIImage(contentsOfFile: $0.path) }) {
            Image(uiImage: image).resizable().scaledToFill().frame(width: 96, height: 96).clipShape(shape).accessibilityHidden(true)
        } else {
            shape.fill(Color.haloFillInset).frame(width: 96, height: 96)
                .overlay { Image(systemName: model.transfer?.kind.symbol ?? "doc").font(Theme.Font.glyphLarge).foregroundStyle(Color.haloInkMuted) }
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .receiving(let fraction):
            VStack(spacing: Theme.Space.s8) {
                ProgressView(value: fraction)
                Text("Receiving \(fraction.formatted(.percent.precision(.fractionLength(0))))")
                    .font(Theme.Font.digits).foregroundStyle(Color.haloInkMuted)
            }
        case .ready:
            VStack(spacing: Theme.Space.s8) {
                if model.canSaveToPhotos {
                    primary("Save To Photos", "photo.badge.plus") { Task { await model.saveToPhotos() } }
                    secondary("Save To Files", "folder") { isExporting = true }
                } else {
                    primary("Save To Files", "folder") { isExporting = true }
                }
                share
            }
        case .savingToPhotos:
            HStack(spacing: Theme.Space.s8) {
                ProgressView()
                Text("Saving To Photos").font(Theme.Font.title).foregroundStyle(Color.haloInk)
            }
        case .savedToPhotos:
            result("checkmark.circle.fill", .haloGood, "Saved To Photos", nil)
            VStack(spacing: Theme.Space.s8) { share; done }
        case .savedToFiles:
            result("checkmark.circle.fill", .haloGood, "Saved To Files", "It is in the Halo folder in the Files app.")
            VStack(spacing: Theme.Space.s8) { share; done }
        case .photosDenied:
            result("exclamationmark.triangle.fill", .haloWarn, "Halo Cannot Add To Photos",
                   "Allow Halo to add photos in Settings. It never sees the photos already there.")
            VStack(spacing: Theme.Space.s8) {
                primary("Open Settings", "gearshape") { SystemSettings.open() }
                secondary("Save To Files", "folder") { isExporting = true }
            }
        case .failed:
            result("xmark.circle.fill", .haloBad, "Did Not Arrive", "The connection dropped before it finished. Send it again from your Mac.")
            done
        }
    }

    private func result(_ symbol: String, _ color: Color, _ title: String, _ detail: String?) -> some View {
        VStack(spacing: Theme.Space.s8) {
            Image(systemName: symbol).font(Theme.Font.glyphLarge).foregroundStyle(color)
            Text(title).font(Theme.Font.title).foregroundStyle(Color.haloInk)
            if let detail { Text(detail).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func primary(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(Theme.Font.title).foregroundStyle(Color.haloOnAccent)
                .frame(maxWidth: .infinity, minHeight: Theme.Space.tap)
        }
        .buttonStyle(.glassProminent)
    }

    private func secondary(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { secondaryLabel(title, symbol) }.buttonStyle(.glass)
    }

    private func secondaryLabel(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(Theme.Font.title).foregroundStyle(Color.haloInk)
            .frame(maxWidth: .infinity, minHeight: Theme.Space.tap)
    }

    @ViewBuilder
    private var share: some View {
        if let url = model.fileURL {
            ShareLink(item: url) { secondaryLabel("Share", "square.and.arrow.up") }.buttonStyle(.glass)
        }
    }

    private var done: some View {
        secondary("Done", "checkmark") { dismiss() }
    }
}

/// Lets the system "Save To Files" picker copy a received file somewhere the person chooses.
nonisolated struct ExportFile: FileDocument {
    static let readableContentTypes = [UTType.data]
    let url: URL

    init(url: URL) { self.url = url }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url)
    }
}
