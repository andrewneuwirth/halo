import Foundation
import IOKit.ps

/// Keep Awake's Closed Lid option: `sudo -n /usr/bin/pmset -a disablesleep 1`, through a NOPASSWD sudoers rule the
/// person adds themselves that allows exactly `disablesleep 1` and `disablesleep 0` (`ClosedLidGuide`). Halo never prompts
/// for a password and never writes sudoers: when `sudo -n` refuses, the option shows "Closed Lid Needs Setup".
///
/// The risk is a Mac that never sleeps again, so every hold is journaled (`keepawake.json`, written atomically
/// BEFORE the command) and there are four ways back to `disablesleep 0`:
/// 1. Halo itself: turning Keep Awake or Closed Lid off, the timer ending, quitting (SIGTERM quits normally).
/// 2. The watchdog: a `/bin/sh` child blocked reading a pipe only Halo holds. Halo ending in any way (crash
///    signal, SIGINT, SIGKILL) closes the pipe and the child runs the backstop script with `--gone <pid>` at once.
///    No signal handler does any work: fork/exec of sudo from a handler is not async-signal-safe (Swift's
///    Process allocates), and the kernel closing the pipe needs no code in the dying process.
/// 3. The backstop launch agent (RunAtLoad + every 60 s): restores when the journal's pid is not a running
///    Halo or its end time passed. Covers a killed watchdog, a reboot and a failed command (retried each minute).
/// 4. Halo's launch: any journal left by an earlier run is undone before anything else.
/// Without a journal nothing touches sleep, so a setting made by another app is never undone.
/// Blocking calls: run them on `queue`.
enum ClosedLid {
    struct Journal: Codable, Equatable {
        var pid: Int32
        var until: Int      // epoch seconds; 0 = until turned off
    }

    static let queue = DispatchQueue(label: "app.newitools.halo.closedlid")
    static let label = "app.newitools.halo.keepawake-backstop"
    /// On battery below this, Closed Lid turns itself off.
    static let batteryFloor = 20

    static var journalURL: URL { HaloPaths.support.appending(path: "keepawake.json") }
    static var scriptURL: URL { HaloPaths.support.appending(path: "keepawake-backstop.sh") }
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/\(label).plist")
    }

    // MARK: Hold and release

    /// Journal, then `disablesleep 1`. false: sudo refused (needs setup) and nothing is left changed.
    static func hold(until: Date?) -> Bool {
        installBackstop()
        startWatchdog()
        let journal = Journal(pid: getpid(), until: until.map { Int($0.timeIntervalSince1970) } ?? 0)
        guard let data = try? JSONEncoder().encode(journal), (try? data.write(to: journalURL, options: .atomic)) != nil else {
            HaloLog.write("KeepAwake", "journal write failed; closed lid not held")
            return false
        }
        if pmset(true) {
            HaloLog.write("KeepAwake", "disablesleep 1 ok (until \(journal.until))")
            return true
        }
        HaloLog.write("KeepAwake", "sudo -n pmset -a disablesleep 1 refused: needs setup")
        release()
        return false
    }

    /// `disablesleep 0` if the journal says Halo set it; the journal goes only once that worked.
    static func release() {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return }
        // Marked ended first: if the command fails, the backstop retries it every minute even while Halo runs.
        if let data = try? JSONEncoder().encode(Journal(pid: getpid(), until: 1)) { try? data.write(to: journalURL, options: .atomic) }
        if pmset(false) {
            try? FileManager.default.removeItem(at: journalURL)
            HaloLog.write("KeepAwake", "disablesleep 0 ok, journal cleared")
        } else {
            HaloLog.write("KeepAwake", "disablesleep 0 failed; journal kept for the backstop")
        }
    }

    /// At launch: a journal now is always an earlier run's (crash, kill, power loss). Undo it.
    static func reconcile() {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return }
        HaloLog.write("KeepAwake", "leftover journal at launch: \((try? String(contentsOf: journalURL, encoding: .utf8)) ?? "?")")
        release()
    }

    /// `sudo -n pmset -a disablesleep 0|1`, or `$HALO_PMSET_CMD -a disablesleep 0|1` in checks (never real settings).
    static func pmset(_ on: Bool) -> Bool {
        let flag = on ? "1" : "0"
        if let mock = ProcessInfo.processInfo.environment["HALO_PMSET_CMD"] {
            return run(mock, ["-a", "disablesleep", flag])
        }
        // shortcut: no timeout; sudo -n never prompts and pmset returns at once. Add one if a hang is ever seen.
        return run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", flag])
    }

    /// What macOS says now (`pmset -g`, SleepDisabled). nil when unreadable.
    static func sleepDisabled() -> Bool? {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g"]
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parseSleepDisabled(String(decoding: data, as: UTF8.self))
    }

    static func parseSleepDisabled(_ text: String) -> Bool? {
        for line in text.split(separator: "\n") {
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count > 1, parts[0] == "SleepDisabled" { return parts[1] == "1" }
        }
        return nil
    }

    // MARK: Battery

    /// True on battery below the floor. A Mac without a battery is never too low.
    static func batteryTooLow() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = info[kIOPSCurrentCapacityKey] as? Int else { continue }
            let percent = current * 100 / max(info[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            return tooLow(percent: percent, onBattery: info[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue)
        }
        return false
    }

    static func tooLow(percent: Int, onBattery: Bool) -> Bool { onBattery && percent < batteryFloor }

    // MARK: Watchdog and backstop

    private static var watchdog: FileHandle?
    private static var installed = false

    /// Like OSDGuard's: the child blocks on a pipe Halo alone holds; any exit of Halo closes it.
    private static func startWatchdog() {
        guard watchdog == nil else { return }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "read _; exec /bin/bash \"$0\" --gone \"$1\"", scriptURL.path, String(getpid())]
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        pipe.fileHandleForReading.closeFile()
        // Later children (the media adapter) must not inherit the write end, or the pipe outlives Halo.
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        watchdog = pipe.fileHandleForWriting
    }

    /// Writes the script and launch agent when they differ, and loads the agent if it is not loaded. Once per launch.
    static func installBackstop() {
        guard !installed else { return }
        installed = true
        let script = Data(backstopScript.utf8), plist = Data(plistText.utf8)
        let current = (try? Data(contentsOf: scriptURL)) == script && (try? Data(contentsOf: plistURL)) == plist
        if !current {
            try? script.write(to: scriptURL, options: .atomic)
            try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? plist.write(to: plistURL, options: .atomic)
        }
        let domain = "gui/\(getuid())"
        if !current || !run("/bin/launchctl", ["print", "\(domain)/\(label)"]) {
            _ = run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
            let ok = run("/bin/launchctl", ["bootstrap", domain, plistURL.path])
            HaloLog.write("KeepAwake", "backstop agent \(ok ? "loaded" : "FAILED to load")")
            if ok { removeOldBackstop(domain) }
        }
    }

    /// The agent under the previous bundle id's label runs the same script on the same journal: once the new one
    /// is loaded, the old one is unloaded and its plist removed, so there is never a moment with neither.
    static func removeOldBackstop(_ domain: String) {
        guard let old = Migration.oldDomain.map({ "\($0).keepawake-backstop" }), old != label else { return }
        let plist = plistURL.deletingLastPathComponent().appending(path: "\(old).plist")
        guard FileManager.default.fileExists(atPath: plist.path) else { return }
        _ = run("/bin/launchctl", ["bootout", "\(domain)/\(old)"])
        try? FileManager.default.removeItem(at: plist)
        HaloLog.write("KeepAwake", "old backstop agent \(old) removed")
    }

    @discardableResult
    static func run(_ executable: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    static var plistText: String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>Label</key>
        \t<string>\(label)</string>
        \t<key>ProgramArguments</key>
        \t<array>
        \t\t<string>/bin/bash</string>
        \t\t<string>\(scriptURL.path)</string>
        \t</array>
        \t<key>RunAtLoad</key>
        \t<true/>
        \t<key>StartInterval</key>
        \t<integer>60</integer>
        </dict>
        </plist>

        """
    }

    static let backstopScript = #"""
    #!/bin/bash
    # Halo Keep Awake backstop. Written by Halo (Sources/Halo/Modules/ClosedLid.swift); edit there, not here.
    # Runs `sudo -n /usr/bin/pmset -a disablesleep 0` and clears the journal when the journal says Halo set
    # disablesleep and Halo can no longer undo it:
    #   no arguments (launchd: at login and every 60 s): the journal's pid is not a running Halo, or its end passed;
    #   --gone <pid> (Halo's watchdog, the moment that Halo exits in any way): the journal is that pid's.
    # No journal: nothing is touched, so another app's sleep setting is never undone.
    # A failed command keeps the journal and exits 1; the next run retries.
    # Checks: HALO_SUPPORT (journal folder), HALO_LOG (log file), HALO_PMSET_CMD (stands in for sudo -n pmset).
    set -u
    DIR="${HALO_SUPPORT:-$HOME/Library/Application Support/Halo}"
    JOURNAL="$DIR/keepawake.json"
    LOG="${HALO_LOG:-$HOME/Library/Logs/Halo/KeepAwake.log}"
    log() { mkdir -p "$(dirname "$LOG")"; echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) backstop: $*" >> "$LOG"; }

    [ -f "$JOURNAL" ] || exit 0
    before="$(cat "$JOURNAL")"
    pid="$(/usr/bin/plutil -extract pid raw -o - "$JOURNAL" 2>/dev/null)"
    end="$(/usr/bin/plutil -extract until raw -o - "$JOURNAL" 2>/dev/null)"
    case "$pid" in ''|*[!0-9]*) pid="" ;; esac
    end="${end%%.*}"
    case "$end" in ''|*[!0-9]*) end=1 ;; esac   # unreadable: treat as ended

    if [ "${1:-}" = "--gone" ]; then
      if [ -n "$pid" ] && [ "$pid" != "${2:-}" ]; then exit 0; fi   # a newer Halo's journal: not ours to end
      reason="Halo ${2:-?} exited"
    else
      alive=0
      if [ -n "$pid" ]; then
        case "$(/bin/ps -p "$pid" -o comm= 2>/dev/null)" in */Halo|Halo) alive=1 ;; esac
      fi
      if [ "$alive" = 1 ] && { [ "$end" = 0 ] || [ "$end" -gt "$(date +%s)" ]; }; then exit 0; fi
      reason="journal pid ${pid:-?} running=$alive end=$end"
    fi

    if [ -n "${HALO_PMSET_CMD:-}" ]; then
      "$HALO_PMSET_CMD" -a disablesleep 0 </dev/null >/dev/null 2>&1
    else
      /usr/bin/sudo -n /usr/bin/pmset -a disablesleep 0 </dev/null >/dev/null 2>&1
    fi
    rc=$?
    if [ "$rc" -ne 0 ]; then log "$reason; disablesleep 0 failed ($rc), journal kept, retrying"; exit 1; fi
    # Cleared only if unchanged: a Halo that started meanwhile may have written its own.
    [ "$(cat "$JOURNAL" 2>/dev/null)" = "$before" ] && rm -f "$JOURNAL"
    log "$reason; disablesleep 0 ok, journal cleared"
    exit 0

    """#

    // MARK: Checks

    /// Pure logic, for `--self-check`.
    static func selfCheck() {
        precondition(parseSleepDisabled(" sleep 1\n SleepDisabled\t\t1\n hibernatemode 3") == true)
        precondition(parseSleepDisabled(" SleepDisabled\t\t0") == false)
        precondition(parseSleepDisabled("nothing here") == nil)
        precondition(tooLow(percent: 19, onBattery: true) && !tooLow(percent: 20, onBattery: true))
        precondition(!tooLow(percent: 5, onBattery: false), "plugged in is never too low")
        let journal = Journal(pid: 42, until: 0)
        let data = try! JSONEncoder().encode(journal)
        precondition(try! JSONDecoder().decode(Journal.self, from: data) == journal, "journal round trip")
        precondition(backstopScript.hasPrefix("#!/bin/bash\n"), "script indentation stripped")
    }

    /// `--closed-lid-check script <folder>`: the backstop script against temp journals with a mock pmset.
    /// Changes no real sleep setting. Returns false on the first failing case.
    static func checkScript(in folder: URL) -> Bool {
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appending(path: "backstop.sh"), mock = folder.appending(path: "pmset-mock.sh")
        let calls = folder.appending(path: "calls"), journal = folder.appending(path: "keepawake.json")
        try! Data(backstopScript.utf8).write(to: script)
        try! Data("#!/bin/sh\necho \"$*\" >> \"\(calls.path)\"\n[ -z \"${MOCK_FAIL:-}\" ]\n".utf8).write(to: mock)
        chmod(mock.path, 0o755)

        // A pid that surely ended: a finished child's.
        let gone = Process()
        gone.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try! gone.run(); gone.waitUntilExit()
        let me = getpid(), now = Int(Date().timeIntervalSince1970)

        // (name, journal text or nil, args, fail, expect a restore, expect the journal kept, expected exit)
        let cases: [(String, String?, [String], Bool, Bool, Bool, Int32)] = [
            ("no journal", nil, [], false, false, false, 0),
            ("Halo running, no end", #"{"pid":\#(me),"until":0}"#, [], false, false, true, 0),
            ("Halo running, end ahead", #"{"pid":\#(me),"until":\#(now + 600)}"#, [], false, false, true, 0),
            ("Halo running, end passed", #"{"pid":\#(me),"until":\#(now - 5)}"#, [], false, true, false, 0),
            ("Halo gone", #"{"pid":\#(gone.processIdentifier),"until":0}"#, [], false, true, false, 0),
            ("pid is not Halo", #"{"pid":1,"until":0}"#, [], false, true, false, 0),
            ("unreadable journal", "garbage", [], false, true, false, 0),
            ("watchdog, own journal", #"{"pid":\#(me),"until":0}"#, ["--gone", "\(me)"], false, true, false, 0),
            ("watchdog, newer Halo's journal", #"{"pid":\#(me),"until":0}"#, ["--gone", "1"], false, false, true, 0),
            ("command fails", #"{"pid":\#(gone.processIdentifier),"until":0}"#, [], true, true, true, 1),
        ]
        for (name, text, args, fail, restore, kept, status) in cases {
            try? fm.removeItem(at: calls)
            try? fm.removeItem(at: journal)
            if let text { try! Data(text.utf8).write(to: journal) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [script.path] + args
            var env = ProcessInfo.processInfo.environment
            env["HALO_SUPPORT"] = folder.path
            env["HALO_LOG"] = folder.appending(path: "backstop.log").path
            env["HALO_PMSET_CMD"] = mock.path
            env["MOCK_FAIL"] = fail ? "1" : nil
            process.environment = env
            try! process.run(); process.waitUntilExit()
            let called = (try? String(contentsOf: calls, encoding: .utf8)) ?? ""
            let ok = called == (restore ? "-a disablesleep 0\n" : "") && fm.fileExists(atPath: journal.path) == kept
                && process.terminationStatus == status
            print("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : ": calls=\(called.debugDescription) kept=\(fm.fileExists(atPath: journal.path)) exit=\(process.terminationStatus)")")
            if !ok { return false }
        }
        return true
    }
}
