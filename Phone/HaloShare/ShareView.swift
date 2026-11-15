import SwiftUI

/// "Send To Mac" as a short sheet: the Halo mark, what is being sent, where it goes, a pulsing line
/// that says what happens next, and one Done. Queued and failed keep the same layout; only the line changes.
struct ShareView: View {
    let model: ShareModel
    let close: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.haloScrim
                .ignoresSafeArea()
                .onTapGesture(perform: close)
                .accessibilityHidden(true)
            ViewThatFits(in: .vertical) {
                card
                ScrollView { card }.scrollIndicators(.hidden)
            }
            .ignoresSafeArea(edges: .bottom)   // the card floats 8 pt above the screen's edge, like a system sheet
        }
        .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.phase)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            Capsule().fill(Color.haloRingTrack)
                .frame(width: 36, height: 5)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            HStack(spacing: Theme.Space.s12) {
                HaloMarkTile(size: 34)
                Text("Send To Mac").font(Theme.Font.section).foregroundStyle(Color.haloInk).accessibilityAddTraits(.isHeader)
            }
            .padding(.top, Theme.Space.s8)

            if let first = model.items.first {
                row {
                    thumb(first)
                } text: {
                    Text(model.items.count == 1 ? first.name : "\(model.items.count) Items")
                        .font(Theme.Font.title).foregroundStyle(Color.haloInk)
                    Text(meta(first)).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                }
                .padding(.top, Theme.Space.screen)
            }

            row {
                Image(systemName: "laptopcomputer")
                    .font(Theme.Font.glyph)
                    .foregroundStyle(Color.haloInk)
                    .frame(width: Theme.Space.tap, height: Theme.Space.tap)
                    .background(Color.haloFillInset, in: .rect(cornerRadius: Theme.Radius.card, style: .continuous))
            } text: {
                Text("To").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                Text(SharedInbox.reachableMacName ?? "Your Mac").font(Theme.Font.title).foregroundStyle(Color.haloInk)
            }
            .padding(.top, Theme.Space.s10)

            status
                .padding(.horizontal, Theme.Space.s4)
                .padding(.top, Theme.Space.s18)

            Button("Done", action: close)
                .buttonStyle(HaloPrimaryButtonStyle(fill: .haloInk))
                .padding(.top, Theme.Space.s18)
        }
        .padding(.horizontal, Theme.Space.s18)
        .padding(.top, Theme.Space.s10)
        .padding(.bottom, Theme.Space.s26)
        .background(Color.haloGround, in: .rect(cornerRadius: Theme.Radius.sheet, style: .continuous))
        .padding(Theme.Space.s8)
    }

    private func row<Leading: View, Lines: View>(@ViewBuilder _ leading: () -> Leading, @ViewBuilder text: () -> Lines) -> some View {
        HStack(spacing: Theme.Space.s12) {
            leading().dynamicTypeSize(...DynamicTypeSize.xLarge).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) { text() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, Theme.Space.s12)
        .haloRaised()
        .accessibilityElement(children: .combine)
    }

    private func thumb(_ item: SendItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
        return ZStack {
            Color.haloSurface
            if let thumbnail = model.thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: Self.symbol(item.kind)).font(Theme.Font.glyph).foregroundStyle(Color.haloInkMuted)
            }
        }
        .frame(width: 44, height: 54)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.haloHairline, lineWidth: 1) }
    }

    // Components.swift's `Kind.symbol` is app only, so the extension keeps its own copy.
    private static func symbol(_ kind: SendItem.Kind) -> String {
        switch kind {
        case .photo: "photo"
        case .video: "film"
        case .file: "doc"
        case .link: "link"
        case .text: "text.alignleft"
        }
    }

    /// "PDF · 412 kB"; for several items, their total size.
    private func meta(_ first: SendItem) -> String {
        guard model.items.count == 1 else {
            let total = model.items.compactMap(\.byteCount).reduce(0, +)
            return total > 0 ? total.formatted(.byteCount(style: .file)) : ""
        }
        let type: String = switch first {
        case .file(let url): url.pathExtension.uppercased()
        case .link: "Link"
        case .text: "Text"
        }
        return ([type] + [first.byteCount?.formatted(.byteCount(style: .file))].compactMap { $0 })
            .filter { !$0.isEmpty }
            .joined(separator: " \u{00B7} ")
    }

    private var status: some View {
        let (title, detail, isFailed): (String, String, Bool) = switch model.phase {
        case .saving:
            ("Getting It Ready", "Copying it into Halo.", false)
        case .added(let count, _):
            (count == 1 ? "Added To Halo" : "\(count) Items Added To Halo",
             count == 1 ? "It goes to your Mac as soon as you open Halo." : "They go to your Mac as soon as you open Halo.", false)
        case .queued(let count):
            (count == 1 ? "Queued For Your Mac" : "\(count) Items Queued For Your Mac",
             "Your Mac is not reachable right now. Halo sends this when it connects.", false)
        case .failed:
            ("Could Not Add This", "Halo could not read what was shared.", true)
        }
        return HStack(alignment: .top, spacing: Theme.Space.s12) {
            HaloPulseDot(color: isFailed ? .haloBad : .haloInk, isPulsing: !isFailed)
                .id(isFailed)   // restart the pulse state when it changes
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.Font.label).foregroundStyle(Color.haloInk)
                Text(detail).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
