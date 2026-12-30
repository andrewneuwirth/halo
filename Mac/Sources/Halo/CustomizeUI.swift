import AppKit
import MacToolsUpdates
import SwiftUI
import CoreLocation
import MacToolsKit

/// Customize Halo (right-click the notch), and the same pages as a walkthrough on the first launch.
@MainActor
enum CustomizeWindow {
    private static var window: NSWindow?

    static func show(_ store: any CustomizeStore, walkthrough: Bool = false) {
        if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        let view = walkthrough
            ? AnyView(Walkthrough(store: store) { window?.close() }.frame(minWidth: 640, minHeight: 580))
            : AnyView(CustomizeView(store: store).frame(minWidth: 780, minHeight: 560))
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.minSize]
        let w = NSWindow(contentViewController: host)
        w.title = walkthrough ? "Welcome to Halo" : "Customize Halo"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.titlebarAppearsTransparent = walkthrough
        w.toolbarStyle = .unified
        w.isReleasedWhenClosed = false
        w.setContentSize(walkthrough ? NSSize(width: 700, height: 640) : NSSize(width: 940, height: 700))
        w.setFrameAutosaveName(walkthrough ? "HaloWalkthrough" : "HaloCustomize")
        if w.frame.origin == .zero { w.center() }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated {
                window = nil
                UserDefaults.standard.set(true, forKey: "onboarded")
            }
        }
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// From About: close Customize and open the walkthrough.
    static func showWalkthrough(_ store: any CustomizeStore) {
        window?.close()
        window = nil
        show(store, walkthrough: true)
    }
}

enum CustomizePage: String, CaseIterable, Identifiable, Hashable {
    case modules = "Modules", permissions = "Permissions", shortcuts = "Shortcuts", phone = "iPhone", about = "About"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .modules: "square.stack.3d.up.fill"
        case .permissions: "lock.shield.fill"
        case .shortcuts: "command"
        case .phone: "iphone"
        case .about: "info.circle.fill"
        }
    }
    var tint: Color {
        switch self {
        case .modules: .blue
        case .permissions: .green
        case .shortcuts: .purple
        case .phone: .orange
        case .about: .gray
        }
    }

    @MainActor @ViewBuilder
    func view(_ store: any CustomizeStore, walkthrough: Bool) -> some View {
        switch self {
        case .modules: ModulesPage(store: store)
        case .permissions: PermissionsPage(store: store)
        case .shortcuts: ShortcutsPage()
        case .phone: PhonePage(store: store)
        case .about: AboutPage(store: store)
        }
    }
}

struct CustomizeView: View {
    let store: any CustomizeStore
    @State var page: CustomizePage? = .modules

    var body: some View {
        NavigationSplitView {
            List(CustomizePage.allCases, selection: $page) { p in
                Label { Text(p.rawValue) } icon: { SettingsIcon(symbol: p.symbol, tint: p.tint) }.tag(p)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            (page ?? .modules).view(store, walkthrough: false).navigationTitle((page ?? .modules).rawValue)
        }
    }
}

/// The small rounded-square icon System Settings puts beside each sidebar item.
private struct SettingsIcon: View {
    let symbol: String, tint: Color
    var body: some View {
        Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(tint.gradient, in: .rect(cornerRadius: 6, style: .continuous))
    }
}

// MARK: Walkthrough

/// Welcome, modules, permissions, shortcuts, the iPhone (optional), done. Every step can be changed later in Customize.
struct Walkthrough: View {
    let store: any CustomizeStore
    let finish: () -> Void
    @State var step = 0
    private let pages: [CustomizePage] = [.modules, .permissions, .shortcuts, .phone]

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if step == 0 {
                    Hero(title: "Welcome to Halo",
                         text: "Halo turns the notch into a home for music, timers, notes, files and alerts. "
                             + "Hover the notch to peek, click to open. Everything can be changed later: right-click the notch › Customize Halo…") {
                        NotchPreview(tabs: store.order.filter { $0.hasTab && store.isOn($0) }, page: .nowPlaying, scale: 0.9)
                    }
                } else if step <= pages.count {
                    VStack(spacing: 0) {
                        HStack(spacing: MT.Space.s10) {
                            SettingsIcon(symbol: pages[step - 1].symbol, tint: pages[step - 1].tint)
                            Text(stepTitle(pages[step - 1])).font(.title2.bold())
                            Spacer()
                        }
                        .padding(.horizontal, MT.Space.s26).padding(.top, MT.Space.s26 + MT.Space.s12)
                        pages[step - 1].view(store, walkthrough: true)
                    }
                } else {
                    Hero(title: "You're Set",
                         text: "Hover the notch to peek, click it to open, and right-click it for settings. "
                             + "Drop a file near the notch to hold it in the Tray.") {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(Color.mtGood)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if step > 0 { Button("Back") { step -= 1 } }
                Spacer()
                if step > 0 && step <= pages.count {
                    HStack(spacing: 6) {
                        ForEach(1...pages.count, id: \.self) { i in
                            Capsule().fill(i == step ? Color.accentColor : Color.mtRingTrack).frame(width: i == step ? 18 : 6, height: 6)
                        }
                    }
                    .animation(MT.Motion.quick, value: step)
                }
                Spacer()
                if pages.indices.contains(step - 1), pages[step - 1] == .phone {
                    Button("Skip") { step += 1 }
                }
                Button(step > pages.count ? "Done" : step == 0 ? "Get Started" : "Continue") {
                    if step > pages.count { finish() } else { step += 1 }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(MT.Space.s18)
        }
        .background(.background)
    }

    private func stepTitle(_ page: CustomizePage) -> String {
        switch page {
        case .modules: "Choose What Halo Shows"
        case .permissions: "Permissions"
        case .shortcuts: "Getting Around"
        case .phone: "Your iPhone (Optional)"
        case .about: "About"
        }
    }
}

private struct Hero<Art: View>: View {
    let title: String, text: String
    @ViewBuilder let art: () -> Art
    var body: some View {
        VStack(spacing: MT.Space.s18) {
            art()
            Text(title).font(.largeTitle.bold())
            Text(text).font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 480)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MT.Space.s26)
    }
}

// MARK: Drawn previews (shapes and made-up data only)

/// A notch: flat on top, rounded below, black.
private struct NotchShapeArt: Shape {
    var radius: CGFloat
    func path(in rect: CGRect) -> Path {
        UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous).path(in: rect)
    }
}

private struct Bar: View {
    var width: CGFloat, height: CGFloat = 4, bright = false
    var body: some View {
        Capsule().fill(bright ? Color.mtInk : Color.mtInkMuted.opacity(0.6)).frame(width: width, height: height)
    }
}

/// What a tab's page looks like inside the open notch, `w` by `h`.
struct PageArt: View {
    let id: ModuleID
    let w: CGFloat, h: CGFloat

    var body: some View {
        let u = h / 60   // one unit; pages are drawn for 60 pt and scaled
        Group {
            switch id {
            case .nowPlaying:
                HStack(spacing: 8 * u) {
                    RoundedRectangle(cornerRadius: 6 * u, style: .continuous)
                        .fill(LinearGradient(colors: [.pink, .purple, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 44 * u, height: 44 * u)
                    VStack(alignment: .leading, spacing: 4 * u) {
                        Text("Golden Hour").font(.system(size: 9 * u, weight: .semibold)).foregroundStyle(Color.mtInk)
                        Text("Demo Band").font(.system(size: 7 * u)).foregroundStyle(Color.mtInkMuted)
                        ZStack(alignment: .leading) { Bar(width: 70 * u, height: 2.5 * u); Bar(width: 30 * u, height: 2.5 * u, bright: true) }
                        HStack(spacing: 10 * u) {
                            ForEach(["backward.fill", "pause.fill", "forward.fill"], id: \.self) {
                                Image(systemName: $0).font(.system(size: 7 * u)).foregroundStyle(Color.mtInk)
                            }
                        }
                    }
                }
            case .lyrics:
                VStack(spacing: 4 * u) {
                    Text("we were singing in the car").font(.system(size: 7 * u)).foregroundStyle(Color.mtInkMuted)
                    Text("and the night was ours").font(.system(size: 10 * u, weight: .bold)).foregroundStyle(Color.mtInk)
                    Text("lights along the shore").font(.system(size: 7 * u)).foregroundStyle(Color.mtInkMuted)
                }
            case .timer:
                HStack(spacing: 10 * u) {
                    ZStack {
                        Circle().stroke(Color.mtRingTrack, lineWidth: 4 * u)
                        Circle().trim(from: 0, to: 0.65).stroke(Color.mtWarn, style: .init(lineWidth: 4 * u, lineCap: .round)).rotationEffect(.degrees(-90))
                    }
                    .frame(width: 38 * u, height: 38 * u)
                    Text("12:30").font(.system(size: 18 * u, weight: .semibold).monospacedDigit()).foregroundStyle(Color.mtInk)
                }
            case .notes:
                VStack(alignment: .leading, spacing: 5 * u) {
                    Text("Ideas").font(.system(size: 9 * u, weight: .semibold)).foregroundStyle(Color.mtInk)
                    Bar(width: 90 * u); Bar(width: 70 * u); Bar(width: 80 * u)
                }
            case .lights:
                HStack(spacing: 6 * u) {
                    Image(systemName: "light.max").font(.system(size: 8 * u)).foregroundStyle(.black)
                        .frame(width: 18 * u, height: 14 * u).background(Capsule().fill(Color.mtInk))
                    Text("Keyboard").font(.system(size: 7 * u)).foregroundStyle(Color.mtInkMuted)
                    ZStack(alignment: .leading) { Bar(width: 70 * u, height: 4 * u); Bar(width: 48 * u, height: 4 * u, bright: true) }
                }
            case .devices:
                HStack(spacing: 10 * u) {
                    ForEach([("airpodspro", 0.8), ("laptopcomputer", 0.55), ("applewatch", 0.35)], id: \.0) { symbol, value in
                        ZStack {
                            Circle().stroke(Color.mtRingTrack, lineWidth: 3 * u)
                            Circle().trim(from: 0, to: value).stroke(Color.mtGood, style: .init(lineWidth: 3 * u, lineCap: .round)).rotationEffect(.degrees(-90))
                            Image(systemName: symbol).font(.system(size: 9 * u)).foregroundStyle(Color.mtInk)
                        }
                        .frame(width: 28 * u, height: 28 * u)
                    }
                }
            case .tray:
                HStack(spacing: 8 * u) {
                    ForEach(["doc.fill", "photo.fill", "doc.zipper"], id: \.self) {
                        Image(systemName: $0).font(.system(size: 16 * u)).foregroundStyle(Color.mtInk)
                            .frame(width: 28 * u, height: 32 * u)
                            .background(Color.mtFillHover, in: .rect(cornerRadius: 5 * u))
                    }
                }
            case .weather:
                HStack(spacing: 8 * u) {
                    Image(systemName: "sun.max.fill").font(.system(size: 22 * u)).foregroundStyle(Color.mtWarn)
                    VStack(alignment: .leading, spacing: 2 * u) {
                        Text("72°").font(.system(size: 16 * u, weight: .semibold)).foregroundStyle(Color.mtInk)
                        Text("Sunny · H 75 L 61").font(.system(size: 6.5 * u)).foregroundStyle(Color.mtInkMuted)
                    }
                }
            case .controls:
                HStack(spacing: 12 * u) {
                    VStack(spacing: 8 * u) {
                        ZStack(alignment: .leading) { Bar(width: 60 * u, height: 4 * u); Bar(width: 36 * u, height: 4 * u, bright: true) }
                        ZStack(alignment: .leading) { Bar(width: 60 * u, height: 4 * u); Bar(width: 44 * u, height: 4 * u, bright: true) }
                    }
                    VStack(spacing: 5 * u) {
                        ForEach([true, true, false], id: \.self) { on in
                            Capsule().fill(on ? Color.mtGood : Color.mtFillHover).frame(width: 16 * u, height: 9 * u)
                                .overlay(alignment: on ? .trailing : .leading) { Circle().fill(Color.mtInk).frame(width: 7 * u).padding(1 * u) }
                        }
                    }
                }
            default:
                EmptyView()
            }
        }
        .frame(width: w, height: h)
    }
}

/// A module with no tab, as it shows in the closed notch: a pill with something either side of the cutout.
struct PillArt: View {
    let id: ModuleID
    var scale: CGFloat = 1

    var body: some View {
        let s = scale
        HStack(spacing: 0) {
            leading.font(.system(size: 9 * s, weight: .medium)).foregroundStyle(Color.mtInk)
            Spacer(minLength: 60 * s)   // the cutout
            trailing.font(.system(size: 9 * s, weight: .medium)).foregroundStyle(Color.mtInk)
        }
        .padding(.horizontal, 10 * s)
        .frame(width: 190 * s, height: 22 * s)
        .background(NotchShapeArt(radius: 9 * s).fill(.black))
    }

    @ViewBuilder private var leading: some View {
        switch id {
        case .link: Label("iPhone", systemImage: "iphone")
        case .hud: Image(systemName: "speaker.wave.2.fill")
        case .awake: Image(systemName: "cup.and.saucer.fill")
        case .agents: Label("Claude", systemImage: "sparkles").foregroundStyle(Color.mtClaude)
        case .updates: Image(systemName: "arrow.down.circle.fill")
        default: Image(systemName: id.symbol)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch id {
        case .link: Text("123 456").monospacedDigit()
        case .hud: ZStack(alignment: .leading) { Bar(width: 34 * scale, height: 3 * scale); Bar(width: 22 * scale, height: 3 * scale, bright: true) }
        case .awake: Text("1:00")
        case .agents: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.mtGood)
        case .updates: Text("3")
        default: EmptyView()
        }
    }
}

/// The lock screen widgets: a clock, the status line, a small Now Playing card.
private struct LockArt: View {
    var scale: CGFloat = 1
    var body: some View {
        let s = scale
        VStack(spacing: 4 * s) {
            Text("9:41").font(.system(size: 20 * s, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            HStack(spacing: 6 * s) {
                Label("96%", systemImage: "laptopcomputer"); Label("72°", systemImage: "sun.max"); Label("12:30", systemImage: "timer")
            }
            .font(.system(size: 6 * s, weight: .medium)).foregroundStyle(.white.opacity(0.9))
            RoundedRectangle(cornerRadius: 5 * s).fill(.white.opacity(0.18)).frame(width: 80 * s, height: 16 * s)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2 * s).fill(LinearGradient(colors: [.pink, .indigo], startPoint: .top, endPoint: .bottom))
                        .frame(width: 11 * s, height: 11 * s).padding(.leading, 3 * s)
                }
        }
        .frame(width: 150 * s, height: 70 * s)
        .background(LinearGradient(colors: [.indigo, .purple, .orange.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 8 * s, style: .continuous))
    }
}

/// What one module looks like, for its card.
struct ModuleArt: View {
    let id: ModuleID
    var body: some View {
        Group {
            if id == .lockScreen {
                LockArt(scale: 0.85)
            } else if id.hasTab {
                PageArt(id: id, w: 170, h: 52)
                    .padding(.top, 8)
                    .frame(width: 190, height: 66)
                    .background(NotchShapeArt(radius: 14).fill(.black))
            } else {
                PillArt(id: id, scale: 1.1)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

/// The open notch hanging from a drawn menu bar: these tabs, either side of the cutout, and one page.
struct NotchPreview: View {
    let tabs: [ModuleID]
    var page: ModuleID?
    var scale: CGFloat = 1

    var body: some View {
        let s = scale
        let split = (tabs.count + 1) / 2
        let shown = page.flatMap { tabs.contains($0) ? $0 : nil } ?? tabs.first
        ZStack(alignment: .top) {
            LinearGradient(colors: [.blue.opacity(0.55), .purple.opacity(0.5), .orange.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Rectangle().fill(.white.opacity(0.35)).frame(height: 14 * s)   // the menu bar
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    tabRow(Array(tabs.prefix(split)), selected: shown).frame(width: 150 * s)
                    Color.clear.frame(width: 90 * s)   // the camera cutout
                    tabRow(Array(tabs.dropFirst(split)), selected: shown).frame(width: 150 * s)
                }
                .frame(height: 26 * s)
                if let shown {
                    PageArt(id: shown, w: 300 * s, h: 74 * s).padding(.top, 8 * s)
                } else {
                    Text("No Tabs").font(.system(size: 10 * s)).foregroundStyle(Color.mtInkMuted).frame(height: 82 * s)
                }
            }
            .padding(.bottom, 12 * s)
            .frame(width: 400 * s)
            .background(NotchShapeArt(radius: 22 * s).fill(.black))
            .shadow(color: .black.opacity(0.3), radius: 10 * s, y: 4 * s)
            .environment(\.colorScheme, .dark)
        }
        .frame(width: 520 * s, height: 160 * s)
        .clipShape(.rect(cornerRadius: 12 * s, style: .continuous))
        .animation(MT.Motion.panel, value: tabs)
    }

    private func tabRow(_ ids: [ModuleID], selected: ModuleID?) -> some View {
        HStack(spacing: 4 * scale) {
            ForEach(ids) { id in
                Image(systemName: id.symbol).font(.system(size: 10 * scale))
                    .foregroundStyle(id == selected ? Color.mtInk : Color.mtInkMuted)
                    .frame(width: 18 * scale, height: 18 * scale)
                    .background(Circle().fill(id == selected ? Color.mtFillHover : .clear))
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }
}

// MARK: Modules page

struct ModulesPage: View {
    let store: any CustomizeStore
    @State private var dragging: ModuleID?

    private let columns = [GridItem(.adaptive(minimum: 230, maximum: 340), spacing: MT.Space.s12, alignment: .top)]

    var body: some View {
        let _ = store.revision
        let tabs = store.order.filter(\.hasTab)
        let shown = tabs.filter { store.isOn($0) }
        let hidden = tabs.filter { !store.isOn($0) }
        let background = store.order.filter { !$0.hasTab }
        ScrollView {
            VStack(alignment: .leading, spacing: MT.Space.s18) {
                VStack(spacing: MT.Space.s10) {
                    NotchPreview(tabs: shown, page: shown.first)
                    Text("Drag cards to reorder the tabs. Changes show in the notch right away.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(MT.Space.s18)
                .background(Color.mtFillInset, in: .rect(cornerRadius: MT.Radius.panel))

                section("Tabs in the Notch", count: shown.count) {
                    LazyVGrid(columns: columns, spacing: MT.Space.s12) {
                        ForEach(shown) { id in
                            ModuleCard(store: store, id: id, dimmed: dragging == id)
                                .draggable(id.rawValue) { ModuleArt(id: id).onAppear { dragging = id } }
                                .dropDestination(for: String.self) { items, _ in
                                    defer { dragging = nil }
                                    guard let name = items.first, let moved = ModuleID(rawValue: name), moved != id, moved.hasTab else { return false }
                                    var list = store.order.filter { $0 != moved }
                                    list.insert(moved, at: list.firstIndex(of: id) ?? list.endIndex)
                                    store.setOrder(list)
                                    return true
                                }
                        }
                    }
                    if shown.isEmpty {
                        Text("No tabs: the notch only shows what's happening. Turn one on below.").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(MT.Space.s26)
                            .background(Color.mtFillInset, in: .rect(cornerRadius: MT.Radius.card))
                    }
                }

                if !hidden.isEmpty {
                    section("Tabs Turned Off", count: hidden.count) {
                        LazyVGrid(columns: columns, spacing: MT.Space.s12) {
                            ForEach(hidden) { ModuleCard(store: store, id: $0, dimmed: false) }
                        }
                    }
                }

                section("In the Background", count: background.filter { store.isOn($0) }.count) {
                    LazyVGrid(columns: columns, spacing: MT.Space.s12) {
                        ForEach(background) { ModuleCard(store: store, id: $0, dimmed: false) }
                    }
                }

                HStack {
                    Spacer()
                    Button("Reset Tab Order") { store.setOrder(ModuleID.allCases) }
                }
            }
            .padding(MT.Space.s26)
        }
    }

    private func section(_ title: String, count: Int, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: MT.Space.s10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.title3.bold())
                Text("\(count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            content()
        }
    }
}

private struct ModuleCard: View {
    let store: any CustomizeStore
    let id: ModuleID
    let dimmed: Bool
    @State private var hovered = false
    @State private var tick = 0

    var body: some View {
        let _ = (store.revision, tick)
        let on = store.isOn(id)
        let options = on ? store.options(id) : []
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Rectangle().fill(Color.mtFillInset)
                ModuleArt(id: id).saturation(on ? 1 : 0.3).opacity(on ? 1 : 0.6)
            }
            .frame(height: 92)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label(id.name, systemImage: id.symbol).font(.headline)
                    Spacer()
                    Toggle(id.name, isOn: Binding(get: { on }, set: { store.setOn(id, $0); tick += 1 }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
                Text(id.detail).font(.callout).foregroundStyle(.secondary).lineLimit(3, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
                if !options.isEmpty {
                    Divider().padding(.vertical, 4)
                    OptionsList(items: options) { tick += 1 }
                }
            }
            .padding(MT.Space.s12)
        }
        .background(Color.mtSurface)
        .clipShape(.rect(cornerRadius: MT.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: MT.Radius.card, style: .continuous)
            .stroke(hovered ? Color.accentColor.opacity(0.6) : Color.mtHairline, lineWidth: hovered ? 1.5 : 1))
        .shadow(color: .black.opacity(hovered ? 0.1 : 0.04), radius: hovered ? 8 : 3, y: 2)
        .opacity(dimmed ? 0.4 : 1)
        .animation(MT.Motion.quick, value: hovered)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
    }
}

/// A module's menu items as small controls: switches, pop-up menus, buttons.
private struct OptionsList: View {
    let items: [NSMenuItem]
    let changed: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                if item.isSeparatorItem {
                    EmptyView()
                } else if let submenu = item.submenu {
                    Menu(item.title) {
                        ForEach(Array(submenu.items.enumerated()), id: \.offset) { _, sub in
                            if sub.isSeparatorItem { Divider() }
                            else if !sub.isEnabled { Text(sub.title) }
                            else { Button(sub.title) { run(sub) } }
                        }
                    }
                    .fixedSize()
                } else if !item.isEnabled {
                    Text(item.title).font(.callout).foregroundStyle(.secondary)
                } else if (item as? MenuAction)?.isToggle == true {
                    Toggle(item.title, isOn: Binding(get: { item.state == .on }, set: { _ in run(item) }))
                        .toggleStyle(.checkbox)
                } else {
                    Button(item.title) { run(item) }.controlSize(.small)
                }
            }
        }
    }

    private func run(_ item: NSMenuItem) {
        (item as? MenuAction)?.runAction()
        changed()
    }
}

// MARK: Permissions

/// Rows a module from the private folder (see Package.swift) adds to Customize; set them in `privateModules()`.
/// `permissions`: on the Permissions page while `module` is on. `automation`: an Automation section on the Shortcuts
/// page, one row per distributed notification name another app can post.
@MainActor
enum CustomizeExtras {
    struct Permission {
        let module: ModuleID, title: String, symbol: String, tint: Color, text: String
        let granted: () -> Bool, request: () -> Void
    }
    static var permissions: [Permission] = []
    static var automation: [(title: String, notification: String, text: String)] = []
}

private struct PermissionsPage: View {
    let store: any CustomizeStore

    var body: some View {
        // Re-read every second while shown, so a grant made in System Settings appears without reopening.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Form {
                Section {
                    PermissionRow(title: "Accessibility", symbol: "accessibility", tint: .blue,
                                  text: "The volume and brightness keys show Halo's HUD. Only those keys are read, never typing.",
                                  granted: AXIsProcessTrusted()) {
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                    }
                    PermissionRow(title: "Location", symbol: "location.fill", tint: .blue,
                                  text: "Local weather. Or skip it and set a city: defaults write app.newitools.Halo weatherCity \"Your City\".",
                                  granted: [.authorizedAlways, .authorized].contains(CLLocationManager().authorizationStatus)) {
                        openPrivacy("Privacy_LocationServices")
                    }
                    PermissionRow(title: "Full Disk Access", symbol: "externaldrive.fill", tint: .gray,
                                  text: "Shows your Focus mode beside the timer. Halo reads only the Focus files.",
                                  granted: FocusMonitor.read() != .unknown) {
                        openPrivacy("Privacy_AllFiles")
                    }
                    ForEach(CustomizeExtras.permissions.filter { store.isOn($0.module) }, id: \.title) { p in
                        PermissionRow(title: p.title, symbol: p.symbol, tint: p.tint, text: p.text, granted: p.granted(), request: p.request)
                    }
                } footer: {
                    Text("Halo works without these, with less. macOS asks for the rest the first time they're needed: "
                         + "Automation (shuffle and repeat in Music and Spotify), Local Network (the iPhone), "
                         + "and System Audio Recording (per-app volume).")
                }
            }
            .formStyle(.grouped)
        }
    }

    private func openPrivacy(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

private struct PermissionRow: View {
    let title: String, symbol: String, tint: Color, text: String, granted: Bool
    let request: () -> Void
    var body: some View {
        LabeledContent {
            if granted {
                Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(Color.mtGood)
            } else {
                Button("Allow…", action: request)
            }
        } label: {
            Label { Text(title); Text(text) } icon: { SettingsIcon(symbol: symbol, tint: tint) }
        }
    }
}

// MARK: Shortcuts, iPhone, About

private struct ShortcutsPage: View {
    private let rows: [(String, String, String)] = [
        ("cursorarrow.motionlines", "Hover the Notch", "Peek at what's playing or running; stay a moment to open it."),
        ("cursorarrow.click", "Click the Notch", "Open it on the last tab, or on whatever is happening."),
        ("cursorarrow.click.2", "Right-Click the Notch", "Settings, Customize Halo, pairing and Quit."),
        ("hand.draw", "Swipe Sideways on the Notch", "Two fingers: next or previous track."),
        ("tray.and.arrow.down", "Drag a File Near the Notch", "Drop it to hold it in the Tray."),
        ("note.text", "Control-Option-Command-N", "Open Notes from anywhere. Escape puts it away."),
        ("eye.slash", "Control-Shift-L", "Hide Halo, or bring it back."),
        ("speaker.wave.2", "Volume and Brightness Keys", "Halo's HUD, once Accessibility is allowed."),
    ]

    var body: some View {
        Form {
            Section {
                ForEach(rows, id: \.1) { symbol, title, text in
                    Label { Text(title); Text(text) } icon: { SettingsIcon(symbol: symbol, tint: .purple) }
                }
            }
            if !CustomizeExtras.automation.isEmpty {
                Section {
                    ForEach(CustomizeExtras.automation, id: \.notification) { row in
                        LabeledContent { Text(row.notification).textSelection(.enabled) } label: { Text(row.title); Text(row.text) }
                    }
                } header: {
                    Text("Automation")
                } footer: {
                    Text("Post these distributed notifications from Hammerspoon, a script or another app.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct PhonePage: View {
    let store: any CustomizeStore
    @State private var asked = false

    var body: some View {
        let _ = store.revision
        Form {
            Section {
                LabeledContent {
                    Toggle("iPhone", isOn: Binding(get: { store.isOn(.link) }, set: { store.setOn(.link, $0) })).toggleStyle(.switch).labelsHidden()
                } label: {
                    Label { Text("iPhone Link"); Text("Send photos, files, links and the clipboard both ways; control music and start timers from the phone.") }
                        icon: { SettingsIcon(symbol: "iphone", tint: .orange) }
                }
                LabeledContent {
                    Button(asked ? "Pairing Open" : "Pair iPhone…") { store.pairPhone(); asked = true }
                        .disabled(!store.isOn(.link) || asked)
                } label: {
                    Text("Pair a Phone")
                    Text("Opens pairing for 2 minutes; type the code from the notch into the Halo iPhone app. Same Wi-Fi.")
                }
            } footer: {
                Text("The iPhone app is built from the Phone folder in Halo's repository. Everything travels encrypted on your own network; nothing goes through a server.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct AboutPage: View {
    let store: any CustomizeStore
    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development")
                LabeledContent("Made By", value: "newi tools")
            }
            AppUpdateSettings(showsVersion: false)
            Section {
                Button("Show the Welcome Again") { CustomizeWindow.showWalkthrough(store) }
                Link("Website", destination: URL(string: "https://newitools.app/halo/")!)
                Link("Privacy", destination: URL(string: "https://newitools.app/halo/privacy/")!)
                Link("Source Code", destination: URL(string: "https://github.com/andrewneuwirth/halo")!)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Preview

/// `Halo --customize-preview DIR`: renders the walkthrough and Customize pages to PNGs offscreen, light and dark,
/// with made-up data. No window is shown; the real notch and settings are untouched.
@MainActor
enum CustomizePreview {
    @Observable final class Store: CustomizeStore {
        var order: [ModuleID] = ModuleID.allCases
        var off: Set<ModuleID> = [.updates, .agents, .weather]
        var revision = 0
        func isOn(_ id: ModuleID) -> Bool { !off.contains(id) }
        func setOn(_ id: ModuleID, _ on: Bool) { if on { off.remove(id) } else { off.insert(id) }; revision += 1 }
        func setOrder(_ ids: [ModuleID]) { order = ids; revision += 1 }
        func options(_ id: ModuleID) -> [NSMenuItem] {
            guard isOn(id) else { return [] }
            switch id {
            case .lyrics: return [MenuAction("Lyrics Under The Notch", on: true) {}]
            case .awake: return [MenuAction("Closed Lid", on: false) {}]
            case .hud: return [MenuAction("Pick Color") {}]
            default: return []
            }
        }
        func pairPhone() {}
    }

    static func run(into folder: String) {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let store = Store()
        let size = NSSize(width: 940, height: 700), welcome = NSSize(width: 700, height: 640)
        var shots: [(String, AnyView, NSSize)] = []
        for step in 0...5 {
            shots.append(("walkthrough-\(step)", AnyView(Walkthrough(store: store, finish: {}, step: step)), welcome))
        }
        for page in CustomizePage.allCases {
            shots.append(("customize-\(page.rawValue.lowercased())", AnyView(CustomizeView(store: store, page: page)), size))
        }
        shots.append(("closed-lid-guide", AnyView(ClosedLidGuideView(user: "you", tryAgain: {})), NSSize(width: 620, height: 900)))
        // The module cards alone, tall enough to see them all.
        shots.append(("modules-full", AnyView(ModulesPage(store: store).background(.background)), NSSize(width: 760, height: 2300)))
        // NavigationSplitView and Form need a real window to lay out; it is never ordered on screen.
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for (name, view, size) in shots {
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                      styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
                host.sizingOptions = []   // the picture is the window's size, not the content's ideal size
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))   // let the split view and grids settle
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
                host.cacheDisplay(in: host.bounds, to: rep)
                let suffix = appearance == .darkAqua ? "-dark" : "-light"
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + suffix + ".png"))
            }
        }
        print("wrote \(shots.count * 2) pictures to \(folder)")
    }
}
