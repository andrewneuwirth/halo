import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// The one accent action on Home: a full-width Send To Mac pill (Photos / Files / Paste, or drop onto it).
struct SendCard: View {
    let model: HomeModel
    let accent: Color

    enum Picker: Equatable { case none, photos, files }
    @State private var picker: Picker = .none
    @State private var photos: [PhotosPickerItem] = []
    @State private var isDropTarget = false

    var body: some View {
        VStack(spacing: Theme.Space.s8) {
            Menu {
                Button("Photos", systemImage: "photo.on.rectangle") { picker = .photos }
                Button("Files", systemImage: "folder") { picker = .files }
                Button("Paste", systemImage: "doc.on.clipboard") { Task { await model.send(Self.pasteboardItems()) } }
            } label: {
                HStack(spacing: Theme.Space.s12) {
                    Text(isDropTarget ? "Drop To Send" : "Send To Mac")
                        .font(Theme.Font.title)
                        .foregroundStyle(Color.haloOnAccent)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.up")
                        .font(Theme.Font.glyph)
                        .foregroundStyle(accent)
                        .frame(width: Theme.Space.tap, height: Theme.Space.tap)
                        .background(Color.haloOnAccent, in: .circle)
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                }
                .padding(.leading, Theme.Home.primaryLeading)
                .padding(.trailing, Theme.Space.s6)
                .padding(.vertical, Theme.Space.s6)
                .frame(minHeight: Theme.Home.primary)
                .background(accent, in: .capsule)
                .contentShape(.capsule)
                .scaleEffect(isDropTarget ? 1.02 : 1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isDropTarget ? "Drop To Send" : "Send To Mac")
            .accessibilityHint("Choose photos or files, or paste")

            Text("Photos, files, links or text. Drop works too.")
                .font(Theme.Font.meta)
                .foregroundStyle(Color.haloInkMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
        }
        .animation(Theme.Motion.allowed(Theme.Motion.quick), value: isDropTarget)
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

/// What is going to the Mac right now, under the Send pill.
struct SendingCard: View {
    let transfers: [Transfer]
    let accent: Color

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                Text("Sending").font(Theme.Font.label).foregroundStyle(Color.haloInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(transfers.count == 1 ? "1 Item" : "\(transfers.count) Items")
                    .font(Theme.Font.digits).foregroundStyle(Color.haloInkMuted).fixedSize()
            }
            .padding(.top, Theme.Space.s10)
            .padding(.bottom, Theme.Home.tight)
            .accessibilityElement(children: .combine)
            ForEach(Array(transfers.enumerated()), id: \.element.id) { index, transfer in
                SendingRow(transfer: transfer, accent: accent)
                    .padding(.vertical, Theme.Space.s10)
                    .overlay(alignment: .top) { if index > 0 { HomeHairline() } }
            }
        }
        .padding(.horizontal, Theme.Space.s18)
        .padding(.top, Theme.Space.s6)
        .padding(.bottom, Theme.Space.s8)
        .homeCard()
    }
}

private struct SendingRow: View {
    let transfer: Transfer
    let accent: Color

    var body: some View {
        HStack(spacing: Theme.Space.s12) {
            Image(systemName: transfer.kind.symbol)
                .font(Theme.Font.meta)
                .foregroundStyle(Color.haloInk)
                .frame(width: Theme.Home.chipSmall, height: Theme.Home.chipSmall)
                .background(Color.haloFillInset, in: .circle)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
            VStack(alignment: .leading, spacing: Theme.Space.s6) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s8) {
                    Text(transfer.name).font(Theme.Font.label).foregroundStyle(Color.haloInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(transfer.progressText).font(Theme.Font.digits).foregroundStyle(Color.haloInkMuted).fixedSize()
                }
                HomeBar(fraction: transfer.fraction, fill: accent)
            }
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
