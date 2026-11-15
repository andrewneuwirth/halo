import SwiftUI
import AppKit
import MacToolsKit

/// Other lights a module from the private folder (see Package.swift) adds to the Lights tab: a row above the keyboard
/// row while `shown`, and menu items for the Lights card in Customize and the right-click menu (mark switches
/// `offControls` to keep them off the Controls page). Register in `privateModules()`, before the modules start.
@MainActor
protocol LightsSource: AnyObject {
    var shown: Bool { get }            // must read @Observable state, so the page follows it
    func row() -> AnyView
    func menuItems() -> [NSMenuItem]
    func start()                       // with the Lights module
    func selfCheck()
}

/// The Lights tab: the keyboard backlight (`KeyboardLight`), a Control Center-style row, plus any `LightsSource`.
@MainActor
final class LightsModule: HaloModule, MenuContributor {
    let id = ModuleID.lights
    let title = "Lights"
    let symbol = "lightbulb"
    static var sources: [any LightsSource] = []

    init() {}

    func start(_ halo: HaloContext) { Self.sources.forEach { $0.start() } }

    func menuItems() -> [NSMenuItem] { Self.sources.flatMap { $0.menuItems() } }

    func expanded() -> AnyView { AnyView(LightsPage()) }

    func selfCheck() { Self.sources.forEach { $0.selfCheck() } }
}

private struct LightsPage: View {
    var body: some View {
        let shown = LightsModule.sources.filter(\.shown)
        VStack(spacing: MT.Space.s10) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, source in source.row() }
            if let level = keyboard.level {
                keyboardRow(level)
            } else if shown.isEmpty {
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
