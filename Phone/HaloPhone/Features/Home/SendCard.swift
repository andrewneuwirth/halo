import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// The big glass Send area: tap for Photos / Files / Paste, or drop onto it.
struct SendCard: View {
    let model: HomeModel
    let accent: Color
    /// nil when there is no artwork: plain glass, like the other cards.
    let tint: Color?

    enum Picker: Equatable { case none, photos, files }
    @State private var picker: Picker = .none
    @State private var photos: [PhotosPickerItem] = []
    @State private var isDropTarget = false

    var body: some View {
        VStack(spacing: 0) {
            Menu {
                Button("Photos", systemImage: "photo.on.rectangle") { picker = .photos }
                Button("Files", systemImage: "folder") { picker = .files }
                Button("Paste", systemImage: "doc.on.clipboard") { Task { await model.send(Self.pasteboardItems()) } }
            } label: {
                VStack(spacing: Theme.Space.s8) {
                    Image(systemName: "arrow.up.circle.fill").font(Theme.Font.hero).foregroundStyle(accent)
                    Text(isDropTarget ? "Drop To Send" : "Send To Mac").font(Theme.Font.section).foregroundStyle(Color.haloInk)
                    Text("Photos, files, links or text").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Theme.Space.s18)
                .padding(.vertical, Theme.Space.s26)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Choose photos or files, or paste")

            if !model.sending.isEmpty {
                VStack(spacing: Theme.Space.s12) {
                    ForEach(model.sending) { SendingRow(transfer: $0, accent: accent) }
                }
                .padding([.horizontal, .bottom], Theme.Space.s18)
            }
        }
        .glassCard(tint: (tint ?? (isDropTarget ? accent : nil))?.opacity(isDropTarget ? 0.35 : 0.14), interactive: true)
        .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.sending.map(\.id))
        .onDrop(of: [.item, .url, .text], isTargeted: $isDropTarget) { providers in
            Task {
                var items: [SendItem] = []
                for provider in providers {
                    if let item = await ItemLoader.load(provider, makeFolder: ItemLoader.temporaryFolder) { items.append(item) }
                }
                await model.send(items)
            }
            return true
        }
        .photosPicker(isPresented: binding(.photos), selection: $photos, maxSelectionCount: 20)
        .fileImporter(isPresented: binding(.files), allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { await model.send(urls.compactMap(Self.copyPicked)) }
        }
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            let picked = photos
            photos = []
            Task { await model.send(await Self.load(picked)) }
        }
    }

    private func binding(_ which: Picker) -> Binding<Bool> {
        Binding(get: { picker == which }, set: { if !$0, picker == which { picker = .none } })
    }

    // shortcut: loads each photo or video fully into memory before writing it out,
    // switch to a FileRepresentation Transferable when large videos matter.
    private static func load(_ picked: [PhotosPickerItem]) async -> [SendItem] {
        var items: [SendItem] = []
        for (index, item) in picked.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self), let folder = try? ItemLoader.temporaryFolder() else { continue }
            let type = item.supportedContentTypes.first
            let kind = type?.conforms(to: .audiovisualContent) == true ? "Video" : "Photo"
            let url = folder.appending(path: "\(kind) \(index + 1).\(type?.preferredFilenameExtension ?? "jpg")")
            if (try? data.write(to: url)) != nil { items.append(.file(url)) }
        }
        return items
    }

    /// Picked files are only readable inside the security scope, so copy them out now.
    private static func copyPicked(_ url: URL) -> SendItem? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let copy = try? ItemLoader.temporaryFolder().appending(path: url.lastPathComponent),
              (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { return nil }
        return .file(copy)
    }

    /// Reading the pasteboard here is the person's own tap on Paste; iOS may still ask once.
    private static func pasteboardItems() -> [SendItem] {
        let board = UIPasteboard.general
        if board.hasImages, let data = board.image?.pngData(), let folder = try? ItemLoader.temporaryFolder() {
            let url = folder.appending(path: "Pasted Image.png")
            if (try? data.write(to: url)) != nil { return [.file(url)] }
        }
        if board.hasURLs, let url = board.url { return [.link(url)] }
        if board.hasStrings, let text = board.string, !text.isEmpty { return [.text(text)] }
        return []
    }
}

private struct SendingRow: View {
    let transfer: Transfer
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s6) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                Text(transfer.name).font(Theme.Font.label).foregroundStyle(Color.haloInk).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(transfer.progressText).font(Theme.Font.digits).foregroundStyle(Color.haloInkMuted).fixedSize()
            }
            ProgressView(value: transfer.fraction).tint(accent)
        }
        .accessibilityElement(children: .combine)
    }
}

extension Transfer {
    var fraction: Double {
        switch state {
        case .waiting, .failed: 0
        case .inProgress(let fraction): fraction
        case .done: 1
        }
    }

    var progressText: String {
        switch state {
        case .waiting: "Waiting For Mac"
        case .inProgress(let fraction): fraction.formatted(.percent.precision(.fractionLength(0)))
        case .done: "Done"
        case .failed: "Did Not Send"
        }
    }
}
