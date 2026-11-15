import SwiftUI
import AppKit
import UserNotifications
import MacToolsKit

/// Updates for every app and command-line tool, in its own window (not the notch): Homebrew, npm globals,
/// Sparkle apps and the App Store. Checks once a day, notifies when something is new, and can install on its own,
/// skipping apps that are open. The finding, checks and rollback are in `UpdateEngine.swift`.
@MainActor @Observable
final class UpdatesModule: HaloModule, MenuContributor {
    let id = ModuleID.updates
    let title = "Updates"
    let symbol = "arrow.down.circle"
    let showsTab = false

    enum RowState: Equatable { case idle, working, done(String), failed(String) }

    private(set) var items: [UpdateItem] = []
    private(set) var problems: [String] = []
    private(set) var checking = false
    private(set) var installing = false
    private(set) var rows: [String: RowState] = [:]
    var selected: Set<String> = []
    private(set) var lastChecked = UserDefaults.standard.object(forKey: "updates.lastChecked") as? Date
    private(set) var autoInstall = UserDefaults.standard.bool(forKey: "updates.autoInstall")

    @ObservationIgnored private var daily: Task<Void, Never>?
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private let notifier = UpdateNotifier()

    init() {}

    func start(_ halo: HaloContext) {
        notifier.open = { [weak self] in self?.openWindow() }
        // Wakes hourly and checks when the last check is a day old, so a Mac asleep at the hour still checks.
        daily = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))     // let launch settle first
            while !Task.isCancelled {
                if let self, self.lastChecked.map({ Date().timeIntervalSince($0) > 86_400 }) ?? true {
                    await self.check(scheduled: true)
                }
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    func stop() { daily?.cancel() }

    func expanded() -> AnyView { AnyView(EmptyView()) }      // never opened in the notch

    func menuItems() -> [NSMenuItem] {
        [MenuAction(items.isEmpty ? "Updates" : "Updates (\(items.count))") { [weak self] in self?.openWindow() },
         MenuAction("Install Updates Automatically", on: autoInstall) { [weak self] in self?.setAutoInstall(!(self?.autoInstall ?? false)) }]
    }

    func setAutoInstall(_ on: Bool) {
        autoInstall = on
        UserDefaults.standard.set(on, forKey: "updates.autoInstall")
    }

    func selfCheck() { Version.selfCheck() }

    // MARK: Work

    func check(scheduled: Bool = false) async {
        guard !checking, !installing else { return }
        checking = true
        let before = Set(items.map(\.id))
        let found = await UpdateEngine.findAll()
        items = found.items
        problems = found.problems
        rows = rows.filter { id, state in found.items.contains { $0.id == id } && state != .idle }
        selected = Set(items.filter { $0.source != .appStore }.map(\.id))
        lastChecked = Date()
        UserDefaults.standard.set(lastChecked, forKey: "updates.lastChecked")
        checking = false

        let fresh = items.filter { !before.contains($0.id) }
        guard scheduled, !fresh.isEmpty else { return }
        if autoInstall {
            await install(items.filter { $0.source != .appStore && !UpdateEngine.isRunning($0) }.map(\.id))
            let left = items.count
            if left > 0 { notifier.post(left, installed: false) }
        } else if window?.isVisible != true {
            notifier.post(items.count, installed: false)
        }
    }

    /// One at a time: Homebrew and npm each hold a lock, and a failure stays on its own row.
    func install(_ ids: [String]) async {
        guard !installing else { return }
        installing = true
        for id in ids {
            guard let item = items.first(where: { $0.id == id }) else { continue }
            rows[id] = .working
            do {
                let note = try await UpdateEngine.install(item)
                rows[id] = .done(note)
                if item.source != .appStore {
                    items.removeAll { $0.id == id }
                    selected.remove(id)
                }
            } catch {
                rows[id] = .failed(error.localizedDescription)
                HaloLog.write("Updates", "\(item.name) \(item.installed) -> \(item.available) failed: \(error.localizedDescription)")
            }
        }
        installing = false
    }

    // MARK: Window

    func openWindow() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "Updates"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden      // the page has its own heading
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 520, height: 380)
            window.contentView = NSHostingView(rootView: UpdatesView(model: self))
            window.center()
            window.setFrameAutosaveName("HaloUpdates")
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        if lastChecked.map({ Date().timeIntervalSince($0) > 3600 }) ?? true || items.isEmpty && !checking {
            Task { await check() }
        }
    }
}

/// System notifications for the daily check; a click opens the window.
final class UpdateNotifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    @MainActor var open: (() -> Void)?

    /// Only inside the app bundle: `swift run` has no bundle id and UserNotifications traps without one.
    private var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : .current() }

    @MainActor func post(_ count: Int, installed: Bool) {
        guard let center else { return }
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = count == 1 ? "1 Update Available" : "\(count) Updates Available"
            content.body = "Open Updates to review and install."
            center.add(UNNotificationRequest(identifier: "halo.updates", content: content, trigger: nil))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { open?() }
    }
}

// MARK: Views

struct UpdatesView: View {
    let model: UpdatesModule

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Color.mtHairline)
            if model.items.isEmpty && model.rows.isEmpty {
                if model.checking {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HaloEmptyState("checkmark.circle", "Everything Is Up to Date",
                                   detail: model.lastChecked.map { "Checked \($0.formatted(.relative(presentation: .named)))" },
                                   actionTitle: "Check Now") { Task { await model.check() } }
                }
            } else {
                list
            }
            if !model.problems.isEmpty {
                Text(model.problems.joined(separator: " · "))
                    .font(HaloType.caption).foregroundStyle(Color.mtWarn).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, MT.Space.s18).padding(.vertical, MT.Space.s8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.mtGround)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: MT.Space.s12) {
            VStack(alignment: .leading, spacing: MT.Space.s4) {
                Text("Updates").font(HaloType.lockTitle).foregroundStyle(Color.mtInk)
                Text(subtitle).font(HaloType.caption).foregroundStyle(Color.mtInkMuted).lineLimit(1)
            }
            Spacer(minLength: MT.Space.s12)
            Toggle("Install Automatically", isOn: Binding(get: { model.autoInstall }, set: { model.setAutoInstall($0) }))
                .toggleStyle(.switch).controlSize(.mini).font(HaloType.caption).foregroundStyle(Color.mtInkMuted)
                .help("Installs new updates after the daily check, skipping apps that are open")
            Button { Task { await model.check() } } label: {
                if model.checking { ProgressView().controlSize(.small) } else { Text("Check Now") }
            }
            .disabled(model.checking || model.installing)
            Button("Update \(installable.count == model.items.filter { $0.source != .appStore }.count ? "All" : "Selected")") {
                Task { await model.install(installable.map(\.id)) }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(installable.isEmpty || model.installing || model.checking)
        }
        .padding(.horizontal, MT.Space.s18)
        .padding(.top, MT.Space.s26)     // clears the traffic lights
        .padding(.bottom, MT.Space.s12)
    }

    private var installable: [UpdateItem] {
        model.items.filter { model.selected.contains($0.id) && $0.source != .appStore }
    }

    private var subtitle: String {
        if model.checking { return "Checking Homebrew, npm and your apps…" }
        if model.installing { return "Installing…" }
        let count = model.items.count == 1 ? "1 update" : "\(model.items.count) updates"
        return model.lastChecked.map { "\(count) · Checked \($0.formatted(.relative(presentation: .named)))" } ?? count
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MT.Space.s18) {
                ForEach(groups, id: \.title) { group in
                    VStack(alignment: .leading, spacing: MT.Space.s6) {
                        Text(group.title).font(HaloType.label).textCase(.uppercase).tracking(HaloType.labelTracking)
                            .foregroundStyle(Color.mtInkMuted).padding(.leading, MT.Space.s4)
                        VStack(spacing: 0) {
                            ForEach(group.items) { item in
                                UpdateRow(model: model, item: item)
                                if item.id != group.items.last?.id { Divider().overlay(Color.mtHairline).padding(.leading, 52) }
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: MT.Radius.card).fill(Color.mtSurface))
                    }
                }
                finished
            }
            .padding(MT.Space.s18)
        }
    }

    private var groups: [(title: String, items: [UpdateItem])] {
        let order: [(String, [UpdateSource])] = [("Apps", [.sparkle, .cask, .appStore]), ("Homebrew", [.formula]), ("npm", [.npm])]
        return order.compactMap { title, sources in
            let items = model.items.filter { sources.contains($0.source) }
            return items.isEmpty ? nil : (title, items)
        }
    }

    /// Rows that finished or failed and so left the list, kept until the next check.
    @ViewBuilder private var finished: some View {
        let done = model.rows.filter { id, _ in !model.items.contains { $0.id == id } }.sorted { $0.key < $1.key }
        if !done.isEmpty {
            VStack(alignment: .leading, spacing: MT.Space.s4) {
                ForEach(done, id: \.key) { id, state in
                    if case .done(let note) = state {
                        Label("\(id.split(separator: ":", maxSplits: 1).last ?? "") · \(note)", systemImage: "checkmark.circle.fill")
                            .font(HaloType.caption).foregroundStyle(Color.mtGood).lineLimit(1)
                    }
                }
            }
            .padding(.leading, MT.Space.s4)
        }
    }
}

private struct UpdateRow: View {
    let model: UpdatesModule
    let item: UpdateItem

    var body: some View {
        HStack(spacing: MT.Space.s12) {
            Toggle("", isOn: Binding(get: { model.selected.contains(item.id) }, set: { on in
                if on { model.selected.insert(item.id) } else { model.selected.remove(item.id) }
            }))
            .labelsHidden().toggleStyle(.checkbox)
            .disabled(item.source == .appStore || model.installing)
            .accessibilityLabel("Update \(item.name)")
            icon.frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: MT.Space.s4 / 2) {
                HStack(spacing: MT.Space.s6) {
                    Text(item.name).font(HaloType.title).foregroundStyle(Color.mtInk).lineLimit(1)
                    Text(item.source.label).font(HaloType.micro).foregroundStyle(Color.mtInkMuted)
                        .padding(.horizontal, MT.Space.s6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.mtFillInset))
                }
                Text("\(item.installed)  →  \(item.available)").font(HaloType.body).monospacedDigit()
                    .foregroundStyle(Color.mtInkMuted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: MT.Space.s8)
            trailing
        }
        .padding(.horizontal, MT.Space.s12)
        .padding(.vertical, MT.Space.s8)
    }

    @ViewBuilder private var icon: some View {
        if let app = item.app, FileManager.default.fileExists(atPath: app.path) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable()
        } else {
            Image(systemName: item.source == .npm ? "shippingbox" : "terminal")
                .font(HaloType.glyphRegular).foregroundStyle(Color.mtInkMuted)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch model.rows[item.id] ?? .idle {
        case .working:
            ProgressView().controlSize(.small)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(HaloType.caption).foregroundStyle(Color.mtBad).lineLimit(2).frame(maxWidth: 260, alignment: .trailing)
                .help(message)
        case .done(let note) where item.source == .appStore:
            Text(note).font(HaloType.caption).foregroundStyle(Color.mtInkMuted)
        default:
            if item.source == .appStore {
                HaloChip("Open App Store") { Task { await model.install([item.id]) } }
            } else if UpdateEngine.isRunning(item) {
                Text("Quit to Update").font(HaloType.caption).foregroundStyle(Color.mtInkMuted)
            }
        }
    }
}
