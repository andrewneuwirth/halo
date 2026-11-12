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

/// A slider that shows the finger's value while dragging and the Mac's value otherwise,
/// so a report arriving mid-drag never yanks the thumb.
struct LinkedSlider<Footer: View>: View {
    let value: Double
    let range: ClosedRange<Double>
    let label: String
    var sendWhileDragging = false
    let commit: (Double) async -> Void
    @ViewBuilder var footer: (Double) -> Footer

    @State private var drag: Double?

    var body: some View {
        VStack(spacing: Theme.Space.s4) {
            Slider(value: Binding(get: { drag ?? value }, set: { new in
                drag = new
                if sendWhileDragging { Task { await commit(new) } }
            }), in: range) {
                Text(label)
            } onEditingChanged: { editing in
                guard !editing, let final = drag else { return }
                Task {
                    await commit(final)
                    drag = nil
                }
            }
            footer(drag ?? value)
        }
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
