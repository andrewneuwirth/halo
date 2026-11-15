import SwiftUI
import AppKit
import MacToolsKit

/// One Claude Code or Codex alert, as `~/.agent-notify/notify.sh` hands it over.
struct AgentAlert: Equatable, Identifiable {
    let id = UUID()
    var kind = "generic"            // claude, codex, generic
    var state = "done"              // done, waiting, failed
    var project = "Agent"
    var detail = ""                 // already cleaned of markup
    var elapsed = ""                // "4m 12s", as notify.sh measured it; static text
    var sound = "Glass"             // an NSSound name, or "none"
    var meta: [String] = []         // chips: "14 tools · bash", "3 files"
    var onClick = ""                // AppleScript that focuses the terminal tab that fired it
    var session = ""                // Claude Code session id; empty for Codex
    var duration = HaloMotion.alertHold
    /// When it leaves on its own; nil: a waiting alert, which stays until clicked or the session goes on.
    var until: Date?
}

/// The hand-off from notify.sh: one JSON file per event in `~/Library/Application Support/Halo/agent-inbox/`.
/// Halo watches the folder (a kernel event, nothing polls). Whoever removes a file owns it: notify.sh takes
/// back any file still there after 3 s and shows its old banner instead, so an alert is never lost or doubled.
enum AgentInbox {
    static let folder = HaloPaths.support.appending(path: "agent-inbox")
    /// Older files are leftovers (notify.sh died before taking one back): dropped, not shown late.
    static let maxAge: TimeInterval = 60

    enum Event: Equatable {
        case show(AgentAlert)
        case clear(session: String)     // the session went on (a new prompt): its alerts are stale
    }

    private struct Payload: Decodable {
        var kind, state, project, detail, elapsed, sound, onClick, session, clear: String?
        var meta: [String]?
        var duration: Double?
    }

    nonisolated static func event(from data: Data) -> Event? {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        if let session = payload.clear { return session.isEmpty ? nil : .clear(session: session) }
        var alert = AgentAlert()
        alert.kind = payload.kind ?? alert.kind
        alert.state = payload.state ?? alert.state
        if let project = payload.project, !project.isEmpty { alert.project = project }
        alert.detail = String(clean(payload.detail ?? "").prefix(500))
        if alert.detail.isEmpty { alert.detail = alert.state == "waiting" ? "Waiting for you." : "Finished responding." }
        alert.elapsed = payload.elapsed ?? ""
        alert.sound = payload.sound ?? alert.sound
        alert.meta = (payload.meta ?? []).map(clean).filter { !$0.isEmpty }
        alert.onClick = payload.onClick ?? ""
        alert.session = payload.session ?? ""
        alert.duration = max(payload.duration ?? alert.duration, 1)
        return .show(alert)
    }

    /// Plain text from a reply: no directive fences (`:::writing{…}`, `:::`), markdown, code fences or HTML tags,
    /// whitespace collapsed. Kept in step with `clean()` in AgentNotify's summarize.py.
    nonisolated static func clean(_ text: String) -> String {
        let rules: [(String, String)] = [
            (#"(?m)^[ \t]*```[^\n]*$"#, ""),                                          // code fence lines
            (#"(?<!\S):{2,}[A-Za-z][\w-]*(\[[^\]\n]*\])?(\{[^}\n]*\})?"#, ""),          // :::name[…]{…} directives
            (#"(?<!\S):{3,}(?!\S)"#, ""),                                             // bare ::: closers
            (#"</?[A-Za-z][^>\n]*>"#, ""),                                            // HTML tags
            (#"!?\[([^\]\n]*)\]\([^)\n]*\)"#, "$1"),                                  // links and images keep their text
            (#"(?m)^[ \t]*#{1,6}[ \t]+"#, ""),                                        // headings
            (#"(?m)^[ \t]*>[ \t]?"#, ""),                                             // quotes
            (#"(?m)^[ \t]*(?:-{3,}|\*{3,}|_{3,})[ \t]*$"#, ""),                        // rules
            (#"(?m)^[ \t]*\|?[ \t]*:?-{3,}:?[ \t]*(\|[ \t]*:?-{3,}:?[ \t]*)*\|?[ \t]*$"#, ""),   // table separators
            (#"(?m)^[ \t]*(?:[-*+]|\d+[.)])[ \t]+"#, ""),                             // list markers
            (#"(\*\*|__|~~)(.+?)\1"#, "$2"),                                          // bold, strikethrough
            (#"(?<![\w*])\*(?=\S)([^*\n]+?)(?<=\S)\*(?![\w*])"#, "$1"),               // *italic* (never 2 * 3)
            ("`", ""),                                                               // inline code
            (#"[ \t]*\|[ \t]*"#, " "),                                                // table cells
            (#"\s+"#, " "),
        ]
        var text = text
        for (pattern, template) in rules {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func selfCheck() {
        let cases: [(String, String)] = [
            (":::writing{variant=\"standard\" id=\"39062\"}\nDear team,\nall done.\n:::", "Dear team, all done."),
            ("## Done\n- **Fixed** the `parser`\n- See [the docs](https://example.com)", "Done Fixed the parser See the docs"),
            ("```swift\nlet x = 1\n```\nShipped.", "let x = 1 Shipped."),
            ("<b>Bold</b> and<br/> text", "Bold and text"),
            ("Use std::vector when a < b > c", "Use std::vector when a < b > c"),
            ("snake_case_name stays, *this* goes, 2 * 3 * 4 stays", "snake_case_name stays, this goes, 2 * 3 * 4 stays"),
            ("| File | Lines |\n|---|---:|\n| a.swift | 12 |", "File Lines a.swift 12"),
            ("1. First\n2) Second\n> quoted\n---\n~~old~~ new", "First Second quoted old new"),
            ("  lots   of\n\n\tspace ", "lots of space"),
            ("::note[Heads up]{kind=\"tip\"} Ready.", "Ready."),
        ]
        for (raw, want) in cases {
            precondition(clean(raw) == want, "clean(\(raw.debugDescription)) = \(clean(raw).debugDescription), want \(want.debugDescription)")
        }
        let full = #"{"kind":"claude","state":"waiting","project":"Halo","detail":"**Need** a yes","elapsed":"","sound":"Funk","meta":["2 tools · bash",""],"onClick":"","session":"abc","duration":5}"#
        guard case .show(let alert)? = event(from: Data(full.utf8)) else { preconditionFailure("an alert parses") }
        precondition(alert.kind == "claude" && alert.state == "waiting" && alert.detail == "Need a yes" && alert.meta == ["2 tools · bash"])
        precondition(alert.session == "abc" && alert.duration == 5 && alert.sound == "Funk")
        guard case .show(let bare)? = event(from: Data("{}".utf8)) else { preconditionFailure("an empty payload still shows") }
        precondition(bare.project == "Agent" && bare.detail == "Finished responding." && bare.duration == HaloMotion.alertHold)
        precondition(event(from: Data(#"{"clear":"abc"}"#.utf8)) == .clear(session: "abc"))
        precondition(event(from: Data(#"{"clear":""}"#.utf8)) == nil && event(from: Data("not json".utf8)) == nil)
    }
}

/// Claude Code and Codex alerts, dropped from the notch instead of AgentNotify's separate banner window.
/// Urgent while any alert is up, so it holds the pill (over fullscreen too, `NotchLogic.rest`); hovering opens the list.
@MainActor @Observable
final class AgentsModule: HaloModule, MenuContributor, NotchAlert {
    let id = ModuleID.agents
    let title = "Agents"
    let symbol = "sparkles"
    let priority = 80
    let showsTab = false

    /// Newest first.
    private(set) var alerts: [AgentAlert] = []
    /// UserDefaults `agentAlerts`, default on. Off: Halo stops reading the inbox, so notify.sh shows its old banner.
    private(set) var enabled = UserDefaults.standard.object(forKey: "agentAlerts") as? Bool ?? true

    @ObservationIgnored private var halo: HaloContext?
    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var expiry: Task<Void, Never>?
    private static let keep = 20

    init() {}

    var signal: HaloSignal { alerts.isEmpty ? .none : .urgent }

    func start(_ halo: HaloContext) {
        self.halo = halo
        if enabled { watch() }
    }

    func stop() {
        source?.cancel()
        source = nil
        expiry?.cancel()
    }

    func selfCheck() { AgentInbox.selfCheck() }

    // MARK: Inbox

    private func watch() {
        let folder = AgentInbox.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.drain() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
        drain()
    }

    /// Takes every file in the inbox, oldest first. notify.sh renames a finished file in, so none is half written.
    private func drain() {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: AgentInbox.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files.filter({ $0.pathExtension == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let written = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let data = try? Data(contentsOf: file)
            // Removing it is the claim: if notify.sh already took it back, its banner showed instead.
            guard (try? manager.removeItem(at: file)) != nil, let data,
                  Date.now.timeIntervalSince(written) < AgentInbox.maxAge else { continue }
            switch AgentInbox.event(from: data) {
            case .show(let alert)?: show(alert)
            case .clear(let session)?: clear(session)
            case nil: HaloLog.write("Agents", "unreadable inbox file \(file.lastPathComponent)")
            }
        }
    }

    // MARK: Alerts

    func show(_ alert: AgentAlert) {
        var alert = alert
        alert.until = alert.state == "waiting" ? nil : Date.now.addingTimeInterval(alert.duration)
        withAnimation(HaloMotion.nudge) {
            // A session's newer event replaces its older one (waiting, then done).
            if !alert.session.isEmpty { alerts.removeAll { $0.session == alert.session } }
            alerts.insert(alert, at: 0)
            if alerts.count > Self.keep { alerts.removeLast(alerts.count - Self.keep) }
        }
        // Ordinary audio playback, so Focus does not silence it, as with the old banner.
        if alert.sound != "none" { NSSound(named: alert.sound)?.play() }
        arm()
    }

    private func clear(_ session: String) {
        guard alerts.contains(where: { $0.session == session }) else { return }
        withAnimation(HaloMotion.nudge) { alerts.removeAll { $0.session == session } }
        arm()
    }

    /// Runs the alert's AppleScript (focus the terminal tab that fired it), as AgentNotify did, and drops it.
    fileprivate func focus(_ alert: AgentAlert) {
        dismiss(alert)
        guard !alert.onClick.isEmpty else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", alert.onClick]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
    }

    fileprivate func dismiss(_ alert: AgentAlert) {
        withAnimation(HaloMotion.nudge) { alerts.removeAll { $0.id == alert.id } }
        arm()
        if alerts.isEmpty { halo?.notch.collapse() }
    }

    /// Opening the list counts as seeing these alerts: when the page closes they go, waiting ones included
    /// (a permission answered in the terminal sends no event that would clear it). Newer ones that arrived meanwhile stay.
    fileprivate func seen(_ ids: Set<AgentAlert.ID>) {
        guard alerts.contains(where: { ids.contains($0.id) }) else { return }
        withAnimation(HaloMotion.nudge) { alerts.removeAll { ids.contains($0.id) } }
        arm()
    }

    /// One sleep until the next alert is due; nothing ticks.
    private func arm() {
        expiry?.cancel()
        guard let next = alerts.compactMap(\.until).min() else { return }
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(next.timeIntervalSinceNow, 0)))
            guard !Task.isCancelled else { return }
            self?.expire()
        }
    }

    private func expire() {
        let now = Date.now
        if halo?.notch.state == .expanded(.agents) {
            // Hovered: nothing leaves while the owner reads; due alerts wait until shortly after the pointer goes.
            for index in alerts.indices where (alerts[index].until ?? .distantFuture) <= now {
                alerts[index].until = now.addingTimeInterval(HaloMotion.alertHoverGrace)
            }
        } else {
            withAnimation(HaloMotion.nudge) { alerts.removeAll { ($0.until ?? .distantFuture) <= now } }
        }
        arm()
    }

    private func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: "agentAlerts")
        if on {
            if source == nil { watch() }
        } else {
            stop()
            alerts = []
        }
    }

    // MARK: Menu

    func menuItems() -> [NSMenuItem] {
        [MenuAction("Agent Alerts", on: enabled) { [weak self] in self.map { $0.setEnabled(!$0.enabled) } },
         MenuAction("Test Alert") { [weak self] in
             var sample = AgentAlert(kind: "claude", state: "done", project: "Halo",
                                     detail: "Agent alerts now drop down from the notch, over fullscreen apps and with Focus on.",
                                     elapsed: "4m 12s", meta: ["14 tools · bash", "3 files"])
             sample.sound = "Glass"
             self?.show(sample)
         }]
    }

    // MARK: Views

    func compactLeading(_ slot: PillSlot) -> AnyView {
        guard let alert = alerts.first else { return AnyView(EmptyView()) }
        return AnyView(HStack(spacing: MT.Space.s4) {
            Text(alert.glyph).foregroundStyle(alert.accent)
            Text(alert.kindLabel)
        })
    }

    func compactTrailing(_ slot: PillSlot) -> AnyView {
        guard let alert = alerts.first else { return AnyView(EmptyView()) }
        return AnyView(HStack(spacing: MT.Space.s4) {
            if alerts.count > 1 { Text("\(alerts.count)").foregroundStyle(Color.mtInkMuted) }
            Image(systemName: alert.stateSymbol).foregroundStyle(alert.stateTint)
        })
    }

    func alertBody() -> AnyView {
        guard let alert = alerts.first else { return AnyView(EmptyView()) }
        return AnyView(AlertCard(alert: alert, more: alerts.count - 1)
            .padding(.horizontal, MT.Space.s18)
            .padding(.top, MT.Space.s4)
            .id(alert.id)
            .transition(.opacity.animation(HaloMotion.nudge)))
    }

    func expanded() -> AnyView { AnyView(AgentsPage(module: self)) }
}

// MARK: - Looks

fileprivate extension AgentAlert {
    var glyph: String { kind == "claude" ? "✳" : kind == "codex" ? "◆" : "●" }
    var kindLabel: String { kind == "claude" ? "Claude Code" : kind == "codex" ? "Codex" : "Agent" }
    var accent: Color { kind == "claude" ? .mtClaude : kind == "codex" ? .mtChatGPT : .mtInkMuted }

    var stateLabel: String { state == "waiting" ? "Waiting For You" : state == "failed" ? "Failed" : "Done" }
    var stateSymbol: String {
        state == "waiting" ? "hand.raised.fill" : state == "failed" ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
    }
    var stateTint: Color { state == "waiting" ? .mtWarn : state == "failed" ? .mtBad : .mtGood }
}

/// Project and state, what the agent said, how long it ran, what it touched. The flash card and each list row.
private struct AlertCard: View {
    let alert: AgentAlert
    var more = 0

    var body: some View {
        VStack(alignment: .leading, spacing: MT.Space.s4) {
            HStack(spacing: MT.Space.s6) {
                Text(alert.project).font(HaloType.title).foregroundStyle(Color.mtInk).lineLimit(1).layoutPriority(1)
                Label(alert.stateLabel, systemImage: alert.stateSymbol)
                    .font(HaloType.caption).foregroundStyle(alert.stateTint).lineLimit(1)
                Spacer(minLength: MT.Space.s6)
                if !alert.elapsed.isEmpty {
                    Text(alert.elapsed).font(HaloType.caption).monospacedDigit().foregroundStyle(Color.mtInkMuted).lineLimit(1)
                }
            }
            Text(alert.detail)
                .font(HaloType.body).foregroundStyle(Color.mtInkMuted)
                .lineLimit(2).truncationMode(.tail).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if !alert.meta.isEmpty || more > 0 {
                HStack(spacing: MT.Space.s6) {
                    ForEach(Array(alert.meta.prefix(3).enumerated()), id: \.offset) { _, chip in
                        Text(chip).font(HaloType.micro).foregroundStyle(Color.mtInkMuted).lineLimit(1)
                            .padding(.horizontal, MT.Space.s6).padding(.vertical, MT.Space.s4 / 2)
                            .overlay(Capsule().strokeBorder(Color.mtInkMuted.opacity(0.35), lineWidth: 1))
                    }
                    Spacer(minLength: 0)
                    if more > 0 { Text("+\(more) More").font(HaloType.caption).foregroundStyle(Color.mtInkMuted) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(alert.kindLabel), \(alert.project), \(alert.stateLabel). \(alert.detail)")
    }
}

/// Every alert, newest first. A click focuses that session's terminal; the cross dismisses it.
private struct AgentsPage: View {
    let module: AgentsModule
    @State private var shown: Set<AgentAlert.ID> = []

    var body: some View {
        if module.alerts.isEmpty {
            HaloEmptyState("sparkles", "No Agent Alerts", detail: "Claude Code and Codex alerts show here.")
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: MT.Space.s6) {
                    ForEach(module.alerts) { alert in AlertRow(alert: alert, module: module) }
                }
            }
            .onAppear { shown = Set(module.alerts.map(\.id)) }
            .onDisappear { module.seen(shown) }
        }
    }
}

private struct AlertRow: View {
    let alert: AgentAlert
    let module: AgentsModule
    @State private var hover = false

    var body: some View {
        HStack(alignment: .top, spacing: MT.Space.s8) {
            Button { module.focus(alert) } label: {
                HStack(alignment: .top, spacing: MT.Space.s10) {
                    Text(alert.glyph).font(HaloType.glyphRegular).foregroundStyle(alert.accent)
                        .frame(width: HaloMetrics.tab, height: HaloMetrics.tab)
                        .background(Circle().fill(alert.accent.opacity(HaloMetrics.markFill)))
                    AlertCard(alert: alert)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(alert.onClick.isEmpty ? "Dismiss" : "Open The Session")
            HaloIconButton("xmark", label: "Dismiss", size: .small) { module.dismiss(alert) }
        }
        .padding(.vertical, MT.Space.s6)
        // Flat on the notch like every other page: no card. Hover only brightens the row a touch.
        .opacity(hover ? 1 : 0.92)
        .onHover { hover = $0 }
        .animation(MT.Motion.allowed(MT.Motion.quick), value: hover)
    }
}

/// Customize's switch is the `Agent Alerts` setting itself: off, Halo stops reading the inbox.
extension AgentsModule: SelfSwitching {
    var isOn: Bool { enabled }
    func setOn(_ on: Bool) { setEnabled(on) }
}
