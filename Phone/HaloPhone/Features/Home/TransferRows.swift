import SwiftUI

/// One transfer: kind chip, name, and "From Mac · 412 kB · 12 minutes ago". Drawn bare; the card is around it.
struct TransferRow: View {
    let transfer: Transfer
    let accent: Color

    var body: some View {
        HStack(spacing: Theme.Space.s12) {
            Image(systemName: transfer.kind.symbol)
                .font(Theme.Font.glyph)
                .foregroundStyle(Color.haloInk)
                .frame(width: Theme.Home.chip, height: Theme.Home.chip)
                .background(Color.haloFillInset, in: .circle)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
            VStack(alignment: .leading, spacing: Theme.Home.tight) {
                Text(transfer.name).font(Theme.Font.title).foregroundStyle(Color.haloInk).lineLimit(2)
                Text(meta).font(Theme.Font.meta).foregroundStyle(transfer.state == .failed ? Color.haloBad : Color.haloInkMuted)
                if case .inProgress(let fraction) = transfer.state {
                    HomeBar(fraction: fraction, fill: accent).padding(.top, Theme.Space.s6)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Theme.Space.s12)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// "To Mac · 3.1 MB · 12 min ago". Non-breaking spaces keep each part whole when it wraps.
    private var meta: String {
        let glue = "\u{00A0}"
        var parts = [transfer.direction == .toMac ? "To\(glue)Mac" : "From\(glue)Mac"]
        switch transfer.state {
        case .waiting: parts.append("Waiting\(glue)For\(glue)Mac")
        case .inProgress: parts.append(transfer.progressText)
        case .failed: parts.append(transfer.direction == .toMac ? "Did\(glue)Not\(glue)Send" : "Did\(glue)Not\(glue)Arrive")
        case .done:
            if let bytes = transfer.byteCount {
                parts.append(bytes.formatted(.byteCount(style: .file)).replacingOccurrences(of: " ", with: glue))
            }
            parts.append(transfer.date.formatted(.relative(presentation: .named)).replacingOccurrences(of: " ", with: glue))
        }
        return parts.joined(separator: " · ")
    }
}

/// Transfers as one grouped card of List rows, so each keeps native swipe to delete.
struct TransferCardRows: View {
    let model: HomeModel
    let transfers: [Transfer]
    let accent: Color
    @Environment(\.openURL) private var openURL

    var body: some View {
        ForEach(Array(transfers.enumerated()), id: \.element.id) { index, transfer in
            Button { model.open(transfer) { openURL($0) } } label: { TransferRow(transfer: transfer, accent: accent) }
                .buttonStyle(.plain)
                .homeCardRow(index: index, count: transfers.count)
                .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { model.delete(transfer) } }
        }
    }
}

/// Every transfer, pushed from "See All".
struct TransfersList: View {
    let model: HomeModel
    let accent: Color

    var body: some View {
        List {
            TransferCardRows(model: model, transfers: model.link.transfers, accent: accent)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .contentMargins(.top, Theme.Space.s12, for: .scrollContent)
        .background(HaloBackground(accent: nil))
        .navigationTitle("Transfers")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension View {
    /// A clear, separator-free list row on the screen margin, with `bottom` as the gap to the next row.
    func homeRow(bottom: CGFloat) -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: Theme.Space.screen, bottom: bottom, trailing: Theme.Space.screen))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    /// One row of a grouped Home card in a List: the card's surface behind just this row, rounded at the
    /// card's ends, a hairline between rows, and the section gap after the last.
    func homeCardRow(index: Int, count: Int) -> some View {
        let isFirst = index == 0, isLast = index == count - 1
        let top = isFirst ? Theme.Radius.section : 0, bottom = isLast ? Theme.Radius.section : 0
        let gap = isLast ? Theme.Space.s26 : 0
        return padding(.horizontal, Theme.Home.rowInset)
            .overlay(alignment: .top) { if !isFirst { HomeHairline().padding(.horizontal, Theme.Home.rowInset) } }
            .listRowInsets(EdgeInsets(top: 0, leading: Theme.Space.screen, bottom: gap, trailing: Theme.Space.screen))
            .listRowBackground(
                UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                       bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
                    .fill(Color.haloSurface)
                    .padding(.horizontal, Theme.Space.screen)
                    .padding(.bottom, gap)
            )
            .listRowSeparator(.hidden)
    }
}
