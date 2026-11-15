import SwiftUI
import UIKit

/// Pairing: a drawing of the Mac's notch, the code in one capsule grouped 3+3 like the Mac shows it,
/// and Halo's own keypad (no stock text field or keyboard).
struct PairingView: View {
    @State private var model: PairingModel
    let accent: Color
    @State private var isShowingHelp = false
    @State private var shakes = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(link: any LinkService, accent: Color) {
        _model = State(initialValue: PairingModel(link: link))
        self.accent = accent
    }

    private var isWrong: Bool {
        if case .wrongCode = model.phase { true } else { false }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: Theme.Space.s26) {
                    ZStack(alignment: .topLeading) {
                        NotchMirror(isNewCode: isWrong)
                            .frame(maxWidth: .infinity)
                            .padding(.top, Theme.Space.s26)
                        HaloCloseButton { dismiss() }
                    }
                    VStack(spacing: Theme.Space.s6) {
                        Text("Enter The Pairing Code")
                            .font(Theme.Font.screenTitle)
                            .foregroundStyle(Color.haloInk)
                            .accessibilityAddTraits(.isHeader)
                        Text("It shows in your Mac's notch.")
                            .font(Theme.Font.body)
                            .foregroundStyle(Color.haloInkMuted)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                    CodeCapsule(model: model, accent: accent)
                        .keyframeAnimator(initialValue: CGFloat.zero, trigger: shakes) { content, offset in
                            content.offset(x: offset)
                        } keyframes: { _ in
                            KeyframeTrack {
                                LinearKeyframe(-12, duration: 0.06)
                                LinearKeyframe(10, duration: 0.08)
                                LinearKeyframe(-6, duration: 0.08)
                                LinearKeyframe(4, duration: 0.08)
                                SpringKeyframe(0, duration: 0.2)
                            }
                        }
                    status
                }
                .padding(.horizontal, Theme.Space.screen)
                .padding(.top, Theme.Space.screen)
                .padding(.bottom, Theme.Space.s18)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)

            PairingKeypad(model: model)
                .padding(.horizontal, Theme.Space.screen)
                .padding(.bottom, Theme.Space.s8)
        }
        .background(Color.haloGround)
        .presentationBackground(Color.haloGround)
        .animation(Theme.Motion.allowed(Theme.Motion.quick), value: model.phase)
        .onAppear {
            #if DEBUG
            // Screenshot hook: `-pairingCode 000000` types a code at launch.
            if let code = UserDefaults.standard.string(forKey: "pairingCode") { model.code = code }
            #endif
        }
        .onChange(of: model.code, initial: true) {
            if model.isComplete { Task { await model.submit() } }
        }
        .onChange(of: model.phase) {
            switch model.phase {
            case .wrongCode:
                if !reduceMotion { shakes += 1 }
                AccessibilityNotification.Announcement("That code did not match. Your Mac now shows a new code. Type that one.").post()
            case .unreachable:
                AccessibilityNotification.Announcement("Could not reach your Mac.").post()
            case .paired(let macName):
                AccessibilityNotification.Announcement("Paired with \(macName).").post()
                Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    dismiss()
                }
            case .entering, .checking:
                break
            }
        }
        .sensoryFeedback(trigger: model.phase) { _, new in
            switch new {
            case .paired: .success
            case .wrongCode, .unreachable: .error
            case .entering, .checking: nil
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .entering:
            VStack(spacing: Theme.Space.s8) {
                Button { isShowingHelp.toggle() } label: {
                    Label("Not Seeing A Code?", systemImage: "questionmark.circle")
                        .font(Theme.Font.label)
                        .foregroundStyle(Color.haloInkMuted)
                        .padding(.horizontal, Theme.Space.s12)
                        .frame(minHeight: 32)
                        .background(Color.haloFillInset, in: .capsule)
                        .frame(minHeight: Theme.Space.tap)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(isShowingHelp ? "Expanded" : "Collapsed")
                if isShowingHelp {
                    Text("Right-click the notch on your Mac and choose Pair iPhone.")
                        .font(Theme.Font.meta)
                        .foregroundStyle(Color.haloInkMuted)
                        .transition(.opacity)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .animation(Theme.Motion.allowed(Theme.Motion.quick), value: isShowingHelp)
        case .checking:
            HStack(spacing: Theme.Space.s8) {
                HaloPulseDot(color: accent)
                Text("Checking").font(Theme.Font.title).foregroundStyle(Color.haloInk)
            }
            .accessibilityElement(children: .combine)
        case .wrongCode:
            message("xmark.circle.fill", .haloBad, "That Code Did Not Match", "Your Mac now shows a new code. Type that one.")
        case .unreachable:
            message("exclamationmark.triangle.fill", .haloWarn, "Could Not Reach Your Mac", "Make sure Halo is open on your Mac, then try again.")
        case .paired(let macName):
            message("checkmark.circle.fill", .haloGood, "Paired With \(macName)", nil)
        }
    }

    private func message(_ symbol: String, _ color: Color, _ title: String, _ detail: String?) -> some View {
        VStack(spacing: Theme.Space.s4) {
            Label {
                Text(title).font(Theme.Font.title).foregroundStyle(Color.haloInk)
            } icon: {
                Image(systemName: symbol).foregroundStyle(color)
            }
            if let detail {
                Text(detail).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// Six slots in one capsule, 3+3 with a dash between, an accent caret where the next digit goes.
/// One VoiceOver element: it reads the digits so far, and offers Paste and Delete as actions.
private struct CodeCapsule: View {
    let model: PairingModel
    let accent: Color
    @State private var caretOn = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let (digits, isWrong): ([Character], Bool) = switch model.phase {
        case .wrongCode(let typed): (Array(typed), true)
        default: (Array(model.code), false)
        }
        HStack(spacing: Theme.Space.s6) {
            ForEach(0..<PairingModel.length, id: \.self) { index in
                if index == PairingModel.length / 2 {
                    Capsule().fill(Color.haloRingTrack).frame(width: 14, height: 3)
                }
                slot(index, digits: digits, isWrong: isWrong)
            }
        }
        .padding(.horizontal, Theme.Space.s18)
        .frame(maxWidth: .infinity, minHeight: 80)
        .background(isWrong ? Color.haloBad.opacity(0.1) : Color.haloSurface, in: .capsule)
        .overlay { if isWrong { Capsule().strokeBorder(Color.haloBad, lineWidth: 1.5) } }
        .shadow(color: isWrong ? .clear : .haloShadow, radius: 12, y: 4)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)   // six digits must fit one row
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pairing Code")
        .accessibilityValue(digits.isEmpty ? "Empty" : digits.map(String.init).joined(separator: " ") + ", \(digits.count) of 6")
        .accessibilityAction(named: "Paste Code") { model.paste(UIPasteboard.general.string) }
        .accessibilityAction(named: "Delete Digit") { model.deleteLast() }
        .task {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(0.55))
                caretOn.toggle()
            }
        }
    }

    @ViewBuilder
    private func slot(_ index: Int, digits: [Character], isWrong: Bool) -> some View {
        ZStack {
            if index < digits.count {
                Text(String(digits[index]))
                    .font(Theme.Font.codeSlot)
                    .foregroundStyle(isWrong ? Color.haloBad : Color.haloInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else if index == digits.count, model.phase == .entering {
                Capsule().fill(accent).frame(width: 3, height: 34).opacity(caretOn ? 1 : 0.15)
            } else {
                Circle().fill(Color.haloRingTrack).frame(width: 8, height: 8)
            }
        }
        .frame(maxWidth: 42, minHeight: 56)
        .animation(Theme.Motion.allowed(Theme.Motion.quick), value: digits.count)
    }
}

/// Halo's keypad: digits on raised keys, Paste bottom left, delete bottom right. Keys grow with text size.
private struct PairingKeypad: View {
    let model: PairingModel
    @ScaledMetric(relativeTo: .title) private var keyHeight: CGFloat = 60
    @State private var taps = 0

    var body: some View {
        Grid(horizontalSpacing: Theme.Space.s8, verticalSpacing: Theme.Space.s8) {
            ForEach(0..<3) { row in
                GridRow {
                    ForEach(1...3, id: \.self) { column in digitKey(row * 3 + column) }
                }
            }
            GridRow {
                key(label: "Paste Code") { model.paste(UIPasteboard.general.string) } content: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                        .font(Theme.Font.label)
                        .foregroundStyle(Color.haloInkMuted)
                }
                digitKey(0)
                key(label: "Delete") { model.deleteLast() } content: {
                    Image(systemName: "delete.left").font(Theme.Font.glyphLarge).foregroundStyle(Color.haloInk)
                }
            }
        }
        .disabled(!model.acceptsInput)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
    }

    private func digitKey(_ digit: Int) -> some View {
        Button { tap { model.type(digit) } } label: {
            Text("\(digit)")
                .font(Theme.Font.key)
                .foregroundStyle(Color.haloInk)
                .frame(maxWidth: .infinity, minHeight: keyHeight)
                .haloRaised()
        }
        .buttonStyle(KeyStyle())
    }

    private func key<Content: View>(label: String, action: @escaping () -> Void, @ViewBuilder content: () -> Content) -> some View {
        Button { tap(action) } label: {
            content().frame(maxWidth: .infinity, minHeight: keyHeight).contentShape(.rect)
        }
        .buttonStyle(KeyStyle())
        .accessibilityLabel(label)
    }

    private func tap(_ action: () -> Void) {
        action()
        taps += 1
    }
}

private struct KeyStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .animation(Theme.Motion.allowed(Theme.Motion.quick), value: configuration.isPressed)
    }
}

/// A drawing of the top of the Mac's screen with the open notch, showing where the code appears.
struct NotchMirror: View {
    var isNewCode = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [.haloWallpaperTop, .haloWallpaperMiddle, .haloWallpaperBottom],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                VStack(spacing: 2) {
                    Text(isNewCode ? "NEW CODE" : "PAIRING CODE")
                        .font(Theme.Font.drawing)
                        .tracking(0.6)
                        .foregroundStyle(Color.haloNotchMuted)
                    Text("\u{2022}\u{2022}\u{2022} \u{2022}\u{2022}\u{2022}")
                        .font(Theme.Font.section)
                        .tracking(3)
                        .foregroundStyle(Color.haloNotchInk)
                }
                .frame(width: 150, height: 58)
                .background(Color.haloNotch, in: UnevenRoundedRectangle(bottomLeadingRadius: 20, bottomTrailingRadius: 20, style: .continuous))
            }
            .padding([.horizontal, .top], 6)
            .frame(width: 236, height: 92)
            .background(Color.haloDeviceBezel, in: UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16, style: .continuous))
            Rectangle().fill(Color.haloHairline).frame(width: 264, height: 1)
        }
        .dynamicTypeSize(.large)   // a fixed size drawing
        .accessibilityHidden(true)
    }
}
