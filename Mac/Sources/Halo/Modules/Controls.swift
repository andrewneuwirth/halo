import SwiftUI
import AppKit
import MacToolsKit

/// The Controls tab: volume and brightness sliders, and every setting and action of the right-click menu, so
/// nothing needs a right-click. The settings are the menu's own items (`appSettings`, each module's
/// `MenuContributor`), drawn as switches, chips and pop-up menus: one source of truth, no other module's types.
@MainActor
final class ControlsModule: HaloModule {
    let id = ModuleID.controls
    let title = "Controls"
    let symbol = "slider.horizontal.3"

    private var halo: HaloContext?

    init() {}

    func start(_ halo: HaloContext) { self.halo = halo }

    func expanded() -> AnyView {
        guard let halo else { return AnyView(EmptyView()) }
        return AnyView(ControlsPage(registry: halo.registry))
    }
}

private struct ControlsPage: View {
    let registry: ModuleRegistry
    /// Bumped after every change made here: the login item and the lock setting are not observable.
    @State private var tick = 0
    @State private var volume = OutputVolume.read()
    @State private var brightness = Brightness.read()

    var body: some View {
        let groups = [appSettings()] + moduleSettings(registry)
        let items = groups.flatMap { $0 }
        // The page has room for the on/off switches only (132 pt): items marked `offControls` stay on their module's
        // Customize card and the right-click menu.
        let onCard: Set<String> = ["Oasis Lights"]   // Oasis: Customize and the right-click menu
        let toggles = items.compactMap { $0 as? MenuAction }.filter { $0.isToggle && !$0.offControls && !onCard.contains($0.title) }
        // Pop-up menus (Keep Awake) before one-off chips (Pick Colour).
        let others = items.filter { !(($0 as? MenuAction)?.isToggle ?? false) && !(($0 as? MenuAction)?.offControls ?? false)
            && $0.title != "Test Alert" && !onCard.contains($0.title) }
            .sorted { $0.submenu != nil && $1.submenu == nil }
        HStack(alignment: .top, spacing: MT.Space.s18) {
            VStack(alignment: .leading, spacing: MT.Space.s6) {
                if let volume {
                    slider(OutputVolume.symbol(level: volume.level, muted: volume.muted), "Volume",
                           volume.muted ? 0 : volume.level) { level in
                        if OutputVolume.set(level: level, muted: false) { self.volume = OutputVolume.read() }
                    }
                }
                // One brightness slider per display, named: MacBook, then each external monitor (DDC/CI).
                if let brightness {
                    slider("sun.max.fill", Brightness.builtInName, brightness) { level in
                        if Brightness.set(level) { self.brightness = level }
                    }
                }
                ForEach(MonitorBrightness.shared.screens) { screen in
                    if let level = screen.level {
                        slider("sun.max.fill", screen.name, level) { MonitorBrightness.shared.set(screen.id, $0) }
                    } else {
                        Text("\(screen.name): \(screen.unavailable ? MonitorBrightness.unavailableText : "Reading Brightness…")")
                            .font(HaloType.caption).foregroundStyle(Color.mtInkMuted).lineLimit(2)
                            .minimumScaleFactor(HaloType.microMinScale)
                    }
                }
                // The actions share one row so the page fits its 132 pt without spilling into the tabs.
                HStack(spacing: MT.Space.s8) {
                    ForEach(Array(others.enumerated()), id: \.offset) { _, item in action(item) }
                }
                .padding(.top, MT.Space.s4 / 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: MT.Space.s4 / 2) {   // five switches fit in 132 pt
                ForEach(Array(toggles.enumerated()), id: \.offset) { _, item in
                    SettingSwitch(title: Self.short[item.title] ?? item.title, on: item.state == .on) { run(item) }
                }
            }
            .fixedSize(horizontal: true, vertical: false)   // its own width; the sliders and chips get the rest
        }
        .padding(.horizontal, MT.Space.s12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()   // never draw over the tab strip, whatever is added later
        .id(tick)
    }

    /// Page labels for long menu titles, so every switch reads at one size with no "…".
    static let short = ["Lock Screen Widgets": "Lock Screen", "Lyrics Under The Notch": "Lyrics Line",
                        "Volume And Brightness HUD": "Volume HUD"]

    private func run(_ item: NSMenuItem) {
        (item as? MenuAction)?.runAction()
        tick += 1
    }

    /// name nil: the volume (its icon says it); a brightness slider is named for its display.
    private func slider(_ symbol: String, _ name: String?, _ level: Double, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: MT.Space.s8) {
            Image(systemName: symbol).font(HaloType.glyphSmall).foregroundStyle(Color.mtInk).frame(width: HaloMetrics.tab)
            // A fixed name column so every bar starts and ends at the same place.
            Text(name ?? "").font(HaloType.caption).foregroundStyle(Color.mtInkMuted).lineLimit(1)
                .minimumScaleFactor(HaloType.microMinScale).frame(width: 64, alignment: .leading)
            HaloLevelBar(level, set: set).accessibilityLabel(name == "Volume" ? "Volume" : "\(name ?? "") Brightness")
        }
    }

    /// A one-off action is a chip; an item with a submenu (Keep Awake) is a pop-up menu titled with its state.
    @ViewBuilder private func action(_ item: NSMenuItem) -> some View {
        if let submenu = item.submenu {
            // Keep Awake's submenu starts with a disabled line naming its state ("On Until 6 PM") while it is on.
            let status = item.state == .on ? submenu.items.first { !$0.isEnabled }?.title ?? "On" : "Off"
            Menu {
                MenuItems(items: submenu.items, run: run)
            } label: {
                Text("\(item.title): \(status)").font(HaloType.caption).lineLimit(1).minimumScaleFactor(HaloType.microMinScale)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .padding(.horizontal, MT.Space.s10)
            .padding(.vertical, MT.Space.s4)
            .background(Capsule().fill(item.state == .on ? Color.mtFillHover : Color.mtFillInset))
            .fixedSize()
        } else if let hex = (item as? MenuAction)?.swatch {
            HStack(spacing: MT.Space.s8) {
                HaloChip(item.title) { run(item) }.fixedSize()   // never squeezed to "P"
                Circle().fill(Color(nsColor: NSColor(hex: hex))).frame(width: MT.Space.s12, height: MT.Space.s12)
                    .overlay(Circle().stroke(Color.mtHairline))
            }
            .fixedSize()
            .help(hex)   // the hex lives in the tooltip (and on the clipboard): the row has no room for it beside Keep Awake
        } else {
            HaloChip(item.title.replacingOccurrences(of: "…", with: "")) { run(item) }
        }
    }
}

/// NSMenu items as SwiftUI menu content, submenus included.
private struct MenuItems: View {
    let items: [NSMenuItem]
    let run: (NSMenuItem) -> Void

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            if item.isSeparatorItem {
                Divider()
            } else if let submenu = item.submenu {
                Menu(item.title) { MenuItems(items: submenu.items, run: run) }
            } else if !item.isEnabled {
                Text(item.title)
            } else if (item as? MenuAction)?.isToggle == true {
                Toggle(item.title, isOn: Binding(get: { item.state == .on }, set: { _ in run(item) }))
            } else {
                Button(item.title) { run(item) }
            }
        }
    }
}

/// One setting: its name, and a switch drawn in Halo's ink (the system switch greys out in a window that is never key).
private struct SettingSwitch: View {
    let title: String
    let on: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: MT.Space.s8) {
                Text(title).font(HaloType.caption).foregroundStyle(on ? Color.mtInk : Color.mtInkMuted)
                    .lineLimit(1).fixedSize()
                Spacer(minLength: 0)
                Capsule().fill(on ? Color.mtGood : Color.mtFillHover)
                    .frame(width: HaloMetrics.switchWidth, height: HaloMetrics.knob + MT.Space.s6)
                    .overlay(alignment: on ? .trailing : .leading) {
                        Circle().fill(Color.mtInk).frame(width: HaloMetrics.knob + MT.Space.s4 / 2).padding(MT.Space.s4 / 2)
                    }
            }
            .frame(height: 20)   // six switches fit the 132 pt page
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(MT.Motion.allowed(MT.Motion.quick), value: on)
        .accessibilityLabel(title)
        .accessibilityValue(on ? "On" : "Off")
    }
}
