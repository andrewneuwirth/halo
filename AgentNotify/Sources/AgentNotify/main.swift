import AppKit
import SwiftUI

// Why a window instead of a notification:
//
// UNUserNotificationCenter banners are routed through Notification Center, so
// Do Not Disturb / any Focus suppresses them, and a fullscreen app hides them.
// This draws its own borderless panel above everything instead. Focus never
// sees it, because as far as macOS is concerned it is just a window.

struct Options {
    var kind: AgentKind = .generic
    var state: BannerState = .done
    var project = "agent"
    var detail = ""
    var elapsed = ""
    var duration: Double = 8
    var sound = "Glass"
    var slot = 0
    var meta: [String] = []
    var onClick = ""      // AppleScript run when the banner is clicked
}

func parse() -> Options {
    var options = Options()
    var args = Array(CommandLine.arguments.dropFirst())
    while let flag = args.first {
        args.removeFirst()
        let value = args.first
        switch flag {
        case "--kind": options.kind = AgentKind(rawValue: value ?? "") ?? .generic; args = Array(args.dropFirst())
        case "--state": options.state = BannerState(rawValue: value ?? "") ?? .done; args = Array(args.dropFirst())
        case "--project": options.project = value ?? options.project; args = Array(args.dropFirst())
        case "--detail": options.detail = value ?? ""; args = Array(args.dropFirst())
        case "--elapsed": options.elapsed = value ?? ""; args = Array(args.dropFirst())
        case "--duration": options.duration = Double(value ?? "") ?? 8; args = Array(args.dropFirst())
        case "--sound": options.sound = value ?? "Glass"; args = Array(args.dropFirst())
        case "--slot": options.slot = Int(value ?? "") ?? 0; args = Array(args.dropFirst())
        case "--meta":
            options.meta = (value ?? "").split(separator: "|").map(String.init).filter { !$0.isEmpty }
            args = Array(args.dropFirst())
        case "--on-click": options.onClick = value ?? ""; args = Array(args.dropFirst())
        default: break
        }
    }
    return options
}

final class BannerController: NSObject {
    private let options: Options
    private var panel: NSPanel!
    private var progress = 1.0
    private var timer: Timer?
    private let started = Date()

    init(options: Options) {
        self.options = options
        super.init()
    }

    func show() {
        let size = NSSize(width: 452, height: 150)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered,
                        defer: false)

        // The four properties that make it outrank Do Not Disturb and fullscreen:
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false

        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.appearance = NSAppearance(named: .darkAqua)

        render()

        guard let screen = NSScreen.main else { return }
        let frame = screen.frame
        let x = frame.maxX - size.width - 8
        let restingY = frame.maxY - size.height - CGFloat(options.slot) * (size.height - 22) - 4
        panel.setFrame(NSRect(x: x, y: frame.maxY + 10, width: size.width, height: size.height), display: false)
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(NSRect(x: x, y: restingY, width: size.width, height: size.height), display: true)
        }

        playSound()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func render() {
        let view = BannerView(kind: options.kind,
                              state: options.state,
                              project: options.project,
                              detail: options.detail,
                              elapsed: options.elapsed,
                              meta: options.meta,
                              clickable: !options.onClick.isEmpty,
                              progress: progress)
            .contentShape(Rectangle())
            .onTapGesture { [weak self] in self?.activateSession() }
        panel.contentView = NSHostingView(rootView: view)
    }

    /// DND silences notification sounds; this is ordinary audio playback, so it
    /// still plays. Kept short so it reads as a cue, not an alarm.
    private func playSound() {
        guard options.sound != "none" else { return }
        NSSound(named: options.sound)?.play()
    }

    private func tick() {
        let fraction = Date().timeIntervalSince(started) / options.duration
        progress = max(0, 1 - fraction)
        render()
        if progress <= 0 { dismiss() }
    }

    /// Clicking jumps to the session that fired this. Activating a windowed
    /// app pulls the display out of whatever fullscreen Space it is showing,
    /// so this lands you back in the terminal from fullscreen video.
    private func activateSession() {
        if !options.onClick.isEmpty {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            task.arguments = ["-e", options.onClick]
            try? task.run()
        }
        dismiss()
    }

    private func dismiss() {
        timer?.invalidate()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.22
            panel.animator().alphaValue = 0
        }, completionHandler: { NSApp.terminate(nil) })
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // no Dock icon, never steals focus
let controller = BannerController(options: parse())
controller.show()
app.run()
