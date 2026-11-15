import Foundation
import CoreGraphics
import IOKit
import AppKit

/// DDC/CI to external monitors on Apple Silicon: the monitor's own brightness (VCP 0x10), over I2C through
/// IOKit's IOAVService, the same path MonitorControl, m1ddc and Lunar use. IOAVService is private: its four
/// calls are looked up at run time, and any one missing turns external brightness off (`available` false).
/// Every call here blocks (tens of milliseconds): run them on `queue`, one at a time, never on the main thread.
enum DDC {
    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private static let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
    private static let create = dlsym(iokit, "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: Create.self) }
    private static let readI2C = dlsym(iokit, "IOAVServiceReadI2C").map { unsafeBitCast($0, to: Transfer.self) }
    private static let writeI2C = dlsym(iokit, "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: Transfer.self) }
    static var available: Bool { create != nil && readI2C != nil && writeI2C != nil }

    /// The I2C bus is one wire per monitor: one request at a time.
    static let queue = DispatchQueue(label: "app.newitools.halo.ddc")
    static let brightness: UInt8 = 0x10
    private static let address: UInt32 = 0x37        // DDC/CI's 7-bit I2C address
    private static let host: UInt8 = 0x51            // the "register" every DDC/CI message is written to

    /// One external monitor that has an IOAVService, matched to its CoreGraphics display.
    struct Monitor: @unchecked Sendable {
        let display: CGDirectDisplayID
        let name: String
        /// Stable across reconnects (vendor-model-serial): the key for the last written value.
        let key: String
        let service: CFTypeRef
    }

    /// Each IOMobileFramebufferShim (AppleCLCD2 before macOS 13) that drives a display carries its EDID's ids
    /// in DisplayAttributes; the next DCPAVServiceProxy in the IOService plane belongs to it ("Embedded" for
    /// the built-in panel, "External" for a monitor). Each monitor is then matched to the online
    /// CGDirectDisplayID with the same vendor, model and serial (in order when two identical monitors share all three).
    static func monitors() -> [Monitor] {
        guard let create else { return [] }
        var found: [(vendor: UInt32, model: UInt32, serial: UInt32, name: String, service: CFTypeRef)] = []
        var iterator = io_iterator_t()
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator)
                == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var pending: [String: Any]?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var className = [CChar](repeating: 0, count: 128)
            IOObjectGetClass(entry, &className)
            switch String(cString: className) {
            case "IOMobileFramebufferShim", "AppleCLCD2":
                let attributes = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, nil, 0)?
                    .takeRetainedValue() as? [String: Any]
                if let product = attributes?["ProductAttributes"] as? [String: Any] { pending = product }
            case "DCPAVServiceProxy":
                defer { pending = nil }
                let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, nil, 0)?.takeRetainedValue() as? String
                guard location == "External", let product = pending,
                      let service = create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
                func number(_ key: String) -> UInt32 { UInt32(truncatingIfNeeded: (product[key] as? NSNumber)?.int64Value ?? 0) }
                found.append((number("LegacyManufacturerID"), number("ProductID"), number("SerialNumber"),
                              product["ProductName"] as? String ?? "Display", service))
            default: break
            }
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count = UInt32(0)
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return [] }
        var monitors: [Monitor] = []
        for display in ids.prefix(Int(count)) where CGDisplayIsBuiltin(display) == 0 {
            let vendor = CGDisplayVendorNumber(display), model = CGDisplayModelNumber(display), serial = CGDisplaySerialNumber(display)
            guard let index = found.firstIndex(where: { $0.vendor == vendor && $0.model == model && $0.serial == serial })
                    ?? found.firstIndex(where: { $0.vendor == vendor && $0.model == model }) else { continue }
            let match = found.remove(at: index)
            monitors.append(Monitor(display: display, name: match.name, key: "\(vendor)-\(model)-\(serial)", service: match.service))
        }
        return monitors
    }

    /// A VCP value and its maximum. DDC reads are flaky (a monitor busy or asleep answers nothing or garbage):
    /// up to `attempts` tries, each reply checked for its opcode, VCP code, result and checksum. nil = no answer.
    static func read(_ service: CFTypeRef, _ vcp: UInt8 = brightness, attempts: Int = 4) -> (value: Int, max: Int)? {
        guard let readI2C, let writeI2C else { return nil }
        for attempt in 0..<attempts {
            if attempt > 0 { usleep(40_000) }
            var request = message([0x01, vcp])   // Get VCP Feature
            guard request.withUnsafeMutableBytes({ writeI2C(service, address, UInt32(host), $0.baseAddress!, UInt32($0.count)) })
                    == kIOReturnSuccess else { continue }
            usleep(50_000)                       // the monitor needs ~40 ms to prepare its reply (DDC/CI spec)
            var reply = [UInt8](repeating: 0, count: 12)
            guard reply.withUnsafeMutableBytes({ readI2C(service, address, 0, $0.baseAddress!, UInt32($0.count)) })
                    == kIOReturnSuccess, let parsed = parse(reply, vcp) else { continue }
            return parsed
        }
        return nil
    }

    /// Sets a VCP value. true = the I2C write went out (a monitor with DDC/CI off may still ignore it).
    static func write(_ service: CFTypeRef, _ value: Int, _ vcp: UInt8 = brightness) -> Bool {
        guard let writeI2C else { return false }
        let clamped = UInt16(min(max(value, 0), 0xFFFF))
        var data = message([0x03, vcp, UInt8(clamped >> 8), UInt8(clamped & 0xFF)])   // Set VCP Feature
        for attempt in 0..<2 {
            if attempt > 0 { usleep(20_000) }
            if data.withUnsafeMutableBytes({ writeI2C(service, address, UInt32(host), $0.baseAddress!, UInt32($0.count)) })
                == kIOReturnSuccess { return true }
        }
        return false
    }

    /// Length byte (0x80 | count), the payload, then the checksum: XOR of the destination address (0x6E), the
    /// host register (0x51) and every byte sent.
    static func message(_ payload: [UInt8]) -> [UInt8] {
        let body = [0x80 | UInt8(payload.count)] + payload
        return body + [body.reduce(0x6E ^ host, ^)]
    }

    /// A Get VCP Feature reply: 0x6E, 0x88, 0x02, result (0 = ok), vcp, type, max hi/lo, current hi/lo, checksum
    /// (XOR of 0x50 and the ten bytes before it).
    static func parse(_ reply: [UInt8], _ vcp: UInt8) -> (value: Int, max: Int)? {
        guard reply.count >= 11, reply[2] == 0x02, reply[3] == 0, reply[4] == vcp,
              reply[0..<10].reduce(0x50, ^) == reply[10] else { return nil }
        let max = Int(reply[6]) << 8 | Int(reply[7]), value = Int(reply[8]) << 8 | Int(reply[9])
        return max > 0 ? (value, max) : nil
    }

    static func selfCheck() {
        // Set brightness to 50: 84 03 10 00 32, checksum 6E^51^84^03^10^00^32.
        precondition(message([0x03, 0x10, 0x00, 0x32]) == [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A])
        precondition(message([0x01, 0x10]) == [0x82, 0x01, 0x10, 0xAC])
        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x2D]
        reply.append(reply.reduce(0x50, ^))
        precondition(parse(reply, 0x10)! == (45, 100))
        reply[9] = 0x2E
        precondition(parse(reply, 0x10) == nil, "a bad checksum is no answer")
        precondition(MonitorBrightness.shortName("MAG321UP OLED") == "MAG321UP" && MonitorBrightness.shortName("LG UltraFine") == "LG UltraFine")
    }
}

/// The external monitors' brightness, for the keys, the HUD page and the Controls page. Read once when a monitor
/// appears (Halo's start, a display connected), never polled. Slider drags are coalesced: at most one write per
/// `spacing` per monitor, and always the last value. A monitor that never answers a read and has no last written
/// value is `unavailable` (DDC/CI off in its menu, or a monitor without DDC); the UI says so.
@MainActor @Observable
final class MonitorBrightness {
    static let shared = MonitorBrightness()

    struct Screen: Identifiable {
        let id: CGDirectDisplayID
        let name: String
        /// 0...1; nil while the first read runs or when the monitor does not answer.
        var level: Double?
        var unavailable = false
    }

    private(set) var screens: [Screen] = []
    static let unavailableText = "Monitor brightness not available: turn on DDC/CI in the monitor's menu"
    nonisolated private static let spacing: TimeInterval = 0.1   // DDC is slow: ~10 writes a second at most
    private static let savedKey = "monitorBrightness"   // [vendor-model-serial: level 0...1], the last written value

    @ObservationIgnored private var monitors: [CGDirectDisplayID: (monitor: DDC.Monitor, max: Int)] = [:]
    @ObservationIgnored private var pending: [CGDirectDisplayID: Double] = [:]
    @ObservationIgnored private var writing: Set<CGDirectDisplayID> = []
    @ObservationIgnored private var observer: NSObjectProtocol?
    /// I2C writes sent, for `--ddc-check` (coalescing).
    @ObservationIgnored private(set) var writes = 0

    func start() {
        guard observer == nil else { return }
        guard DDC.available else { HaloLog.write("HUD", "DDC: IOAVService not found; external brightness off"); return }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    /// Finds the monitors again (off the main thread) and reads each new one; known ones keep their level.
    func refresh() {
        DDC.queue.async {
            let found = DDC.monitors()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.apply(found) }
            }
        }
    }

    private func apply(_ found: [DDC.Monitor]) {
        let old = screens
        screens = found.map { monitor in
            old.first { $0.id == monitor.display } ?? Screen(id: monitor.display, name: Self.shortName(monitor.name))
        }
        monitors = [:].merging(found.map { ($0.display, ($0, monitors[$0.display]?.max ?? 100)) }) { $1 }
        // New monitors, and ones that did not answer before (DDC/CI may have been turned on since).
        for monitor in found where old.first(where: { $0.id == monitor.display })?.level == nil {
            if let index = screens.firstIndex(where: { $0.id == monitor.display }) { screens[index].unavailable = false }
            read(monitor)
        }
    }

    private func read(_ monitor: DDC.Monitor) {
        DDC.queue.async {
            let reply = DDC.read(monitor.service, attempts: 5)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let index = self.screens.firstIndex(where: { $0.id == monitor.display }) else { return }
                    let saved = (UserDefaults.standard.dictionary(forKey: Self.savedKey)?[monitor.key] as? Double)
                    if let reply {
                        self.monitors[monitor.display]?.max = reply.max
                        self.screens[index].level = Double(reply.value) / Double(reply.max)
                        HaloLog.write("HUD", "DDC: \(monitor.name) brightness \(reply.value)/\(reply.max)")
                    } else if let saved {
                        self.screens[index].level = saved
                        HaloLog.write("HUD", "DDC: \(monitor.name) did not answer a read; using the last written level \(saved)")
                    } else {
                        self.screens[index].unavailable = true
                        HaloLog.write("HUD", "DDC: \(monitor.name) did not answer (DDC/CI off in its menu?); brightness unavailable")
                    }
                }
            }
        }
    }

    func screen(_ display: CGDirectDisplayID) -> Screen? { screens.first { $0.id == display } }

    /// Shows the new level at once; the write follows, coalesced.
    func set(_ display: CGDirectDisplayID, _ level: Double) {
        guard let index = screens.firstIndex(where: { $0.id == display }), !screens[index].unavailable else { return }
        let level = min(max(level, 0), 1)
        screens[index].level = level
        pending[display] = level
        if !writing.contains(display) { pump(display) }
    }

    private func pump(_ display: CGDirectDisplayID) {
        guard let level = pending.removeValue(forKey: display), let entry = monitors[display] else { return }
        writing.insert(display)
        let raw = Int((level * Double(entry.max)).rounded())
        DDC.queue.async {
            let started = Date()
            let ok = DDC.write(entry.monitor.service, raw)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.writes += 1 } }
            let rest = Self.spacing - Date().timeIntervalSince(started)
            if rest > 0 { usleep(useconds_t(rest * 1_000_000)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.writing.remove(display)
                    if ok {
                        var saved = UserDefaults.standard.dictionary(forKey: Self.savedKey) ?? [:]
                        saved[entry.monitor.key] = level
                        UserDefaults.standard.set(saved, forKey: Self.savedKey)
                    } else {
                        HaloLog.write("HUD", "DDC: write \(raw) to \(entry.monitor.name) FAILED")
                    }
                    self.pump(display)
                }
            }
        }
    }

    /// The real thing, on every monitor: read at start, a 30-step slider drag over 0.5 s within 2 steps of the
    /// current level (the owner may be looking), the writes it took, a read back, then the first level restored.
    static func check() async {
        let brightness = MonitorBrightness.shared
        let started = Date()
        brightness.start()
        while Date().timeIntervalSince(started) < 5, brightness.screens.isEmpty || brightness.screens.contains(where: { $0.level == nil && !$0.unavailable }) {
            try? await Task.sleep(for: .milliseconds(20))
        }
        print("DDC available: \(DDC.available); monitors: \(brightness.screens.map(\.name)); start-up read took \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        for screen in brightness.screens {
            guard let original = screen.level, let entry = brightness.monitors[screen.id] else { print("\(screen.name): unavailable"); continue }
            let step = 1 / Double(entry.max), before = brightness.writes, drag = Date()
            for i in 0..<30 {
                brightness.set(screen.id, original + (i % 2 == 0 ? step : 2 * step))
                try? await Task.sleep(for: .milliseconds(16))
            }
            while !brightness.writing.isEmpty || !brightness.pending.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            print("\(screen.name): from \(Int((original * Double(entry.max)).rounded()))/\(entry.max): 30 drag steps -> \(brightness.writes - before) writes, settled \(Int(Date().timeIntervalSince(drag) * 1000)) ms after the drag began")
            let readStart = Date()
            let back = await withCheckedContinuation { done in DDC.queue.async { done.resume(returning: DDC.read(entry.monitor.service)) } }
            print("read back \(back.map { "\($0.value)/\($0.max)" } ?? "nil") (expected \(Int(((original + 2 * step) * Double(entry.max)).rounded()))) in \(Int(Date().timeIntervalSince(readStart) * 1000)) ms")
            brightness.set(screen.id, original)
            while !brightness.writing.isEmpty || !brightness.pending.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            let final = await withCheckedContinuation { done in DDC.queue.async { done.resume(returning: DDC.read(entry.monitor.service)) } }
            print("restored: \(final.map { "\($0.value)/\($0.max)" } ?? "nil")")
        }
    }

    /// "MAG321UP OLED" -> "MAG321UP": a leading model number is the name people use; otherwise the whole name.
    nonisolated static func shortName(_ name: String) -> String {
        let first = name.split(separator: " ").first.map(String.init) ?? name
        return first.contains(where: \.isNumber) ? first : name
    }
}
