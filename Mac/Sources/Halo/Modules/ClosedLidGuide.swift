import SwiftUI
import AppKit
import MacToolsKit

/// How to set up Closed Lid: what it does, the one sudoers rule it needs, how to undo it, and the risks.
/// Halo never writes the rule and never asks for a password; the person adds it themselves with `visudo`.
enum ClosedLidGuide {
    static let file = "/etc/sudoers.d/halo-closed-lid"

    /// Exactly the two commands `ClosedLid.pmset` runs, nothing else, for this user only.
    static func rule(user: String = NSUserName()) -> String {
        "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
    }

    static let edit = "sudo visudo -f \(file)"
    static let undo = "sudo rm \(file)"

    @MainActor private static var window: NSWindow?

    /// `tryAgain`: turns Closed Lid on once the rule is in (the normal path: refused again shows this guide's note).
    @MainActor static func show(tryAgain: @escaping () -> Void) {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 640),
                                  styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Closed Lid Setup"
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ClosedLidGuideView(tryAgain: tryAgain))
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    static func selfCheck() {
        let r = rule(user: "sam")
        precondition(r == "sam ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0",
                     "closed lid guide: the rule allows only the two commands Halo runs")
        // sudo skips files in sudoers.d whose name has a dot or ends in ~.
        precondition(!file.split(separator: "/").last!.contains(".") && !file.hasSuffix("~"), "closed lid guide: sudo reads the file")
    }
}

struct ClosedLidGuideView: View {
    var user = NSUserName()   // the preview passes a made-up name
    let tryAgain: () -> Void

    var body: some View {
        Form {
            Section {
                Text("Macs sleep when the lid closes, even with Keep Awake on. Closed Lid keeps yours awake with the lid shut "
                     + "while Keep Awake is on, for a download, a build or a server. Halo does it with one system setting, "
                     + "pmset disablesleep, and turns it back off when Keep Awake ends, when you quit Halo, and if Halo crashes.")
                Text("Changing that setting needs an administrator. Halo never asks for your password and never edits system "
                     + "files, so you add one rule yourself that lets it run exactly those two commands.")
                    .foregroundStyle(.secondary)
            } header: {
                Text("What It Does")
            }
            Section {
                step(1, "Open Terminal and run this. It asks for your password and opens an empty file in the vi editor.",
                     code: ClosedLidGuide.edit)
                step(2, "Press i, paste this line, then press Escape and type :wq and Return. visudo checks the line "
                     + "before saving, so a typo can't lock you out of sudo.", code: ClosedLidGuide.rule(user: user))
                step(3, "Come back here and turn Closed Lid on.", code: nil)
                Button("Turn On Closed Lid") { tryAgain() }
            } header: {
                Text("Set It Up")
            }
            Section {
                step(nil, "Remove the rule. Closed Lid then says it needs setup again; nothing else changes.", code: ClosedLidGuide.undo)
            } header: {
                Text("Undo It")
            }
            Section {
                Label("A Mac closed in a bag stays awake and can get hot. Use Closed Lid on a desk, plugged in.",
                      systemImage: "thermometer.sun")
                Label("Halo turns Closed Lid off below 20% battery, but a Mac that never sleeps still drains it.",
                      systemImage: "battery.25")
                Label("Any app running as you can also run these two commands without a password. They only switch "
                      + "sleep on and off; they can't read files or run anything else.", systemImage: "lock.shield")
                Label("If sleep ever stays off, run `sudo pmset -a disablesleep 0`.", systemImage: "moon.zzz")
            } header: {
                Text("Good To Know")
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 560, minHeight: 560)
    }

    private func step(_ n: Int?, _ text: String, code: String?) -> some View {
        VStack(alignment: .leading, spacing: MT.Space.s6) {
            Text(n.map { "\($0). " + text } ?? text)
            if let code {
                HStack(spacing: MT.Space.s8) {
                    Text(code).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)   // the rule wraps instead of truncating
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Copy")
                }
                .padding(MT.Space.s8)
                .background(Color.mtFillInset, in: .rect(cornerRadius: MT.Radius.row))
            }
        }
    }
}
