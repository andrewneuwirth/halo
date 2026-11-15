import SwiftUI

/// Clipboard and Mac actions as one card of rows. Only Start Timer has a chevron, because it opens choices.
struct ActionsCard: View {
    let model: HomeModel
    let accent: Color

    var body: some View {
        VStack(spacing: 0) {
            Button { Task { await model.sendClipboard() } } label: {
                ActionRow(title: "Send Clipboard To Mac", detail: "From this iPhone", symbol: "arrow.up.doc.on.clipboard",
                          isBusy: model.activity == .sendingClipboard, tint: accent)
            }
            HomeHairline()
            Button { Task { await model.fetchMacClipboard() } } label: {
                ActionRow(title: "Get Mac Clipboard", detail: "Copies it to this iPhone", symbol: "arrow.down.doc",
                          isBusy: model.activity == .fetchingClipboard, tint: accent)
            }
            HomeHairline()
            Button { Task { await model.lockMac() } } label: {
                ActionRow(title: "Lock Mac", detail: "Locks the screen now", symbol: "lock",
                          isBusy: model.activity == .locking, tint: accent)
            }
            HomeHairline()
            // One sheet holds the presets and the stepper (CustomTimerSheet), so no menu in front of it.
            Button { model.sheet = .customTimer } label: {
                ActionRow(title: "Start Timer", detail: "Runs on your Mac",
                          symbol: "timer", isBusy: model.activity == .startingTimer, showsChevron: true, tint: accent)
            }
            // No Focus row: macOS has no public way for Halo to switch Focus, so it could only ever fail.
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Theme.Home.rowInset)
        .padding(.vertical, Theme.Home.tight)
        .homeCard()
        .disabled(!model.isConnected)
    }
}

/// Accent icon chip, title and a one-line meta. The text wraps at large sizes; the chip stays chrome-sized.
struct ActionRow: View {
    let title: String
    let detail: String
    let symbol: String
    var isBusy = false
    var showsChevron = false
    let tint: Color

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: Theme.Space.s12) {
            ZStack {
                if isBusy {
                    SearchingRing().frame(width: Theme.Home.statusRing, height: Theme.Home.statusRing)
                } else {
                    Image(systemName: symbol).font(Theme.Font.glyph)
                }
            }
            .foregroundStyle(tint)
            .frame(width: Theme.Home.chip, height: Theme.Home.chip)
            .background(Color.haloFillInset, in: .circle)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            VStack(alignment: .leading, spacing: Theme.Home.tight) {
                Text(title).font(Theme.Font.label).foregroundStyle(Color.haloInk)
                Text(detail).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsChevron {
                Image(systemName: "chevron.right").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, Theme.Space.s12)
        .frame(minHeight: Theme.Space.tap)
        .opacity(isEnabled ? 1 : 0.4)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isBusy ? "Working" : "")
    }
}
