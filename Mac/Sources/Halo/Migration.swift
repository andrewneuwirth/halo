import Foundation

/// One-time copy of settings from the app's previous bundle id. Application Support/Halo and the logs didn't
/// change, so notes, the tray, weather and the Closed Lid journal carry over on their own.
enum Migration {
    /// The previous bundle id, from the optional `HaloPreviousBundleID` Info.plist key that build.sh writes from
    /// config.local.env; a build without it has nothing to migrate.
    static var oldDomain: String? { Bundle.main.object(forInfoDictionaryKey: "HaloPreviousBundleID") as? String }

    /// Keychain items are found by service name. A build that names a previous id keeps that id's services, so the
    /// iPhone pairing and the Oasis sign-in survive (macOS may ask once to Always Allow the renamed app).
    static func keychainService(_ part: String, previous: String? = oldDomain) -> String {
        "\(previous ?? "app.newitools.halo").\(part)"
    }

    /// Run before any module reads its settings.
    static func run(into new: UserDefaults = .standard, from old: String? = oldDomain) {
        // persistentDomain reads only that domain's own keys, not the global ones a UserDefaults(suiteName:) would add.
        guard let old, new.string(forKey: "migratedFrom") == nil,
              let keys = UserDefaults.standard.persistentDomain(forName: old), !keys.isEmpty else { return }
        for (k, v) in keys where new.object(forKey: k) == nil { new.set(v, forKey: k) }   // never overwrite
        new.set(old, forKey: "migratedFrom")
    }

    static func selfCheck() {
        let oldName = "halo-selfcheck-old-\(UUID().uuidString)", newName = "halo-selfcheck-new-\(UUID().uuidString)"
        guard let old = UserDefaults(suiteName: oldName), let new = UserDefaults(suiteName: newName) else {
            preconditionFailure("migration: suites")
        }
        defer { UserDefaults.standard.removePersistentDomain(forName: oldName); UserDefaults.standard.removePersistentDomain(forName: newName) }
        old.set(1_800_000_000.0, forKey: "timerEnd"); old.set("notes", forKey: "lastModule"); new.set("timer", forKey: "lastModule")
        run(into: new, from: oldName)
        precondition(new.double(forKey: "timerEnd") == 1_800_000_000 && new.string(forKey: "lastModule") == "timer"
                     && new.string(forKey: "migratedFrom") == oldName, "migration: copies once, keeps keys already set, marks it")
        new.removeObject(forKey: "timerEnd")
        run(into: new, from: oldName)
        precondition(new.object(forKey: "timerEnd") == nil, "migration: never runs twice")
        run(into: new, from: nil)
        precondition(keychainService("link", previous: nil) == "app.newitools.halo.link"
                     && keychainService("link", previous: "com.example.halo") == "com.example.halo.link",
                     "migration: keychain services follow the previous id when there is one")
    }
}
