import AppKit
import CryptoKit

/// Finds and installs updates for Homebrew, npm globals, Sparkle apps and App Store apps.
/// Everything here runs off the main thread; the Updates window (Updates.swift) is the only caller.

enum UpdateSource: String, Sendable {
    case formula, cask, npm, sparkle, appStore

    var label: String {
        switch self {
        case .formula: "Homebrew"
        case .cask: "Homebrew Cask"
        case .npm: "npm"
        case .sparkle: "Direct"
        case .appStore: "App Store"
        }
    }
}

struct UpdateItem: Identifiable, Equatable, Sendable {
    var id: String { "\(source.rawValue):\(key)" }
    let source: UpdateSource
    let key: String          // formula/cask token, npm package, or the app's bundle id
    let name: String
    let installed: String
    let available: String
    var app: URL?            // the installed .app (Sparkle, App Store, casks)
    var download: URL?       // Sparkle archive, or the App Store page
    var edSignature: String? // Sparkle's EdDSA signature of the archive
}

struct UpdateFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum UpdateEngine {
    static let path = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    static let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
    static let npm = ["/opt/homebrew/bin/npm", "/usr/local/bin/npm"].first { FileManager.default.isExecutableFile(atPath: $0) }
    private static let quietBrew = ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_INSTALL_CLEANUP": "1"]

    // MARK: Finding

    /// Every update found, and one line per source that could not be read.
    static func findAll() async -> (items: [UpdateItem], problems: [String]) {
        async let brewed = homebrew()
        async let npmed = npmGlobals()
        let (brewItems, caskApps, brewProblem) = await brewed
        let (appItems, appProblems) = await apps(skipping: caskApps.managed, caskApps: caskApps.byToken)
        let (npmItems, npmProblem) = await npmed
        let items = brewItems.compactMap { item -> UpdateItem? in
            guard item.source == .cask, let name = caskApps.byToken[item.key] else { return item }
            var item = item
            let app = URL(fileURLWithPath: "/Applications/\(name)")
            item.app = app
            // Casks for apps that update themselves keep a stale version: trust the app's own.
            if let own = info(app)?["CFBundleShortVersionString"] as? String {
                let cask = String(item.available.split(separator: ",").first ?? "")
                if Version.compare(own, cask) >= 0 { return nil }
                item = UpdateItem(source: .cask, key: item.key, name: item.name, installed: own, available: item.available, app: app)
            }
            return item
        } + npmItems + appItems
        return (items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
                [brewProblem, npmProblem].compactMap { $0 } + appProblems)
    }

    /// Outdated formulae and casks, and which apps casks own (those are upgraded through Homebrew, never their feed).
    static func homebrew() async -> ([UpdateItem], (managed: Set<String>, byToken: [String: String]), String?) {
        guard let brew else { return ([], ([], [:]), nil) }
        _ = await Shell.capture(brew, ["update", "--quiet"], path: path, environment: quietBrew)
        async let outdated = Shell.capture(brew, ["outdated", "--json=v2"], path: path, environment: quietBrew)
        async let info = Shell.capture(brew, ["info", "--cask", "--installed", "--json=v2"], path: path, environment: quietBrew)

        var managed = Set<String>(), byToken = [String: String]()
        if let info = await info, let json = try? JSONSerialization.jsonObject(with: info.out) as? [String: Any] {
            for cask in json["casks"] as? [[String: Any]] ?? [] {
                guard let token = cask["token"] as? String, let app = caskApp(cask["artifacts"]) else { continue }
                byToken[token] = app
                managed.insert(app)
            }
        }
        guard let out = await outdated, out.status == 0,
              let json = try? JSONSerialization.jsonObject(with: out.out) as? [String: Any] else {
            return ([], (managed, byToken), "Homebrew could not be read")
        }
        let items = [("formulae", UpdateSource.formula), ("casks", .cask)].flatMap { field, source in
            (json[field] as? [[String: Any]] ?? []).compactMap { entry -> UpdateItem? in
                guard entry["pinned"] as? Bool != true, let name = entry["name"] as? String,
                      let current = entry["current_version"] as? String else { return nil }
                let installed = (entry["installed_versions"] as? [String])?.last ?? "?"
                return UpdateItem(source: source, key: name, name: name, installed: installed, available: current)
            }
        }
        return (items, (managed, byToken), nil)
    }

    /// A cask's .app name from its artifacts: `[["Ice.app"]]`, or `[["x", {"target": "Netbird UI.app"}]]`.
    static func caskApp(_ artifacts: Any?) -> String? {
        for artifact in artifacts as? [[String: Any]] ?? [] {
            guard let app = artifact["app"] as? [Any] else { continue }
            if let target = (app.last as? [String: Any])?["target"] as? String { return target }
            if let first = app.first as? String { return (first as NSString).lastPathComponent }
        }
        return nil
    }

    static func npmGlobals() async -> ([UpdateItem], String?) {
        guard let npm else { return ([], nil) }
        // Exits 1 when something is outdated, so read the output whatever the status.
        guard let out = await Shell.capture(npm, ["outdated", "-g", "--json"], path: path) else { return ([], "npm could not be read") }
        guard !out.out.isEmpty, let json = try? JSONSerialization.jsonObject(with: out.out) as? [String: [String: Any]] else {
            return ([], out.status == 0 || out.out.isEmpty ? nil : "npm could not be read")
        }
        let items = json.compactMap { name, entry -> UpdateItem? in
            guard let latest = entry["latest"] as? String, let current = entry["current"] as? String, current != latest else { return nil }
            return UpdateItem(source: .npm, key: name, name: name, installed: current, available: latest)
        }
        return (items, nil)
    }

    /// Sparkle apps (by their feed) and App Store apps (by Apple's lookup), skipping apps a cask manages and Halo itself.
    static func apps(skipping managed: Set<String>, caskApps: [String: String]) async -> ([UpdateItem], [String]) {
        let folders = ["/Applications", NSHomeDirectory() + "/Applications"].map { URL(fileURLWithPath: $0) }
        let bundles = folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "app" && !managed.contains($0.lastPathComponent) }
        return await withTaskGroup(of: (UpdateItem?, String?).self) { group in
            for app in bundles {
                guard let info = info(app), let id = info["CFBundleIdentifier"] as? String, id != Bundle.main.bundleIdentifier else { continue }
                let name = app.deletingPathExtension().lastPathComponent
                if FileManager.default.fileExists(atPath: app.appending(path: "Contents/_MASReceipt").path) {
                    group.addTask { (await appStore(app, id: id, name: name, info: info), nil) }
                } else if let feed = (info["SUFeedURL"] as? String).flatMap(URL.init(string:)), feed.scheme?.hasPrefix("http") == true {
                    group.addTask {
                        do { return (try await sparkle(app, id: id, name: name, info: info, feed: feed), nil) }
                        catch { return (nil, "\(name): feed could not be read") }
                    }
                }
            }
            var items: [UpdateItem] = [], problems: [String] = []
            for await (item, problem) in group {
                if let item { items.append(item) }
                if let problem { problems.append(problem) }
            }
            return (items, problems)
        }
    }

    static func sparkle(_ app: URL, id: String, name: String, info: [String: Any], feed: URL) async throws -> UpdateItem? {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: feed, timeoutInterval: 20))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateFailure("feed") }
        let build = info["CFBundleVersion"] as? String ?? "0"
        guard let best = Appcast.parse(data).filter({ $0.runsHere }).max(by: { Version.compare($0.version, $1.version) < 0 }),
              Version.compare(best.version, build) > 0 else { return nil }
        let short = info["CFBundleShortVersionString"] as? String ?? build
        return UpdateItem(source: .sparkle, key: id, name: name, installed: short, available: best.shortVersion ?? best.version,
                          app: app, download: best.url, edSignature: best.edSignature)
    }

    static func appStore(_ app: URL, id: String, name: String, info: [String: Any]) async -> UpdateItem? {
        var query = URLComponents(string: "https://itunes.apple.com/lookup")!
        query.queryItems = [URLQueryItem(name: "bundleId", value: id), URLQueryItem(name: "entity", value: "macSoftware")]
        guard let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: query.url!, timeoutInterval: 20)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = (json["results"] as? [[String: Any]])?.first,
              let latest = result["version"] as? String else { return nil }
        let short = info["CFBundleShortVersionString"] as? String ?? "0"
        guard Version.compare(latest, short) > 0 else { return nil }
        return UpdateItem(source: .appStore, key: id, name: name, installed: short, available: latest, app: app,
                          download: (result["trackViewUrl"] as? String).flatMap(URL.init(string:)))
    }

    /// Info.plist read fresh from disk. Not `Bundle(url:)`: it caches, and a replaced app would read as the old one.
    static func info(_ app: URL) -> [String: Any]? {
        NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")) as? [String: Any]
    }

    // MARK: Installing

    /// Installs one update and returns what was verified. App Store items only open their page.
    static func install(_ item: UpdateItem) async throws -> String {
        switch item.source {
        case .formula, .cask:
            guard let brew else { throw UpdateFailure("Homebrew not found") }
            let args = item.source == .cask ? ["upgrade", "--cask", item.key] : ["upgrade", item.key]
            try check(await Shell.capture(brew, args, path: path, environment: quietBrew))
            return "Installed by Homebrew (checksum verified)"
        case .npm:
            guard let npm else { throw UpdateFailure("npm not found") }
            try check(await Shell.capture(npm, ["install", "-g", "\(item.key)@latest"], path: path))
            return "Installed by npm (integrity verified)"
        case .appStore:
            guard let page = item.download else { throw UpdateFailure("No App Store page") }
            await MainActor.run { _ = NSWorkspace.shared.open(page) }
            return "Opened in the App Store"
        case .sparkle:
            return try await installSparkle(item)
        }
    }

    private static func check(_ result: (status: Int32, out: Data, err: String)?) throws {
        guard let result else { throw UpdateFailure("Could not start") }
        guard result.status == 0 else {
            let line = result.err.split(separator: "\n").last { $0.localizedCaseInsensitiveContains("error") } ?? result.err.split(separator: "\n").last
            throw UpdateFailure(line.map(String.init) ?? "Failed (exit \(result.status))")
        }
    }

    static func isRunning(_ item: UpdateItem) -> Bool {
        guard let app = item.app?.standardizedFileURL else { return false }
        return NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.standardizedFileURL == app }
    }

    /// Download, check the developer's signature on the archive, unpack, run the four checks, swap with a backup,
    /// check again in place, and put the old app back if that last check fails.
    static func installSparkle(_ item: UpdateItem) async throws -> String {
        guard let app = item.app, let url = item.download, let old = info(app) else { throw UpdateFailure("Nothing to download") }
        guard !isRunning(item) else { throw UpdateFailure("Quit \(item.name) first") }

        // Same volume as the app, so the final swap is a rename.
        let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let (temp, response) = try await URLSession.shared.download(for: URLRequest(url: url, timeoutInterval: 120))
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else {
            throw UpdateFailure("Download failed")
        }
        let archive = work.appending(path: response.suggestedFilename ?? url.lastPathComponent)
        try FileManager.default.moveItem(at: temp, to: archive)

        if let key = old["SUPublicEDKey"] as? String {
            guard let signature = item.edSignature, edVerify(archive, signature: signature, publicKey: key) else {
                throw UpdateFailure("Download is not signed by the developer's key")
            }
        }

        let staged = try await unpack(archive, into: work.appending(path: "unpacked"), preferring: app.lastPathComponent)
        try await verify(staged, against: app, old: old)

        let backups = HaloPaths.support.appending(path: "Updates/Backups/\(item.key)")
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let backup = backups.appending(path: app.lastPathComponent)
        try? FileManager.default.removeItem(at: backup)
        try FileManager.default.moveItem(at: app, to: backup)
        do {
            try FileManager.default.moveItem(at: staged, to: app)
            try await finalCheck(app, old: old)
        } catch {
            try? FileManager.default.removeItem(at: app)
            try? FileManager.default.moveItem(at: backup, to: app)
            throw UpdateFailure("\(error.localizedDescription). Previous version restored")
        }
        return "Verified: same developer, notarized, runs on this Mac, newer"
    }

    static func edVerify(_ file: URL, signature: String, publicKey: String) -> Bool {
        guard let key = Data(base64Encoded: publicKey), let sig = Data(base64Encoded: signature),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return publicKey.isValidSignature(sig, for: data)
    }

    /// zip, dmg or tarball to an .app. The dmg is detached whatever happens.
    static func unpack(_ archive: URL, into folder: URL, preferring name: String) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lower = archive.lastPathComponent.lowercased()
        if lower.hasSuffix(".zip") {
            try check(await Shell.capture("/usr/bin/ditto", ["-x", "-k", archive.path, folder.path]))
        } else if lower.hasSuffix(".dmg") {
            let mount = folder.deletingLastPathComponent().appending(path: "mount")
            try check(await Shell.capture("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, archive.path]))
            do {
                let found = try findApp(in: mount, preferring: name)
                try check(await Shell.capture("/usr/bin/ditto", [found.path, folder.appending(path: found.lastPathComponent).path]))
                _ = await Shell.capture("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
            } catch {
                _ = await Shell.capture("/usr/bin/hdiutil", ["detach", mount.path, "-force"])
                throw error
            }
        } else if lower.contains(".tar") || lower.hasSuffix(".tgz") || lower.hasSuffix(".tbz") {
            try check(await Shell.capture("/usr/bin/tar", ["-xf", archive.path, "-C", folder.path]))
        } else {
            throw UpdateFailure("Unsupported download (\(archive.pathExtension)): install it by hand")
        }
        return try findApp(in: folder, preferring: name)
    }

    static func findApp(in folder: URL, preferring name: String) throws -> URL {
        let apps = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "app" } ?? []
        guard let app = apps.first(where: { $0.lastPathComponent == name }) ?? apps.first else {
            throw UpdateFailure("No app inside the download")
        }
        return app
    }

    /// The four checks, before anything is replaced.
    static func verify(_ new: URL, against app: URL, old: [String: Any]) async throws {
        guard let info = info(new) else { throw UpdateFailure("The download has no Info.plist") }
        guard info["CFBundleIdentifier"] as? String == old["CFBundleIdentifier"] as? String else {
            throw UpdateFailure("The download is a different app")
        }
        // 1. Developer: same Team ID as the installed app.
        let before = await teamID(app), after = await teamID(new)
        if let before, before != after { throw UpdateFailure("Signed by a different developer (\(after ?? "unsigned"))") }
        // 2. Signature intact and accepted by Gatekeeper (notarized Developer ID).
        try await gatekeeper(new)
        // 3. Runs on this Mac: macOS version and CPU.
        if let minimum = info["LSMinimumSystemVersion"] as? String, !Version.runs(minimum: minimum) {
            throw UpdateFailure("Needs macOS \(minimum)")
        }
        if let exe = info["CFBundleExecutable"] as? String,
           let archs = await Shell.capture("/usr/bin/lipo", ["-archs", new.appending(path: "Contents/MacOS/\(exe)").path]),
           archs.status == 0, !String(decoding: archs.out, as: UTF8.self).contains(Version.arch) {
            throw UpdateFailure("Not built for this Mac's processor")
        }
        // 4. Newer than what is installed.
        guard isNewer(info, than: old) else { throw UpdateFailure("Not newer than the installed version") }
    }

    /// After the swap, in place: still accepted by Gatekeeper and still the newer version.
    static func finalCheck(_ app: URL, old: [String: Any]) async throws {
        try await gatekeeper(app)
        guard let info = info(app), isNewer(info, than: old) else { throw UpdateFailure("Installed app failed its last check") }
    }

    static func isNewer(_ new: [String: Any], than old: [String: Any]) -> Bool {
        let build = Version.compare(new["CFBundleVersion"] as? String ?? "0", old["CFBundleVersion"] as? String ?? "0")
        let short = Version.compare(new["CFBundleShortVersionString"] as? String ?? "0", old["CFBundleShortVersionString"] as? String ?? "0")
        return build > 0 || (build == 0 && short > 0)
    }

    static func teamID(_ app: URL) async -> String? {
        guard let out = await Shell.capture("/usr/bin/codesign", ["-dv", "--verbose=2", app.path]), out.status == 0 else { return nil }
        let line = out.err.split(separator: "\n").first { $0.hasPrefix("TeamIdentifier=") }
        let team = line.map { String($0.dropFirst("TeamIdentifier=".count)) }
        return team == "not set" ? nil : team
    }

    static func gatekeeper(_ app: URL) async throws {
        guard await Shell.capture("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])?.status == 0 else {
            throw UpdateFailure("Code signature is broken")
        }
        guard await Shell.capture("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path])?.status == 0 else {
            throw UpdateFailure("Not notarized by Apple")
        }
    }
}

/// A Sparkle appcast's items.
enum Appcast {
    struct Entry: Equatable {
        var version: String
        var shortVersion: String?
        var url: URL
        var edSignature: String?
        var minimumSystem: String?
        var channel: String?

        /// Default channel only, and this macOS.
        var runsHere: Bool { channel == nil && minimumSystem.map(Version.runs(minimum:)) ?? true }
    }

    static func parse(_ data: Data) -> [Entry] {
        guard let doc = try? XMLDocument(data: data), let items = try? doc.nodes(forXPath: "//item") as? [XMLElement] else { return [] }
        return items.compactMap { item in
            let enclosure = item.elements(forName: "enclosure").first
            // Newer feeds put these in elements, older ones on the enclosure.
            func field(_ name: String) -> String? {
                (item.elements(forName: name).first?.stringValue ?? enclosure?.attribute(forName: name)?.stringValue)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard let link = enclosure?.attribute(forName: "url")?.stringValue, let url = URL(string: link),
                  let version = field("sparkle:version") else { return nil }
            return Entry(version: version, shortVersion: field("sparkle:shortVersionString"), url: url,
                         edSignature: enclosure?.attribute(forName: "sparkle:edSignature")?.stringValue,
                         minimumSystem: field("sparkle:minimumSystemVersion"), channel: field("sparkle:channel"))
        }
    }
}

/// Version comparison in Sparkle's manner: digit runs compare as numbers, letter runs as text,
/// separators are ignored, and a release beats its own pre-release (1.0 > 1.0b2).
enum Version {
    #if arch(arm64)
    static let arch = "arm64"
    #else
    static let arch = "x86_64"
    #endif

    static func compare(_ a: String, _ b: String) -> Int {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            switch (i < x.count ? x[i] : nil, i < y.count ? y[i] : nil) {
            case let (.number(p)?, .number(q)?): if p != q { return p < q ? -1 : 1 }
            case let (.text(p)?, .text(q)?): if p != q { return p < q ? -1 : 1 }
            case (.number?, .text?): return 1
            case (.text?, .number?): return -1
            case (nil, .text?): return 1          // 1.0 vs 1.0b1
            case (.text?, nil): return -1
            case let (nil, .number(q)?): if q != 0 { return -1 }
            case let (.number(p)?, nil): if p != 0 { return 1 }
            case (nil, nil): return 0
            }
        }
        return 0
    }

    private enum Part { case number(Int), text(String) }

    private static func parts(_ version: String) -> [Part] {
        var parts: [Part] = [], run = ""
        func flush() {
            guard !run.isEmpty else { return }
            parts.append(Int(run).map(Part.number) ?? .text(run.lowercased()))
            run = ""
        }
        for c in version {
            if c.isNumber || c.isLetter {
                if let last = run.last, last.isNumber != c.isNumber { flush() }
                run.append(c)
            } else { flush() }
        }
        flush()
        return parts
    }

    static func runs(minimum: String) -> Bool {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return compare(minimum, "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)") <= 0
    }

    static func selfCheck() {
        precondition(compare("1.10", "1.9") == 1)
        precondition(compare("1.0", "1.0.0") == 0)
        precondition(compare("1.0", "1.0b1") == 1)
        precondition(compare("1.0b2", "1.0b10") == -1)
        precondition(compare("2.0", "10") == -1)
        precondition(compare("3.0.21", "3.0.26") == -1)
        precondition(runs(minimum: "10.13"))
        let feed = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
        <item><sparkle:version>120</sparkle:version><sparkle:shortVersionString>1.2</sparkle:shortVersionString>
        <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
        <enclosure url="https://example.com/a-1.2.zip" sparkle:edSignature="c2ln" length="1"/></item>
        <item><enclosure url="https://example.com/a-1.3b.zip" sparkle:version="130" sparkle:shortVersionString="1.3b"/>
        <sparkle:channel>beta</sparkle:channel></item>
        </channel></rss>
        """
        let entries = Appcast.parse(Data(feed.utf8))
        precondition(entries.count == 2, "appcast items")
        precondition(entries[0].version == "120" && entries[0].shortVersion == "1.2" && entries[0].edSignature == "c2ln")
        precondition(entries[1].version == "130" && entries[1].channel == "beta" && !entries[1].runsHere)
        precondition(UpdateEngine.caskApp([["app": ["x", ["target": "Netbird UI.app"]]]]) == "Netbird UI.app")
        precondition(UpdateEngine.caskApp([["app": ["Ice.app"]]]) == "Ice.app")
    }
}
