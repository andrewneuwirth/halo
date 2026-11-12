import SwiftUI
import MacToolsKit

/// Everything drawn in the panel: one shape whose four numbers animate, and the content it reveals.
struct NotchView: View {
    let controller: NotchController
    let registry: ModuleRegistry
    let drag: DragHover
    let place: PanelPlace

    var body: some View {
        // Another screen's notch: it rests while the pointer is elsewhere.
        let metrics = place.metrics
        let state = place.active ? controller.state : place.inactiveState
        let resting = place.active ? controller.resting : place.inactiveState
        let caption = place.active ? registry.caption : nil
        let spec = metrics.shape(for: state, resting: resting, caption: caption != nil)
        let shape = NotchShape(width: spec.size.width, height: spec.size.height, topRadius: spec.topRadius,
                               bottomRadius: spec.bottomRadius, concave: metrics.hasNotch, topOffset: metrics.topOffset)

        ZStack(alignment: .top) {
            ZStack {
                // The fill covers the inner half of the stroke and the seams where the ears meet the body.
                shape.stroke(Color.mtHairline, lineWidth: HaloMetrics.strokeWidth * 2).opacity(spec.openness)
                shape.fill(Color.black)
            }
            .compositingGroup()
            .shadow(color: Color.black.opacity(HaloMetrics.shadowOpacity * spec.openness),
                    radius: MT.Space.s18, y: MT.Space.s8)

            // Content is laid out at its final size and pinned to the top: the shape reveals it, it never reflows.
            ZStack(alignment: .top) {
                if showsWings(state, resting) {
                    let active = registry.active
                    if let first = active.first {
                        let second = active.count >= 2 ? active[1] : nil
                        Collapsed(leading: first.compactLeading(.wing),
                                  trailing: second?.compactLeading(.wing) ?? first.compactTrailing(.wing),
                                  slot: metrics.wingSlot, inset: MT.Space.s8,
                                  width: metrics.notch.width + 2 * metrics.wing, height: metrics.notch.height)
                            .id([first.id, second?.id])
                            .transition(Self.arrive(after: HaloMotion.closeDelay))
                    }
                    if let caption, metrics.hasNotch {
                        CaptionLine(text: caption, width: metrics.notch.width + 2 * metrics.wing)
                            .padding(.top, metrics.notch.height)
                            .transition(Self.arrive(after: HaloMotion.openDelay))
                    }
                }
                if case .flash(let id) = state, let module = registry.module(id) {
                    VStack(spacing: 0) {
                        Collapsed(leading: module.compactLeading(.flash), trailing: module.compactTrailing(.flash),
                                  slot: metrics.flashSlot, inset: MT.Space.s12,
                                  width: metrics.notch.width + 2 * metrics.sideStrip, height: metrics.notch.height)
                        if let alert = module as? NotchAlert {
                            alert.alertBody()
                                .frame(width: metrics.notch.width + 2 * metrics.sideStrip, height: HaloMetrics.alertBody, alignment: .top)
                        }
                    }
                    .id(id)
                    .transition(Self.arrive(after: HaloMotion.openDelay))
                }
                if case .expanded(let id) = state {
                    ExpandedShell(controller: controller, registry: registry, selected: id)
                        .transition(Self.reveal)
                }
                if state == .dropTarget {
                    DropOverlay(lit: drag.over)
                        .padding(.top, metrics.stripHeight + MT.Space.s6)
                        .transition(Self.reveal)
                }
            }
            .padding(.top, metrics.topOffset)
            .frame(width: metrics.container.width, height: metrics.container.height, alignment: .top)
            .clipShape(shape)
        }
        .opacity(spec.opacity)
        // Once per song start and stop, never per line: the shape grows by the caption row and settles.
        .animation(caption == nil ? HaloMotion.close : HaloMotion.open, value: caption != nil)
        .frame(width: metrics.container.width, height: metrics.container.height, alignment: .top)
        .environment(\.haloMetrics, metrics)
        .ignoresSafeArea()
    }

    /// Wings stay put between activity and its peek, so hovering never re-fades them.
    private func showsWings(_ state: NotchState, _ resting: NotchState) -> Bool {
        if case .activity = state { return true }
        if state == .peek, case .activity = resting { return true }
        return false
    }

    /// Content leaves fast and arrives late, so it never fights the shape.
    static func arrive(after delay: Double) -> AnyTransition {
        .asymmetric(insertion: .opacity.animation(HaloMotion.contentIn(after: delay)),
                    removal: .opacity.animation(HaloMotion.nudge))
    }

    static var reveal: AnyTransition {
        .asymmetric(insertion: .scale(scale: HaloMetrics.contentRestScale, anchor: .top).animation(HaloMotion.open)
                        .combined(with: .opacity.animation(HaloMotion.contentIn(after: HaloMotion.openDelay))),
                    removal: .opacity.animation(HaloMotion.nudge))
    }
}

/// The current lyric line under the wings. Each new line cross-fades; nothing moves between lines.
private struct CaptionLine: View {
    let text: String
    let width: CGFloat

    var body: some View {
        Text(text)
            .font(HaloType.caption).foregroundStyle(Color.mtInkMuted)
            .lineLimit(1).minimumScaleFactor(HaloType.microMinScale).truncationMode(.tail)
            .padding(.horizontal, MT.Space.s10)
            .frame(width: width, height: HaloMetrics.captionRow)
            .id(text)
            .transition(.opacity.animation(HaloMotion.nudge))
            .accessibilityLabel("Lyric: \(text)")
    }
}

/// The resting row: one slot hard left, one hard right, the notch (if any) between them.
private struct Collapsed: View {
    let leading: AnyView
    let trailing: AnyView
    let slot: CGSize
    let inset: CGFloat
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            leading.frame(width: slot.width, height: slot.height, alignment: .leading).clipped()
            Spacer(minLength: 0)
            trailing.frame(width: slot.width, height: slot.height, alignment: .trailing).clipped()
        }
        .font(HaloType.micro)
        .foregroundStyle(Color.mtInk)
        .lineLimit(1)
        .minimumScaleFactor(HaloType.microMinScale)
        .truncationMode(.middle)
        .padding(.horizontal, inset)
        .frame(width: width, height: height)
    }
}

/// The open notch: tabs beside the cutout, the selected module below.
private struct ExpandedShell: View {
    let controller: NotchController
    let registry: ModuleRegistry
    let selected: ModuleID
    @Environment(\.haloMetrics) private var metrics

    var body: some View {
        let modules = registry.modules.filter(\.showsTab)
        let split = (modules.count + 1) / 2
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if metrics.hasNotch {
                    tabs(modules.prefix(split)).frame(width: metrics.tabStrip)
                    Color.clear.frame(width: metrics.notch.width)
                    tabs(modules.suffix(from: split)).frame(width: metrics.tabStrip)
                } else {
                    tabs(modules[...])
                }
            }
            .frame(height: metrics.stripHeight)

            ZStack {
                if let module = registry.module(selected) {
                    module.expanded()
                        .frame(width: metrics.content.width, height: metrics.content.height)
                        .id(selected)
                        .transition(NotchView.arrive(after: HaloMotion.openDelay))
                }
            }
            // Not clipped here: the artwork glow spreads into the margin, and the shape clips everything.
            .frame(width: metrics.content.width, height: metrics.content.height)
            .padding(.top, MT.Space.s6)
        }
        .frame(width: metrics.expanded.width, height: metrics.expanded.height, alignment: .top)
    }

    private func tabs(_ modules: ArraySlice<any HaloModule>) -> some View {
        HStack(spacing: 0) {     // the gap is inside each tab's hit area
            ForEach(modules, id: \.id) { module in
                Tab(module: module, selected: module.id == selected) { controller.expand(module.id) }
            }
        }
    }
}

private struct Tab: View {
    let module: any HaloModule
    let selected: Bool
    let action: () -> Void
    @State private var hover = false
    @Environment(\.haloMetrics) private var metrics

    var body: some View {
        Button(action: action) {
            Image(systemName: module.symbol)
                .font(HaloType.glyphSmall)
                .foregroundStyle(selected ? Color.mtInk : Color.mtInkMuted)
                .frame(width: HaloMetrics.tab, height: HaloMetrics.tab)
                .background(Circle().fill(selected || hover ? Color.mtFillHover : .clear))
                .overlay(alignment: .bottom) {
                    // Something is going on in this module.
                    if module.signal != .none {
                        Circle().fill(Color.mtInk).frame(width: MT.Space.s4, height: MT.Space.s4).offset(y: MT.Space.s4)
                    }
                }
                // The hit area fills the strip to the screen edge, so a pointer thrown to the top lands on a tab.
                .frame(width: HaloMetrics.tab + MT.Space.s4, height: metrics.stripHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(MT.Motion.allowed(MT.Motion.quick), value: hover)
        .help(module.title)
        .accessibilityLabel(module.title)
    }
}

/// Shown while a file drag is near: where the module content would be.
private struct DropOverlay: View {
    let lit: Bool
    @Environment(\.haloMetrics) private var metrics

    var body: some View {
        VStack(spacing: MT.Space.s8) {
            Image(systemName: "tray.and.arrow.down").font(HaloType.glyphHero)
            Text("Drop To Hold").font(HaloType.title)
        }
        .foregroundStyle(lit ? Color.mtInk : Color.mtInkMuted)
        .frame(width: metrics.content.width, height: metrics.content.height)
        .background(
            RoundedRectangle(cornerRadius: MT.Radius.card, style: .continuous)
                .strokeBorder(lit ? Color.mtInk : Color.mtHairline,
                              style: StrokeStyle(lineWidth: HaloMetrics.strokeWidth * 2, dash: [MT.Space.s6, MT.Space.s4]))
        )
        .animation(MT.Motion.allowed(MT.Motion.quick), value: lit)
    }
}
