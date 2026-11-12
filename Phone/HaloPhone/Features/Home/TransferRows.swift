import SwiftUI

struct TransferRow: View {
    let transfer: Transfer
    let accent: Color

    var body: some View {
        HStack(spacing: Theme.Space.s12) {
            Image(systemName: transfer.kind.symbol)
                .font(Theme.Font.glyph)
                .foregroundStyle(Color.haloInk)
                .frame(width: Theme.Space.tap, height: Theme.Space.tap)
                .background(Color.haloFillInset, in: .circle)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                Text(transfer.name).font(Theme.Font.title).foregroundStyle(Color.haloInk).lineLimit(2)
                Text(meta).font(Theme.Font.meta).foregroundStyle(transfer.state == .failed ? Color.haloBad : Color.haloInkMuted)
                if case .inProgress(let fraction) = transfer.state {
                    ProgressView(value: fraction).tint(accent)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Theme.Space.s12)
        .contentShape(.rect)
        .glassCard(radius: Theme.Radius.panel)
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

/// Every transfer, pushed from "See All".
struct TransfersList: View {
    let model: HomeModel
    let accent: Color
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            ForEach(model.link.transfers) { transfer in
                Button { model.open(transfer) { openURL($0) } } label: { TransferRow(transfer: transfer, accent: accent) }
                    .buttonStyle(.plain)
                    .homeRow(bottom: Theme.Space.s8)
                    .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { model.delete(transfer) } }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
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
}
