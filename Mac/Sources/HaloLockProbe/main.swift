import AppKit
import SwiftUI
import HaloLockScreen

// Proof that a window of ours can sit above the macOS lock screen. Throwaway: it is not Halo UI, so it uses
// plain literals rather than MacToolsKit tokens. `--self-check` exercises everything without locking.

let logURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/HaloLockProbe.log")

func log(_ message: String) {
    let line = "\(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))) \(message)\n"
    print(line, terminator: "")
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    } else {
        try? Data(line.utf8).write(to: logURL)
    }
}

/// What the window server says about one window.
func serverInfo(_ id: Int) -> String {
    let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]] ?? []
    guard let info = list.first else { return "not in window list" }
    return "onscreen=\(info[kCGWindowIsOnscreen as String] as? Bool ?? false) layer=\(info[kCGWindowLayer as String] ?? "?")"
}

/// Our windows the window server still shows anywhere; must be empty after unlock and at exit.
func leftovers() -> [Int] {
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return all.filter { $0[kCGWindowOwnerPID as String] as? Int32 == getpid() }.compactMap { $0[kCGWindowNumber as String] as? Int }
}

struct ProbeCard: View {
    var body: some View {
        VStack(spacing: 4) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(context.date, format: .dateTime.hour().minute().second())
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            Text("Halo Lock Layer Test")
                .font(.system(size: 15, weight: .medium))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The tint keeps it obvious if glass has no backdrop to sample above the lock screen.
        .background(.black.opacity(0.35), in: .rect(cornerRadius: 24))
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

/// Never key, never main, never takes a click: the password field stays fully usable underneath.
final class ProbePanel: NSPanel {
    init() {
        let size = CGSize(width: 320, height: 110)
        let screen = NSScreen.screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = CGPoint(x: screen.midX - size.width / 2, y: screen.maxY - 90 - size.height)
        super.init(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = NSWindow.Level(Int(CGShieldingWindowLevel()))
        collectionBehavior = [.stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        contentView = NSHostingView(rootView: ProbeCard())
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class Probe {
    static let cycleLimit = 3
    static let lifetime: Duration = .seconds(600)

    let layer = LockSpace()
    let panel = ProbePanel()
    var monitor: LockMonitor?
    var cycles = 0
    var interrupt: DispatchSourceSignal?

    func start() {
        log("start pid=\(getpid()) macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        guard case .ready = layer.state else { return quit("layer \(layer.state)") }
        log("symbols resolved; space id=\(layer.spaceID) created, shown, level 0 (rises to \(LockSpace.lockLevel) on lock)")
        log("panel window id=\(panel.windowNumber); screen now \(LockMonitor.current)")
        monitor = LockMonitor { [weak self] screen in self?.screen(screen) }
        if LockMonitor.current == .locked { screen(.locked) }
        Task { [weak self] in
            try? await Task.sleep(for: Self.lifetime)
            self?.quit("10 minutes up")
        }
        log("waiting: lock with Control-Command-Q")
    }

    func screen(_ screen: LockMonitor.Screen) {
        switch screen {
        case .locked:
            guard layer.state != .shown else { return }
            log("lock detected (session says \(LockMonitor.current))")
            layer.show(panel)
            log("level set \(LockSpace.lockLevel); window added; spaces=\(layer.spaces(of: panel)) \(state())")
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, layer.state == .shown else { return }
                log("2 s later: \(state())")
            }
        case .unlocked:
            guard layer.state == .shown else { return }
            log("unlock detected")
            layer.hide(panel)
            cycles += 1
            log("window removed; spaces=\(layer.spaces(of: panel)) \(state()); cycle \(cycles)/\(Self.cycleLimit)")
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                log("after unlock, our on-screen windows: \(leftovers())")
                if cycles >= Self.cycleLimit { quit("\(cycles) cycles done") }
            }
        }
    }

    func state() -> String {
        "visible=\(panel.isVisible) occlusionVisible=\(panel.occlusionState.contains(.visible)) server: \(serverInfo(panel.windowNumber))"
    }

    func quit(_ reason: String) {
        monitor?.stop()
        layer.hide(panel)
        layer.teardown()
        log("quit: \(reason); leftover windows: \(leftovers())")
        exit(0)
    }

    /// Runs the whole show/hide path without locking, invisibly (alpha 0), and checks nothing is left behind.
    func selfCheck() async -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) {
            log((condition ? "pass: " : "FAIL: ") + what)
            ok = ok && condition
        }
        guard case .ready = layer.state else { expect(false, "layer ready (\(layer.state))"); return false }
        expect(layer.spaceID != 0, "space created, id=\(layer.spaceID)")
        panel.alphaValue = 0
        // Control: ordered in normally, the window is on the active Space. Moved into ours, it is not.
        panel.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(300))
        expect(panel.isOnActiveSpace, "control: plain window is on the active Space")
        panel.orderOut(nil)
        layer.show(panel)
        try? await Task.sleep(for: .milliseconds(300))
        expect(layer.state == .shown, "state shown")
        // SLSCopySpacesForWindows does not list private Spaces, so leaving the active Space is the evidence.
        expect(!panel.isOnActiveSpace, "window moved into our space (listed spaces=\(layer.spaces(of: panel)))")
        expect(panel.isVisible, "window ordered in; \(serverInfo(panel.windowNumber))")
        layer.hide(panel)
        try? await Task.sleep(for: .milliseconds(300))
        expect(layer.state == .hidden, "state hidden")
        expect(!layer.spaces(of: panel).contains(layer.spaceID), "window out of our space (spaces=\(layer.spaces(of: panel)))")
        expect(leftovers().isEmpty, "no on-screen windows left (\(leftovers()))")
        layer.show(panel)
        layer.hide(panel)
        expect(layer.state == .hidden, "second show/hide cycle")
        layer.teardown()
        expect(layer.state == .unavailable("torn down"), "space destroyed")
        expect(leftovers().isEmpty, "nothing on screen after teardown")
        panel.close()
        return ok
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let probe = Probe()
    if CommandLine.arguments.contains("--self-check") {
        Task {
            let ok = await probe.selfCheck()
            log(ok ? "self-check ok" : "self-check FAILED")
            exit(ok ? 0 : 1)
        }
    } else {
        // Control-C from `swift run` still destroys the space and orders the card out.
        signal(SIGINT, SIG_IGN)
        probe.interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        probe.interrupt?.setEventHandler { probe.quit("interrupted") }
        probe.interrupt?.resume()
        probe.start()
    }
    app.run()
}
