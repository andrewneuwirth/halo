import SwiftUI
import UIKit

struct SectionTitle: View {
    let title: String
    var body: some View {
        Text(title)
            .font(Theme.Font.section)
            .foregroundStyle(Color.haloInk)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Icon over title at normal sizes; icon beside title, full width, at accessibility sizes.
/// Home no longer shows tiles (ActionsCard replaced them); only the old rows in ActionRows.swift still use this.
struct ActionTile: View {
    let title: String
    let symbol: String
    var value: String?
    var isOn = false
    var isBusy = false
    let tint: Color

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(HStackLayout(spacing: Theme.Space.s12))
                             : AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.s8))
        layout {
            ZStack {
                if isBusy { ProgressView() } else { Image(systemName: symbol).font(Theme.Font.glyph) }
            }
            .frame(minWidth: Theme.Space.s26, minHeight: Theme.Space.s26)
            .foregroundStyle(isOn ? Color.haloOnAccent : tint)
            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                Text(title).font(Theme.Font.label).foregroundStyle(isOn ? Color.haloOnAccent : Color.haloInk)
                if let value {
                    Text(value).font(Theme.Font.meta).foregroundStyle(isOn ? Color.haloOnAccent.opacity(0.8) : Color.haloInkMuted)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .opacity(isEnabled ? 1 : 0.4)   // dim the content: glass itself does not fade
        .padding(Theme.Space.s12)
        .frame(maxWidth: .infinity, minHeight: stacked ? Theme.Space.tap : 84, maxHeight: .infinity, alignment: stacked ? .leading : .topLeading)
        .contentShape(.rect)
        .glassCard(radius: Theme.Radius.panel, tint: isOn ? tint : nil, interactive: true)
        .accessibilityElement(children: .combine)
    }
}

/// Tiles side by side, or stacked when the text is very large.
struct TileGroup<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Theme.Space.s8))
                                                  : AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Space.s8))
        GlassEffectContainer(spacing: Theme.Space.s8) {
            layout { content }.fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A thin line slider drawn in Halo's style. It shows the finger's value while dragging and the Mac's value
/// otherwise, so a report arriving mid-drag never yanks it. Adjustable with VoiceOver swipes.
struct HomeSlider<Footer: View>: View {
    let value: Double
    let range: ClosedRange<Double>
    let label: String
    let valueText: (Double) -> String
    var fill: Color
    var lineHeight: CGFloat = Theme.Home.bar
    var showsKnob = false
    var sendWhileDragging = false
    let commit: (Double) async -> Void
    @ViewBuilder var footer: (Double) -> Footer

    @State private var drag: Double?

    var body: some View {
        let shown = drag ?? value
        let span = range.upperBound - range.lowerBound
        let fraction = span > 0 ? min(max((shown - range.lowerBound) / span, 0), 1) : 0
        VStack(spacing: Theme.Space.s6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.haloRingTrack).frame(height: lineHeight)
                    Capsule().fill(fill).frame(width: width * fraction, height: lineHeight)
                    if showsKnob {
                        Circle().fill(fill)
                            .frame(width: Theme.Home.knob, height: Theme.Home.knob)
                            .offset(x: width * fraction - Theme.Home.knob / 2)
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let new = range.lowerBound + span * min(max(gesture.location.x / max(width, 1), 0), 1)
                        drag = new
                        if sendWhileDragging { Task { await commit(new) } }
                    }
                    .onEnded { _ in
                        guard let final = drag else { return }
                        Task {
                            await commit(final)
                            drag = nil
                        }
                    })
            }
            .frame(height: Theme.Home.sliderTouch)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(valueText(shown))
            .accessibilityAdjustableAction { direction in
                let step = span / 10
                let new: Double
                switch direction {
                case .increment: new = min(shown + step, range.upperBound)
                case .decrement: new = max(shown - step, range.lowerBound)
                @unknown default: return
                }
                Task { await commit(new) }
            }
            footer(shown)
        }
    }
}

/// A thin progress line in the accent.
struct HomeBar: View {
    let fraction: Double
    let fill: Color

    var body: some View {
        Capsule().fill(Color.haloRingTrack)
            .frame(height: Theme.Home.bar)
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule().fill(fill).frame(width: geometry.size.width * min(max(fraction, 0), 1))
                }
            }
            .accessibilityHidden(true)
    }
}

/// The divider between rows inside a card.
struct HomeHairline: View {
    var body: some View {
        Rectangle().fill(Color.haloHairline).frame(height: Theme.Home.hairline).accessibilityHidden(true)
    }
}

struct NoticeBanner: View {
    let notice: HomeModel.Notice

    var body: some View {
        let (text, symbol, color): (String, String, Color) = switch notice {
        case .info(let text): (text, "checkmark.circle.fill", .haloGood)
        case .failure(let text): (text, "exclamationmark.triangle.fill", .haloWarn)
        }
        Label {
            Text(text).font(Theme.Font.label).foregroundStyle(Color.haloInk)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .padding(.horizontal, Theme.Space.s18)
        .padding(.vertical, Theme.Space.s12)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, Theme.Space.screen)
        .accessibilityAddTraits(.isStaticText)
    }
}

enum SystemSettings {
    static func open() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

extension SendItem.Kind {
    var symbol: String {
        switch self {
        case .photo: "photo"
        case .video: "film"
        case .file: "doc"
        case .link: "link"
        case .text: "text.alignleft"
        }
    }
}
