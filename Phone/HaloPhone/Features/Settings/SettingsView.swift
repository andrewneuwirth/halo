import SwiftUI

struct SettingsView: View {
    let model: HomeModel
    @State private var isConfirmingForget = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = model.settings
        let accent = model.accent ?? Color.haloInk
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.s26) {
                    Text("Settings")
                        .font(Theme.Font.hero)
                        .foregroundStyle(Color.haloInk)
                        .accessibilityAddTraits(.isHeader)

                    macCard(accent)

                    VStack(alignment: .leading, spacing: Theme.Space.s8) {
                        SectionTitle(title: "Received Files")
                        DestinationPicker(selection: $settings.destination, accent: accent)
                        Text(settings.destination.detail)
                            .font(Theme.Font.meta)
                            .foregroundStyle(Color.haloInkMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Toggle("Haptics", isOn: $settings.hapticsEnabled)
                        .toggleStyle(HaloToggleStyle(accent: accent))
                        .padding(.horizontal, Theme.Space.s18)
                        .padding(.vertical, Theme.Space.s12)
                        .glassCard(radius: Theme.Radius.panel)

                    if let name = model.link.pairedMacName { forgetButton(name) }

                    Text(Self.version)
                        .font(Theme.Font.digits)
                        .foregroundStyle(Color.haloInkMuted)
                        .frame(maxWidth: .infinity)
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
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .tint(accent)
    }

    /// The paired Mac: glyph, name and the same live pill as Home's header.
    private func macCard(_ accent: Color) -> some View {
        let status = ConnectionStatus(model.link.state)
        return VStack(alignment: .leading, spacing: Theme.Space.s12) {
            HStack(spacing: Theme.Space.s12) {
                Image(systemName: "laptopcomputer")
                    .font(Theme.Font.glyph)
                    .foregroundStyle(accent)
                    .frame(width: Theme.Space.tap, height: Theme.Space.tap)
                    .background(Color.haloFillInset, in: .rect(cornerRadius: Theme.Radius.card, style: .continuous))
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    Text(model.link.pairedMacName == nil ? "No Mac Paired" : "Paired Mac")
                        .font(Theme.Font.meta)
                        .foregroundStyle(Color.haloInkMuted)
                    if let name = model.link.pairedMacName {
                        Text(name).font(Theme.Font.title).foregroundStyle(Color.haloInk)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.s8) { StatusPill(status: status); enterCode }
                VStack(alignment: .leading, spacing: Theme.Space.s8) { StatusPill(status: status); enterCode }
            }
        }
        .padding(Theme.Space.s18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: Theme.Radius.panel, tint: model.accent?.opacity(0.14))
        .animation(Theme.Motion.allowed(Theme.Motion.panel), value: model.link.state)
    }

    @ViewBuilder
    private var enterCode: some View {
        if model.link.state == .pairing {
            Button("Enter Code") { model.sheet = .pairing }
                .font(Theme.Font.label)
                .foregroundStyle(Color.haloInk)
                .padding(.horizontal, Theme.Space.s18)
                .frame(minHeight: Theme.Space.tap)
                .glassEffect(.regular.interactive(), in: .capsule)
                .buttonStyle(.plain)
        }
    }

    private func forgetButton(_ name: String) -> some View {
        Button(role: .destructive) { isConfirmingForget = true } label: {
            Label("Forget This Mac", systemImage: "trash")
                .font(Theme.Font.label)
                .foregroundStyle(Color.haloBad)
                .frame(maxWidth: .infinity, minHeight: Theme.Space.tap)
                .padding(.vertical, Theme.Space.s4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(Color.haloBad.opacity(0.2)).interactive(),
                     in: .rect(cornerRadius: Theme.Radius.panel, style: .continuous))
        .padding(.top, Theme.Space.s8)   // set apart from the settings above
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

/// Halo's segmented control: glass segments, the chosen one filled with the accent. Stacks at accessibility sizes.
private struct DestinationPicker: View {
    @Binding var selection: ReceiveDestination
    let accent: Color
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Theme.Space.s8))
                                                  : AnyLayout(HStackLayout(spacing: Theme.Space.s8))
        GlassEffectContainer(spacing: Theme.Space.s8) {
            layout {
                ForEach(ReceiveDestination.allCases) { option in
                    let isOn = option == selection
                    Button { selection = option } label: {
                        Text(option.title)
                            .font(Theme.Font.label)
                            .foregroundStyle(isOn ? Color.haloOnAccent : Color.haloInk)
                            .frame(maxWidth: .infinity, minHeight: Theme.Space.tap)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(isOn ? accent : nil).interactive(), in: .capsule)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Save To")
    }
}

/// An accent switch instead of the green system one. Still reads as a switch to VoiceOver.
private struct HaloToggleStyle: ToggleStyle {
    let accent: Color

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: Theme.Space.s12) {
                configuration.label
                    .font(Theme.Font.title)
                    .foregroundStyle(Color.haloInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Capsule()
                    .fill(configuration.isOn ? accent : Color.haloRingTrack)
                    .frame(width: 52, height: 32)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? Color.haloOnAccent : Color.haloSurface)
                            .padding(Theme.Space.s4)
                    }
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
