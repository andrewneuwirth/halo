import SwiftUI

struct PairingView: View {
    @State private var model: PairingModel
    let accent: Color
    @FocusState private var isTyping: Bool
    @Environment(\.dismiss) private var dismiss

    init(link: any LinkService, accent: Color) {
        _model = State(initialValue: PairingModel(link: link))
        self.accent = accent
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: Theme.Space.s26) {
                    VStack(spacing: Theme.Space.s8) {
                        Text("Pair With Your Mac").font(Theme.Font.hero).foregroundStyle(Color.haloInk)
                        Text("Enter the 6 digit code showing in your Mac's notch.")
                            .font(Theme.Font.body).foregroundStyle(Color.haloInkMuted)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                    codeBoxes
                    status
                }
                .padding(Theme.Space.screen)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.never)
            .background(Color.haloGround)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .onAppear {
            isTyping = true
            #if DEBUG
            // Screenshot hook: `-pairingCode 000000` types a code at launch.
            if let code = UserDefaults.standard.string(forKey: "pairingCode") { model.code = code }
            #endif
        }
        .onChange(of: model.code, initial: true) {
            if model.isComplete { Task { await model.submit() } }
        }
        .onChange(of: model.phase) {
            guard case .paired = model.phase else { return isTyping = true }
            isTyping = false
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                dismiss()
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

    /// Six boxes drawn over one invisible text field, so the system keyboard, paste and one-time-code autofill all work.
    private var codeBoxes: some View {
        let digits = Array(model.code)
        let isWrong = model.phase == .wrongCode
        return GlassEffectContainer(spacing: Theme.Space.s8) {
            HStack(spacing: Theme.Space.s8) {
                ForEach(0..<PairingModel.length, id: \.self) { index in
                    let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    let isActive = index == digits.count && model.phase == .entering
                    Text(index < digits.count ? String(digits[index]) : " ")
                        .font(Theme.Font.code)
                        .foregroundStyle(Color.haloInk)
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .glassEffect(.regular.tint(isWrong ? Color.haloBad.opacity(0.3) : isActive ? accent.opacity(0.15) : nil), in: shape)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)   // six boxes must fit one row
        .background {
            TextField("Pairing Code", text: $model.code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($isTyping)
                .opacity(0.01)
                .disabled(model.phase == .checking)
        }
        .contentShape(.rect)
        .onTapGesture { isTyping = true }
        .accessibilityElement()
        .accessibilityLabel("Pairing Code")
        .accessibilityValue(model.code.map(String.init).joined(separator: " "))
        .accessibilityAddTraits(.isButton)
        .animation(Theme.Motion.allowed(Theme.Motion.quick), value: model.code)
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .entering:
            EmptyView()
        case .checking:
            HStack(spacing: Theme.Space.s8) {
                ProgressView()
                Text("Checking").font(Theme.Font.title).foregroundStyle(Color.haloInk)
            }
        case .wrongCode:
            message("xmark.circle.fill", .haloBad, "That Code Did Not Match", "Check your Mac's notch and try again.")
        case .unreachable:
            message("exclamationmark.triangle.fill", .haloWarn, "Could Not Reach Your Mac", "Make sure Halo is open on your Mac, then try again.")
        case .paired(let macName):
            message("checkmark.circle.fill", .haloGood, "Paired With \(macName)", nil)
        }
    }

    private func message(_ symbol: String, _ color: Color, _ title: String, _ detail: String?) -> some View {
        VStack(spacing: Theme.Space.s8) {
            Image(systemName: symbol).font(Theme.Font.glyphLarge).foregroundStyle(color)
            Text(title).font(Theme.Font.title).foregroundStyle(Color.haloInk)
            if let detail {
                Text(detail).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}
