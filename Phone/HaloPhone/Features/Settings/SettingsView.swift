import SwiftUI

struct SettingsView: View {
    let model: HomeModel
    @State private var isConfirmingForget = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = model.settings
        let accent = model.accent ?? Color.haloInk
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HaloCloseButton(tint: accent) { dismiss() }
                Text("Settings")
                    .font(Theme.Font.hero)
                    .foregroundStyle(Color.haloInk)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, Theme.Space.s26)

                macCard(accent).padding(.top, Theme.Space.s18)

                CapsLabel(title: "Save Received Files To")
                    .padding(.horizontal, Theme.Space.s4)
                    .padding(.top, Theme.Space.s26)
                    .padding(.bottom, Theme.Space.s8)
                DestinationRows(selection: $settings.destination, accent: accent)

                Toggle(isOn: $settings.hapticsEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Haptics").font(Theme.Font.title).foregroundStyle(Color.haloInk)
                        Text("A small tap when things send or arrive.").font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                    }
                }
                .toggleStyle(HaloToggleStyle(accent: accent, symbol: "iphone.radiowaves.left.and.right"))
                .padding(.horizontal, Theme.Space.screen)
                .padding(.vertical, Theme.Space.s12)
                .haloRaised()
                .padding(.top, Theme.Space.s18)

                if let name = model.link.pairedMacName { forgetButton(name).padding(.top, Theme.Space.s26) }

                Text(Self.version)
                    .font(Theme.Font.digits)
                    .foregroundStyle(Color.haloInkMuted)
                    .frame(maxWidth: .infinity)
                    .padding(.top, Theme.Space.s18)
            }
            .padding(Theme.Space.screen)
            .animation(Theme.Motion.allowed(Theme.Motion.quick), value: settings.destination)
        }
        .scrollIndicators(.hidden)
        #if DEBUG
        // Screenshot hook: `-scrollBottom YES` starts at the bottom, like Home.
        .defaultScrollAnchor(UserDefaults.standard.bool(forKey: "scrollBottom") ? .bottom : nil)
        #endif
        .background(HaloBackground(accent: model.accent))
        .presentationBackground(Color.haloGround)
        .tint(accent)
    }

    /// The paired Mac: glyph, name and its status on one line; stacked when the text is large.
    private func macCard(_ accent: Color) -> some View {
        let status = ConnectionStatus(model.link.state)
        let name = VStack(alignment: .leading, spacing: 2) {
            Text(model.link.pairedMacName == nil ? "No Mac Paired" : "Paired Mac")
                .font(Theme.Font.meta)
                .foregroundStyle(Color.haloInkMuted)
            if let macName = model.link.pairedMacName {
                Text(macName).font(Theme.Font.title).foregroundStyle(Color.haloInk)
            }
        }
        return VStack(alignment: .leading, spacing: Theme.Space.s12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.s12) {
                    glyph(accent)
                    name.fixedSize()
                    Spacer(minLength: Theme.Space.s8)
                    StatusLine(status: status)
                }
                VStack(alignment: .leading, spacing: Theme.Space.s8) {
                    name.fixedSize(horizontal: false, vertical: true)
                    StatusLine(status: status)
                }
            }
            if model.link.state == .pairing {
                Button("Enter Code") { model.sheet = .pairing }
                    .buttonStyle(HaloPrimaryButtonStyle(fill: accent))
            }
        }
        .padding(Theme.Space.screen)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: Theme.Radius.panel, tint: model.accent?.opacity(0.14))
        .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.link.state)
    }

    private func glyph(_ accent: Color) -> some View {
        Image(systemName: "laptopcomputer")
            .font(Theme.Font.glyph)
            .foregroundStyle(accent)
            .frame(width: Theme.Space.tap, height: Theme.Space.tap)
            .background(Color.haloFillInset, in: .rect(cornerRadius: Theme.Radius.card, style: .continuous))
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .accessibilityHidden(true)
    }

    /// A rare, risky action: outlined in red and set apart, not a loud filled block.
    private func forgetButton(_ name: String) -> some View {
        Button(role: .destructive) { isConfirmingForget = true } label: {
            Label("Forget This Mac", systemImage: "trash")
                .font(Theme.Font.label)
                .foregroundStyle(Color.haloBad)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Space.screen)
                .padding(.vertical, Theme.Space.s12)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color.haloBad.opacity(0.05), in: .rect(cornerRadius: Theme.Radius.panel, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                        .strokeBorder(Color.haloBad.opacity(0.35), lineWidth: 1)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .confirmationDialog("Forget \(name)?", isPresented: $isConfirmingForget, titleVisibility: .visible) {
            Button("Forget This Mac", role: .destructive) {
                model.link.forgetMac()
                dismiss()
            }
        } message: {
            Text("You will need the code from your Mac's notch to pair again.")
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Halo \(short) (\(build))"
    }
}

/// Small caps section label.
private struct CapsLabel: View {
    let title: String
    var body: some View {
        Text(title)
            .font(Theme.Font.caps)
            .tracking(1.1)
            .textCase(.uppercase)
            .foregroundStyle(Color.haloInkMuted)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The connection as a coloured symbol and a word; a pulsing dot while looking, never a spinner.
private struct StatusLine: View {
    let status: ConnectionStatus

    var body: some View {
        HStack(spacing: Theme.Space.s6) {
            switch status.symbol {
            case .spinner: HaloPulseDot(color: status.color)
            case .icon(let name): Image(systemName: name).foregroundStyle(status.color)
            }
            Text(status.title).font(Theme.Font.label).foregroundStyle(Color.haloInk)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Mac Status: \(status.title)")
    }
}

/// Three radio rows in one card. Each choice explains itself before it is picked;
/// at accessibility sizes only the chosen row keeps its explanation.
private struct DestinationRows: View {
    @Binding var selection: ReceiveDestination
    let accent: Color
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            ForEach(ReceiveDestination.allCases) { option in
                if option != ReceiveDestination.allCases.first { Divider().overlay(Color.haloHairline) }
                row(option)
            }
        }
        .clipShape(.rect(cornerRadius: Theme.Radius.panel, style: .continuous))
        .haloRaised()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Save Received Files To")
    }

    private func row(_ option: ReceiveDestination) -> some View {
        let isOn = option == selection
        let large = typeSize.isAccessibilitySize
        return Button { selection = option } label: {
            HStack(alignment: .top, spacing: Theme.Space.s12) {
                ZStack {
                    if isOn {
                        Circle().fill(accent)
                        Image(systemName: "checkmark").font(Theme.Font.small.weight(.bold)).foregroundStyle(Color.haloOnAccent)
                    } else {
                        Circle().strokeBorder(Color.haloRingTrack, lineWidth: 2)
                    }
                }
                .frame(width: 24, height: 24)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title).font(Theme.Font.title).foregroundStyle(Color.haloInk)
                    if !large || isOn {
                        Text(option.detail).font(Theme.Font.meta).foregroundStyle(Color.haloInkMuted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                if !large {
                    Image(systemName: option.symbol)
                        .font(Theme.Font.title)
                        .foregroundStyle(isOn ? accent : Color.haloInkMuted)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Theme.Space.screen)
            .padding(.vertical, Theme.Space.s12)
            .frame(minHeight: Theme.Space.tap)
            .background(isOn ? accent.opacity(0.12) : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(option.title)
        .accessibilityHint(option.detail)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

/// A squircle accent switch instead of the green system one. Still reads as a switch to VoiceOver.
private struct HaloToggleStyle: ToggleStyle {
    let accent: Color
    let symbol: String
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: Theme.Space.s12) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: symbol).font(Theme.Font.glyph).foregroundStyle(accent).accessibilityHidden(true)
                }
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    .fill(configuration.isOn ? accent : Color.haloRingTrack)
                    .frame(width: 54, height: 32)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(configuration.isOn ? Color.haloOnAccent : Color.haloSurface)
                            .frame(width: 26, height: 26)
                            .shadow(color: .haloShadow, radius: 2, y: 1)
                            .overlay {
                                if configuration.isOn {
                                    Image(systemName: "checkmark").font(Theme.Font.small.weight(.bold)).foregroundStyle(accent)
                                }
                            }
                            .padding(3)
                    }
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .animation(Theme.Motion.allowed(Theme.Motion.quick), value: configuration.isOn)
            }
            .frame(minHeight: Theme.Space.tap)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityRemoveTraits(.isButton)
    }
}
