import AppKit
import MacToolsUpdates
import MacToolsKit

MainActor.assumeIsolated {
    // Settings from the previous bundle id, once, before any module reads them. The self-check never touches them.
    if !CommandLine.arguments.contains("--self-check") { Migration.run() }

    // The module list. A later module = one new ModuleID, one file, one entry here.
    var modules: [any HaloModule] = [NowPlayingModule(), LyricsModule(), TimerModule(), NotesModule(),
                                     LightsModule(), DevicesModule(), TrayModule(), WeatherModule(), ControlsModule(), LinkModule(), HUDModule(), KeepAwakeModule(),
                                     AgentsModule(), UpdatesModule(), LockScreenModule()]
    #if HALO_PRIVATE
    modules += privateModules()   // the optional private folder's own modules (Package.swift), after the built-in ones
    #endif

    if CommandLine.arguments.contains("--self-check") {
        HaloMetrics.selfCheck()
        NotchLogic.selfCheck()
        SwipeSkip.selfCheck()
        Migration.selfCheck()
        ModuleRegistry.selfCheck()
        Onboarding.selfCheck()
        precondition(modules.allSatisfy { $0.showsTab == $0.id.hasTab }, "Customize's tab list matches the modules")
        precondition(modules.map(\.id) == ModuleID.allCases, "one module per ModuleID, in tab order")
        modules.forEach { $0.selfCheck() }
        print("self-check ok")
        exit(0)
    }

    // The Customize window and the first-launch walkthrough, rendered offscreen with made-up data (no settings touched).
    if let flag = CommandLine.arguments.firstIndex(of: "--customize-preview"), CommandLine.arguments.count > flag + 1 {
        NSApplication.shared.setActivationPolicy(.accessory)
        CustomizePreview.run(into: CommandLine.arguments[flag + 1])
        exit(0)
    }

    // The iPhone link alone, headless, for the end-to-end check (see Link/LinkCheck.swift).
    if let flag = CommandLine.arguments.firstIndex(of: "--link-check"), CommandLine.arguments.count > flag + 1 {
        setvbuf(stdout, nil, _IOLBF, 0)
        LinkCheck.run(URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
    }

    // The HUD's system-helper guard, alone: pause OSDUIHelper, then leave in the named way
    // (quit, crash, hang for a SIGKILL). The helper must be running again afterwards (ps state not T).
    if let flag = CommandLine.arguments.firstIndex(of: "--osd-check"), CommandLine.arguments.count > flag + 1 {
        OSDGuard.installCrashHandlers()
        OSDGuard.pause()
        print("paused"); fflush(stdout)
        switch CommandLine.arguments[flag + 1] {
        case "crash": raise(SIGSEGV)
        case "hang": while true { sleep(60) }
        default: exit(0)
        }
    }

    // External monitor brightness over DDC/CI, for real but within 2 steps, restored after (MonitorBrightness.check).
    if CommandLine.arguments.contains("--ddc-check") {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { await MonitorBrightness.check(); exit(0) }
        RunLoop.main.run()
    }

    // The artwork lookup alone, as a browser track: `--art-check <title> <artist> <folder>` saves art.png there.
    if let flag = CommandLine.arguments.firstIndex(of: "--art-check"), CommandLine.arguments.count > flag + 3 {
        let args = CommandLine.arguments
        Task {
            guard let found = await Media.findArtwork(title: args[flag + 1], artist: args[flag + 2], browser: true),
                  let cg = found.art.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                print("no art"); exit(1)
            }
            let file = URL(fileURLWithPath: args[flag + 3]).appendingPathComponent("art.png")
            try? png.write(to: file)
            print("art from \(found.source): \(cg.width)x\(cg.height) -> \(file.path)")
            exit(0)
        }
        RunLoop.main.run()
    }

    // The Updates finder alone: prints every update found and every source that failed. Installs nothing.
    if CommandLine.arguments.contains("--updates-check") {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            let found = await UpdateEngine.findAll()
            found.items.forEach { print("\($0.source.label): \($0.name) \($0.installed) -> \($0.available)\($0.download.map { "  \($0.absoluteString)" } ?? "")") }
            found.problems.forEach { print("problem: \($0)") }
            print("\(found.items.count) updates")
            exit(0)
        }
        RunLoop.main.run()
    }

    // The Updates window alone, without the notch or any other module: for checking it on screen.
    if CommandLine.arguments.contains("--updates-window") {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let updates = modules.first { $0.id == .updates } as! UpdatesModule
        updates.openWindow()
        app.run()
    }

    // A Sparkle install end to end on a COPY: `--updates-sparkle-check <app> <folder>` copies the app into the folder,
    // updates the copy from its feed (signature, four checks, swap, last check) and prints the result.
    if let flag = CommandLine.arguments.firstIndex(of: "--updates-sparkle-check"), CommandLine.arguments.count > flag + 2 {
        setvbuf(stdout, nil, _IOLBF, 0)
        let source = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
        let copy = URL(fileURLWithPath: CommandLine.arguments[flag + 2]).appending(path: source.lastPathComponent)
        Task {
            do {
                try? FileManager.default.removeItem(at: copy)
                try FileManager.default.copyItem(at: source, to: copy)
                guard let info = UpdateEngine.info(copy), let id = info["CFBundleIdentifier"] as? String,
                      let feed = (info["SUFeedURL"] as? String).flatMap(URL.init(string:)) else { print("no Sparkle feed"); exit(1) }
                guard let item = try await UpdateEngine.sparkle(copy, id: id + ".check", name: copy.lastPathComponent, info: info, feed: feed) else {
                    print("already up to date"); exit(0)
                }
                print("\(item.installed) -> \(item.available)")
                print(try await UpdateEngine.installSparkle(item))
                print("now \(UpdateEngine.info(copy)?["CFBundleShortVersionString"] ?? "?")")
                exit(0)
            } catch {
                print("failed: \(error.localizedDescription)"); exit(1)
            }
        }
        RunLoop.main.run()
    }

    // Keep Awake's Closed Lid. `script <folder>`: the backstop script against temp journals, mock pmset, no real change.
    // `on-off`: the real thing, on then quit (pmset -g must read 1, then 0). `hang`: on, then wait for a kill -9.
    if let flag = CommandLine.arguments.firstIndex(of: "--closed-lid-check"), CommandLine.arguments.count > flag + 1 {
        setvbuf(stdout, nil, _IOLBF, 0)
        let mode = CommandLine.arguments[flag + 1]
        if mode == "script" {
            let ok = ClosedLid.checkScript(in: URL(fileURLWithPath: CommandLine.arguments[flag + 2]))
            print(ok ? "closed-lid script ok" : "closed-lid script FAILED")
            exit(ok ? 0 : 1)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let media = Media(), registry = ModuleRegistry(modules)
        let halo = HaloContext(notch: NotchController(registry: registry), media: media, registry: registry)
        let awake = modules.first { $0.id == .awake } as! KeepAwakeModule
        awake.start(halo)
        awake.setClosedLid(true)
        awake.keepAwake(for: nil)
        ClosedLid.queue.async {
            print("on: SleepDisabled=\(ClosedLid.sleepDisabled().map { $0 ? 1 : 0 } ?? -1) journal=\(FileManager.default.fileExists(atPath: ClosedLid.journalURL.path))")
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if mode == "hang" { print("holding, pid \(getpid())"); return }
                    awake.turnOff()
                    awake.setClosedLid(false)
                    awake.stop()
                    print("off: SleepDisabled=\(ClosedLid.sleepDisabled().map { $0 ? 1 : 0 } ?? -1) journal=\(FileManager.default.fileExists(atPath: ClosedLid.journalURL.path))")
                    exit(0)
                }
            }
        }
        app.run()
    }

    // The lock screen layer, rendered to PNGs and cycled through a real Space invisibly. Needs no lock.
    if let flag = CommandLine.arguments.firstIndex(of: "--lock-check"), CommandLine.arguments.count > flag + 1 {
        setvbuf(stdout, nil, _IOLBF, 0)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let media = Media(), registry = ModuleRegistry(modules)
        let halo = HaloContext(notch: NotchController(registry: registry), media: media, registry: registry)
        media.start()
        // Only the modules the layer reads: the HUD's event tap and the link's listener stay with the running Halo.
        modules.filter { [.weather, .devices, .timer].contains($0.id) }.forEach { $0.start(halo) }
        Task {
            let ok = await LockCheck.run(URL(fileURLWithPath: CommandLine.arguments[flag + 1]), media: media, registry: registry)
            media.stop()
            print(ok ? "lock-check ok" : "lock-check FAILED")
            exit(ok ? 0 : 1)
        }
        app.run()
    }

    let app = NSApplication.shared
    let delegate = AppDelegate(modules: modules)
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let media = Media()
    private let registry: ModuleRegistry
    private var panels: NotchPanels?

    /// A plain kill quits properly too, so the media adapter's child process never outlives Halo.
    private var termination: DispatchSourceSignal?

    init(modules: [any HaloModule]) {
        registry = ModuleRegistry(modules)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGTERM, SIG_IGN)
        termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termination?.setEventHandler { NSApp.terminate(nil) }
        termination?.resume()

        let controller = NotchController(registry: registry)
        let halo = HaloContext(notch: controller, media: media, registry: registry)
        let panels = NotchPanels(controller: controller, registry: registry, media: media)
        self.panels = panels
        registry.start(halo)
        panels.place()
        if Onboarding.showsWalkthrough { CustomizeWindow.show(registry, walkthrough: true) }
        AppUpdater.start()   // Halo's own updates (Sparkle); the Updates module is about other apps
        // `--open <module>`: open the notch on a page at launch, for checking pages on screen. `--open customize`: the Customize window.
        if let flag = CommandLine.arguments.firstIndex(of: "--open"), CommandLine.arguments.count > flag + 1 {
            if CommandLine.arguments[flag + 1] == "customize" { CustomizeWindow.show(registry) }
            if let id = ModuleID(rawValue: CommandLine.arguments[flag + 1]) { controller.expand(id) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        media.stop()
        registry.modules.forEach { $0.stop() }
    }
}
