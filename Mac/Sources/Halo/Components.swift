import SwiftUI
import MacToolsKit

/// Circular progress, the family's ring. Fills its frame; starts at 12 o'clock.
struct HaloRing: View {
    private let progress: Double
    private let lineWidth: CGFloat
    private let tint: Color

    init(progress: Double, lineWidth: CGFloat = 3, tint: Color = .mtInk) {
        self.progress = min(max(progress, 0), 1)
        self.lineWidth = lineWidth
        self.tint = tint
    }

    var body: some View {
        ZStack {
            Circle().stroke(Color.mtRingTrack, lineWidth: lineWidth)
            Circle().trim(from: 0, to: progress)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(lineWidth / 2)
        .animation(MT.Motion.allowed(MT.Motion.value), value: progress)
    }
}

/// Plain SF Symbol button with a circular hover fill.
struct HaloIconButton: View {
    enum Size {
        case small, regular, large

        var hit: CGFloat {
            switch self { case .small: HaloMetrics.tab; case .regular: HaloMetrics.hitRegular; case .large: HaloMetrics.hitLarge }
        }
        var font: Font {
            switch self { case .small: HaloType.glyphSmall; case .regular: HaloType.glyphRegular; case .large: HaloType.glyphLarge }
        }
    }

    private let symbol: String
    private let label: String
    private let size: Size
    private let action: () -> Void
    @State private var hover = false

    init(_ symbol: String, label: String, size: Size = .regular, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(size.font)
                .foregroundStyle(Color.mtInk)
                .frame(width: size.hit, height: size.hit)
                .background(Circle().fill(hover ? Color.mtFillHover : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(MT.Motion.allowed(MT.Motion.quick), value: hover)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Capsule button for short actions and presets.
struct HaloChip: View {
    private let title: String
    private let symbol: String?
    private let action: () -> Void
    @State private var hover = false

    init(_ title: String, symbol: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: MT.Space.s4) {
                if let symbol { Image(systemName: symbol) }
                Text(title).lineLimit(1)
            }
            .font(HaloType.caption)
            .foregroundStyle(Color.mtInk)
            .padding(.horizontal, MT.Space.s10)
            .padding(.vertical, MT.Space.s4)
            .background(Capsule().fill(hover ? Color.mtFillHover : Color.mtFillInset))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(MT.Motion.allowed(MT.Motion.quick), value: hover)
    }
}

/// Every empty and error state in every module.
struct HaloEmptyState: View {
    private let symbol: String
    private let title: String
    private let detail: String?
    private let actionTitle: String?
    private let action: (() -> Void)?

    init(_ symbol: String, _ title: String, detail: String? = nil,
         actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.actionTitle = actionTitle
        self.action = action
    }

    var body: some View {
        VStack(spacing: MT.Space.s6) {
            Image(systemName: symbol).font(HaloType.glyphLarge).foregroundStyle(Color.mtInkMuted)
            Text(title).font(HaloType.title).foregroundStyle(Color.mtInk).lineLimit(1)
            if let detail {
                Text(detail).font(HaloType.body).foregroundStyle(Color.mtInkMuted)
                    .lineLimit(2).multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                HaloChip(actionTitle, action: action).padding(.top, MT.Space.s4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A horizontal level, 0...1: the HUD's volume and brightness, the per-app volume, the Controls page and the
/// Now Playing scrubber. With `set`, dragging or clicking changes it (and `done` runs on release), and a knob sits
/// at the value; it grows only while dragging, never on a tap. Without `set` it only shows the bar.
struct HaloLevelBar: View {
    private let value: Double
    private let tint: Color
    private let set: ((Double) -> Void)?
    private let done: (() -> Void)?
    @State private var dragging = false

    init(_ value: Double, tint: Color = .mtInk, set: ((Double) -> Void)? = nil, done: (() -> Void)? = nil) {
        self.value = min(max(value, 0), 1)
        self.tint = tint
        self.set = set
        self.done = done
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let knob = dragging ? HaloMetrics.knobDrag : HaloMetrics.knob
            ZStack(alignment: .leading) {
                Capsule().fill(Color.mtRingTrack)
                Capsule().fill(tint).frame(width: max(width * value, 0))
                if set != nil {
                    Circle().fill(Color.mtInk)
                        .shadow(color: .black.opacity(HaloMetrics.shadowOpacity), radius: 1)
                        .frame(width: knob, height: knob)
                        .offset(x: min(max(width * value - knob / 2, 0), max(width - knob, 0)))
                        .animation(MT.Motion.allowed(MT.Motion.quick), value: dragging)
                }
            }
            .frame(height: HaloMetrics.levelBar)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    guard width > 0 else { return }
                    if !dragging, abs(drag.translation.width) > HaloMetrics.dragStart { dragging = true }
                    set?(Double(min(max(drag.location.x / width, 0), 1)))
                }
                .onEnded { _ in dragging = false; done?() }, including: set == nil ? .none : .all)
        }
        .frame(height: set == nil ? HaloMetrics.levelBar : HaloMetrics.tab)
        .accessibilityElement()
        .accessibilityValue("\(Int((value * 100).rounded())) Percent")
        .accessibilityAdjustableAction { direction in
            set?(min(max(value + (direction == .increment ? 0.1 : -0.1), 0), 1))
            done?()
        }
    }
}
