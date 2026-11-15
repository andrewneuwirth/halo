import SwiftUI

/// Chooses the one-time setup or Home at app start.
struct FirstRunGate: View {
    let model: HomeModel
    @State private var setup: FirstRunModel?

    init(model: HomeModel) {
        self.model = model
        _setup = State(initialValue: FirstRunModel.isNeeded(link: model.link) ? FirstRunModel(link: model.link) : nil)
    }

    var body: some View {
        ZStack {
            if let setup {
                FirstRunView(model: setup) {
                    setup.finish()
                    withAnimation(Theme.Motion.allowed(Theme.Motion.panel)) { self.setup = nil }
                }
                .transition(.opacity)
            } else {
                // Home opens the pairing sheet by itself once the Mac shows a code (HomeModel.connectionChanged).
                HomeView(model: model).transition(.opacity)
            }
        }
    }
}

/// Set Up Halo: a drawing of the Mac and iPhone, then three steps. The current step is raised and
/// the button says what it does. Step 3 hands off to the pairing screen.
struct FirstRunView: View {
    let model: FirstRunModel
    let done: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                MacAndPhone()
                    .frame(maxWidth: .infinity)
                    .padding(.top, Theme.Space.s26 * 2)
                VStack(alignment: .leading, spacing: Theme.Space.s6) {
                    Text("Set Up Halo")
                        .font(Theme.Font.hero)
                        .foregroundStyle(Color.haloInk)
                        .accessibilityAddTraits(.isHeader)
                    Text("Three steps and your iPhone works with your Mac's notch.")
                        .font(Theme.Font.body)
                        .foregroundStyle(Color.haloInkMuted)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Theme.Space.s8)
                .padding(.top, Theme.Space.s26 * 2)

                VStack(spacing: Theme.Space.s8) {
                    ForEach(FirstRunModel.Step.allCases, id: \.self) { step in
                        StepRow(step: step, current: model.step)
                    }
                }
                .padding(.top, Theme.Space.s26 + Theme.Space.s12)
            }
            .padding(.horizontal, Theme.Space.screen)
            .padding(.bottom, Theme.Space.s18)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .background(Color.haloGround.ignoresSafeArea())
        .scrollEdgeEffectHidden(true, for: .top)
        .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.step)
        .onChange(of: model.link.state) {
            guard model.step == .typeCode else { return }
            switch model.link.state {
            case .pairing, .connected: done()   // the Mac shows a code: on to the pairing screen
            case .idle, .searching, .failed: break
            }
        }
    }

    private var footer: some View {
        VStack(spacing: Theme.Space.s18) {
            Button(buttonTitle) {
                if model.step == .typeCode { done() } else { model.next() }
            }
            .buttonStyle(HaloPrimaryButtonStyle(fill: .haloInk))

            switch model.step {
            case .openMac:
                EmptyView()
            case .allowNetwork:
                Text("Nothing leaves your network.").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            case .typeCode:
                let status = ConnectionStatus(model.link.state)
                VStack(spacing: Theme.Space.s4) {
                    HStack(spacing: Theme.Space.s8) {
                        HaloPulseDot(color: status.color, isPulsing: status.symbol == .spinner)
                        Text(status.title).font(Theme.Font.label).foregroundStyle(Color.haloInk)
                    }
                    if let detail = status.detail {
                        Text(detail).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Theme.Space.screen)
        .padding(.top, Theme.Space.s12)
        .padding(.bottom, Theme.Space.s8)
        .background(Color.haloGround)
    }

    private var buttonTitle: String {
        switch model.step {
        case .openMac: "Next"
        case .allowNetwork: "Allow Local Network"
        case .typeCode: "Type The Code"
        }
    }
}

private struct StepRow: View {
    let step: FirstRunModel.Step
    let current: FirstRunModel.Step

    var body: some View {
        let isCurrent = step == current
        let isDone = step < current
        HStack(alignment: .top, spacing: Theme.Space.s18) {
            ZStack {
                Circle().fill(isCurrent ? Color.haloInk : Color.haloFillInset)
                if isDone {
                    Image(systemName: "checkmark").font(Theme.Font.label).foregroundStyle(Color.haloGood)
                } else {
                    Text("\(step.rawValue)").font(Theme.Font.label).foregroundStyle(isCurrent ? Color.haloGround : Color.haloInkMuted)
                }
            }
            .frame(width: 28, height: 28)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.Font.title).foregroundStyle(isCurrent ? Color.haloInk : Color.haloInkMuted)
                Text(detail).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Theme.Space.screen)
        .padding(.vertical, Theme.Space.screen)
        .background { if isCurrent { Color.clear.haloRaised(radius: Theme.Radius.section) } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(step.rawValue): \(title). \(detail)")
        .accessibilityValue(isDone ? "Done" : isCurrent ? "Current Step" : "")
    }

    private var title: String {
        switch step {
        case .openMac: "Open Halo On Your Mac"
        case .allowNetwork: "Allow Local Network"
        case .typeCode: "Type The Code"
        }
    }

    private var detail: String {
        switch step {
        case .openMac: "Right-click the notch and choose Pair iPhone."
        case .allowNetwork: "So your iPhone can find your Mac on this Wi\u{2011}Fi."
        case .typeCode: "Your Mac shows 6 digits in the notch."
        }
    }
}

/// A drawing of the Mac (notch at the top of its screen) joined to an iPhone by a dashed line.
private struct MacAndPhone: View {
    var body: some View {
        ZStack {
            Capsule().fill(Color.haloDeviceBase)
                .frame(width: 224, height: 8)
                .position(x: 116, y: 122)
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(LinearGradient(colors: [.haloWallpaperTop, .haloWallpaperMiddle, .haloWallpaperBottom],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                UnevenRoundedRectangle(bottomLeadingRadius: 6, bottomTrailingRadius: 6, style: .continuous)
                    .fill(Color.haloNotch)
                    .frame(width: 56, height: 12)
            }
            .padding(5)
            .frame(width: 180, height: 116)
            .background(Color.haloDeviceBezel, in: UnevenRoundedRectangle(topLeadingRadius: 9, topTrailingRadius: 9, style: .continuous))
            .position(x: 116, y: 60)
            Path { path in
                path.move(to: CGPoint(x: 208, y: 72))
                path.addLine(to: CGPoint(x: 236, y: 72))
            }
            .stroke(Color.haloInkMuted, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.haloSurface)
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.haloInk, lineWidth: 2.5)
                }
                .overlay(alignment: .top) { Capsule().fill(Color.haloInk).frame(width: 20, height: 6).padding(.top, 8) }
                .frame(width: 62, height: 118)
                .position(x: 269, y: 83)
        }
        .frame(width: 304, height: 146)
        .accessibilityHidden(true)
    }
}
