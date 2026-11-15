import SwiftUI

/// An item arriving from the Mac, as a short card: what it is, where it already is (Files > Halo),
/// one accent action, then Share and Done. The buttons sit in place while it arrives, so nothing jumps.
struct IncomingSheet: View {
    @State var model: IncomingModel
    let macName: String
    let accent: Color

    @State private var thumbnail: UIImage?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s18) {
            header
            middle
            buttons
        }
        .padding(.horizontal, Theme.Space.screen)
        .padding(.top, Theme.Space.s26)
        .padding(.bottom, Theme.Space.s18)
        .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.phase)
        .haloFittedSheet()
        .task(id: model.phase == .ready) { await model.arrived() }
        .task(id: model.fileURL) {
            guard model.transfer?.kind == .photo, let path = model.fileURL?.path else { return }
            thumbnail = await UIImage(contentsOfFile: path)?.byPreparingThumbnail(ofSize: CGSize(width: 216, height: 216))
        }
    }

    // MARK: Header

    private var header: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.s12))
                                                  : AnyLayout(HStackLayout(spacing: 14))
        return layout {
            thumb
            VStack(alignment: .leading, spacing: 1) {
                Text(model.transfer?.name ?? "Item Removed")
                    .font(typeSize.isAccessibilitySize ? Theme.Font.hero : Theme.Font.title)
                    .foregroundStyle(Color.haloInk)
                Text(sizeLine).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                Text("From \(macName)").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// "PNG · 2.4 MB", or "1.6 MB of 2.4 MB" while it arrives.
    private var sizeLine: String {
        let name = model.transfer?.name ?? ""
        let type = (name as NSString).pathExtension.uppercased()
        guard let total = model.transfer?.byteCount else { return type }
        if case .receiving(let fraction) = model.phase {
            return "\(Int64(Double(total) * fraction).formatted(.byteCount(style: .file))) of \(total.formatted(.byteCount(style: .file)))"
        }
        let size = total.formatted(.byteCount(style: .file))
        return type.isEmpty ? size : "\(type) \u{00B7} \(size)"
    }

    private var thumb: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return ZStack {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFill()
            } else {
                Color.haloFillInset
                Image(systemName: model.transfer?.kind.symbol ?? "doc").font(Theme.Font.glyphLarge).foregroundStyle(Color.haloInkMuted)
            }
        }
        .frame(width: 72, height: 72)
        .clipShape(shape)
        .padding(4)
        .overlay {
            if case .receiving(let fraction) = model.phase {
                let ring = RoundedRectangle(cornerRadius: Theme.Radius.card + 4, style: .continuous)
                ring.stroke(Color.haloRingTrack, lineWidth: 3)
                ring.trim(from: 0, to: fraction)
                    .stroke(accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .animation(Theme.Motion.allowed(Theme.Motion.value), value: fraction)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityHidden(true)
    }

    // MARK: Middle row: receiving, where it is, or what went wrong

    @ViewBuilder
    private var middle: some View {
        switch model.phase {
        case .receiving(let fraction):
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s12) {
                HaloPulseDot(color: accent)
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text("Receiving \(fraction.formatted(.percent.precision(.fractionLength(0))))")
                        .font(Theme.Font.title).foregroundStyle(Color.haloInk)
                    Text("It lands in Files \u{203A} Halo. You can keep using your phone.")
                        .font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        case .ready, .savingToPhotos, .savedToPhotos, .savedToFiles:
            alreadyInFiles
        case .photosDenied:
            notice("exclamationmark.triangle.fill", .haloWarn, "Halo Cannot Add To Photos",
                   "Allow Halo to add photos in Settings. It never sees the photos already there.")
        case .failed:
            notice("xmark.circle.fill", .haloBad, "Did Not Arrive", "The connection dropped before it finished. Send it again from your Mac.")
        }
    }

    private var alreadyInFiles: some View {
        Button(action: openFiles) {
            HStack(spacing: Theme.Space.s12) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "folder")
                        .font(Theme.Font.glyph)
                        .foregroundStyle(Color.haloInk)
                        .frame(width: 36, height: 36)
                        .background(Color.haloFillInset, in: .rect(cornerRadius: Theme.Radius.row, style: .continuous))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Already In Files").font(Theme.Font.title).foregroundStyle(Color.haloInk)
                    Text("Files \u{203A} Halo \u{203A} Received").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                if !typeSize.isAccessibilitySize {
                    HStack(spacing: 2) {
                        Text("Open")
                        Image(systemName: "chevron.right").font(Theme.Font.meta)
                    }
                    .font(Theme.Font.label)
                    .foregroundStyle(Color.haloInk)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, Theme.Space.s12)
            .haloRaised()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the Halo folder in the Files app.")
    }

    private func notice(_ symbol: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s12) {
            Image(systemName: symbol).font(Theme.Font.glyph).foregroundStyle(color)
            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                Text(title).font(Theme.Font.title).foregroundStyle(Color.haloInk)
                Text(detail).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Buttons

    @ViewBuilder
    private var buttons: some View {
        let isReceiving: Bool = if case .receiving = model.phase { true } else { false }
        VStack(spacing: Theme.Space.s10) {
            primary.disabled(isReceiving)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Theme.Space.s10))
                                                      : AnyLayout(HStackLayout(spacing: Theme.Space.s10))
            layout {
                if model.phase != .failed {
                    if let url = model.fileURL {
                        ShareLink(item: url) { shareLabel }.buttonStyle(HaloQuietButtonStyle())
                    } else {
                        Button {} label: { shareLabel }.buttonStyle(HaloQuietButtonStyle()).disabled(true)
                    }
                }
                Button("Done") { dismiss() }.buttonStyle(HaloQuietButtonStyle()).disabled(isReceiving)
            }
        }
    }

    private var shareLabel: some View { Label("Share", systemImage: "square.and.arrow.up") }

    @ViewBuilder
    private var primary: some View {
        let style = HaloPrimaryButtonStyle(fill: accent)
        switch model.phase {
        case .failed:
            EmptyView()
        case .photosDenied:
            Button { SystemSettings.open() } label: { Label("Open Settings", systemImage: "gearshape") }.buttonStyle(style)
        case .savingToPhotos:
            Button {} label: { Label("Saving To Photos", systemImage: "photo.badge.plus") }.buttonStyle(style).disabled(true)
        case .savedToPhotos:
            Button {} label: { Label("Saved To Photos", systemImage: "checkmark") }.buttonStyle(style).allowsHitTesting(false)
        case .receiving, .ready, .savedToFiles:
            if model.canSaveToPhotos {
                Button { Task { await model.saveToPhotos() } } label: { Label("Save To Photos", systemImage: "photo.badge.plus") }
                    .buttonStyle(style)
            } else {
                Button(action: openFiles) { Label("Open In Files", systemImage: "folder") }.buttonStyle(style)
            }
        }
    }

    /// Files opens straight at Halo's Received folder.
    private func openFiles() {
        let path = ReceivedFiles.directory.path(percentEncoded: true)
        if let url = URL(string: "shareddocuments://" + path) { openURL(url) }
    }
}
