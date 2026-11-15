import SwiftUI
import AppKit
import MacToolsKit

/// The Lights tab: the keyboard backlight (`KeyboardLight`), a Control Center-style row.
@MainActor
final class LightsModule: HaloModule {
    let id = ModuleID.lights
    let title = "Lights"
    let symbol = "lightbulb"

    init() {}

    func start(_ halo: HaloContext) {}

    func expanded() -> AnyView { AnyView(LightsPage()) }
}

private struct LightsPage: View {
    var body: some View {
        VStack(spacing: MT.Space.s10) {
            if let level = keyboard.level {
                keyboardRow(level)
            } else {
                HaloEmptyState("lightbulb", "No Keyboard Light", detail: "This Mac has no keyboard backlight Halo can reach.")
            }
        }
        .frame(maxHeight: .infinity)
        .padding(.bottom, MT.Space.s4)
        .task { keyboard.refresh() }
    }

    private var keyboard: KeyboardLight { .shared }

    /// Like Control Center: the icon turns it on or off, the bar sets the level.
    private func keyboardRow(_ level: Double) -> some View {
        HStack(spacing: MT.Space.s10) {
            Button { keyboard.toggle() } label: {
                Image(systemName: keyboard.isOn ? "light.max" : "light.min").font(HaloType.glyphSmall)
                    .foregroundStyle(keyboard.isOn ? Color.black : Color.mtInk)
                    .frame(width: 28, height: 24)
                    .background(Capsule().fill(keyboard.isOn ? Color.mtInk : Color.mtFillInset))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(keyboard.isOn ? "Turn Keyboard Light Off" : "Turn Keyboard Light On")
            Text("Keyboard").font(HaloType.caption).foregroundStyle(Color.mtInkMuted).fixedSize()
            HaloLevelBar(level) { keyboard.set($0) }.accessibilityLabel("Keyboard Brightness")
            Text(keyboard.isOn ? "\(Int((level * 100).rounded()))%" : "Off")
                .font(HaloType.micro).foregroundStyle(Color.mtInkMuted).frame(width: 32, alignment: .trailing)
        }
        .padding(.horizontal, MT.Space.s12)
    }
}
