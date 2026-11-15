import SwiftUI

struct ClipboardRow: View {
    let model: HomeModel
    let tint: Color

    var body: some View {
        TileGroup {
            Button { Task { await model.sendClipboard() } } label: {
                ActionTile(title: "Send Clipboard To Mac", symbol: "arrow.up.doc.on.clipboard",
                           isBusy: model.activity == .sendingClipboard, tint: tint)
            }
            Button { Task { await model.fetchMacClipboard() } } label: {
                ActionTile(title: "Get Mac Clipboard", symbol: "arrow.down.doc",
                           isBusy: model.activity == .fetchingClipboard, tint: tint)
            }
        }
        .buttonStyle(.plain)
        .disabled(!model.isConnected)
    }
}

struct MacActionsRow: View {
    let model: HomeModel
    let tint: Color

    static let presets = [5, 10, 25]

    var body: some View {
        TileGroup {
            Button { Task { await model.lockMac() } } label: {
                ActionTile(title: "Lock Mac", symbol: "lock.fill", isBusy: model.activity == .locking, tint: tint)
            }
            Menu {
                ForEach(Self.presets, id: \.self) { minutes in
                    Button("\(minutes) Minutes") { Task { await model.startTimer(minutes: minutes) } }
                }
                Divider()
                Button("Custom", systemImage: "slider.horizontal.3") { model.sheet = .customTimer }
            } label: {
                ActionTile(title: "Start Timer", symbol: "timer", isBusy: model.activity == .startingTimer, tint: tint)
            }
            // No Focus tile: macOS has no public way for Halo to switch Focus, so it could only ever fail.
        }
        .buttonStyle(.plain)
        .disabled(!model.isConnected)
    }
}

/// Start Timer (Pairing+Settings group): presets and a stepper in one short sheet, one button that says what it starts.
struct CustomTimerSheet: View {
    let model: HomeModel
    let accent: Color
    @State private var minutes = 15
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    static let presets = [5, 10, 15, 25, 45, 60]
    static let range = 1...180

    var body: some View {
        VStack(spacing: Theme.Space.s26) {
            HStack(alignment: .top, spacing: Theme.Space.s12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Start Timer").font(Theme.Font.section).foregroundStyle(Color.haloInk).accessibilityAddTraits(.isHeader)
                    Text("Runs on \(model.macName)").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                HaloCloseButton { dismiss() }
            }

            HStack {
                stepButton("minus", label: "Fewer Minutes", by: -1)
                Spacer(minLength: Theme.Space.s8)
                VStack(spacing: 0) {
                    Text("\(minutes)")
                        .modifier(HaloBigNumber())
                        .foregroundStyle(Color.haloInk)
                        .contentTransition(.numericText(value: Double(minutes)))
                    Text("Minutes").font(Theme.Font.label).foregroundStyle(Color.haloInkMuted)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Minutes")
                .accessibilityValue("\(minutes)")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: step(1)
                    case .decrement: step(-1)
                    @unknown default: break
                    }
                }
                Spacer(minLength: Theme.Space.s8)
                stepButton("plus", label: "More Minutes", by: 1)
            }
            .padding(.horizontal, Theme.Space.s4)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.s8),
                                     count: typeSize.isAccessibilitySize ? 3 : Self.presets.count),
                      spacing: Theme.Space.s8) {
                ForEach(Self.presets, id: \.self) { preset in chip(preset) }
            }

            Button {
                dismiss()
                Task { await model.startTimer(minutes: minutes) }
            } label: {
                Label("Start \(minutes) Minute Timer", systemImage: "timer")
            }
            .buttonStyle(HaloPrimaryButtonStyle(fill: accent))
        }
        .padding(.horizontal, Theme.Space.s18)
        .padding(.top, Theme.Space.s18)
        .padding(.bottom, Theme.Space.s18)
        .animation(Theme.Motion.allowed(Theme.Motion.quick), value: minutes)
        .sensoryFeedback(.selection, trigger: minutes)
        .haloFittedSheet()
    }

    private func step(_ delta: Int) {
        minutes = min(max(minutes + delta, Self.range.lowerBound), Self.range.upperBound)
    }

    private func stepButton(_ symbol: String, label: String, by delta: Int) -> some View {
        Button { step(delta) } label: {
            Image(systemName: symbol)
                .font(Theme.Font.glyph)
                .foregroundStyle(Color.haloInk)
                .frame(width: 56, height: 56)
                .haloRaised(radius: 28)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .disabled(delta < 0 ? minutes <= Self.range.lowerBound : minutes >= Self.range.upperBound)
        .accessibilityLabel(label)
    }

    private func chip(_ preset: Int) -> some View {
        let isOn = preset == minutes
        return Button { minutes = preset } label: {
            VStack(spacing: 0) {
                Text("\(preset)").font(Theme.Font.title)
                Text("min").font(Theme.Font.small).opacity(isOn ? 0.8 : 1)
                    .foregroundStyle(isOn ? Color.haloOnAccent : Color.haloInkMuted)
            }
            .foregroundStyle(isOn ? Color.haloOnAccent : Color.haloInk)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(isOn ? accent : Color.haloFillInset, in: .rect(cornerRadius: Theme.Radius.card, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(preset) Minutes")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}
