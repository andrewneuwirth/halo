# AGENTS.md: Halo Phone

The iPhone companion to Halo (the Mac notch app in `../Mac`). First version: send things to the Mac, receive from it, shared clipboard, Now Playing remote, Mac actions. Roadmap: `../Mac/docs/ROADMAP.md`. Design system: newi tools (MacToolsKit).

**State today:** the app talks to the real Mac through `LiveLinkService` (on `../Link`). `MockLinkService` stays for screenshots, tests and `-mock` runs. Proven end to end against Halo's headless link on the Halo Phone simulator; not yet run on a real iPhone.

## Stack

- iOS 26, SwiftUI, Swift 6 language mode, default MainActor isolation (`SWIFT_DEFAULT_ACTOR_ISOLATION`), Observation (`@Observable`). No third-party code.
- `project.yml` is the source of truth. The `.xcodeproj`, both `Info.plist` files and both `.entitlements` files are generated: edit `project.yml`, then run xcodegen.
- Ids come from `Config/Halo.xcconfig`'s `HALO_ID_PREFIX` (default `app.newitools.halo`): app `$(HALO_ID_PREFIX).phone`, share extension `.phone.share`, tests `.phone.tests`, App Group `group.$(HALO_ID_PREFIX).phone`, pairing Keychain service `$(HALO_ID_PREFIX).link` (Info.plist `HaloAppGroup` / `HaloKeychainService`, read by `SharedInbox` and `LiveLinkService`). Your own prefix and `DEVELOPMENT_TEAM` go in the gitignored `Config/Local.xcconfig` (see `Local.example.xcconfig`). Changing the prefix of an installed build makes a new app: pairing and inbox start empty.

## Commands

```sh
/opt/homebrew/bin/xcodegen generate          # after editing project.yml or adding files
SIM=$(xcrun simctl list devices | awk -F '[()]' '/Halo Phone \(/ {print $2; exit}')
xcodebuild -project HaloPhone.xcodeproj -scheme HaloPhone -destination "id=$SIM" build > build/build.log 2>&1; echo $?
xcodebuild -project HaloPhone.xcodeproj -scheme HaloPhone -destination "id=$SIM" test  > build/test.log 2>&1; echo $?
scripts/screens.sh                           # build, install, capture every screen into docs/screens, shut the simulator down
```

- Use only the simulator named **Halo Phone** (iPhone 17, iOS 26.5; `scripts/screens.sh` creates it if missing). Other simulators on this Mac belong to other projects: never boot or install on them.
- Do not pipe xcodebuild into `tail`: it hides the exit code.

## Where things live

- `HaloPhone/Theme/Theme.swift`: every colour, radius, spacing, motion and font token, the artwork accent rule, `glassCard`. Values are copied from `../../Kit/Sources/MacToolsKit/Tokens.swift` (Kit is macOS only). Views use no raw colours or font sizes. Also compiled into the share extension.
- `HaloPhone/Link/LinkService.swift`: the ONE protocol between UI and network, plus its value types (`ConnectionState`, `NowPlayingState`, `Transfer`, `MediaCommand`, `MacAction`).
- `HaloPhone/Link/MockLinkService.swift`: the fake Mac. Pairing code `123456`.
- `HaloPhone/Link/LiveLinkService.swift`: the real link, `HaloLinkClient` mapped onto `LinkService`. The only file that imports HaloLink (its clashing names come in as `HaloLinkTransfer`, `HaloLinkMediaCommand`, `HaloLinkMacAction`, `HaloLinkError`).
- `HaloPhone/App/HaloPhoneApp.swift`: `makeLink()` is the one place that picks the service: `LiveLinkService`, or the mock with `-mock` (Debug only).
- `HaloPhone/Features/Home/`: `HomeModel` (all home state and intents), `ConnectionStatus` (title, detail, badge and action per state), `HomeView` (connected: header, `MacCard`, `SendCard` pill, `SendingCard`, `NowPlayingCard`, `ActionsCard`, grouped Recent Transfers; not connected: `ConnectionStateView`, one full-screen state). Cards are solid (`homeCard()` in Theme's Home section), not glass.
- `HaloPhone/Features/Launch/`: `HaloRing` (the icon's 8-segment ring, also the searching indicator in place of spinners) and `LaunchOverlay` (0.6 s: the launch ring runs a light round once, then shrinks into Home's status mark via `.launchTarget()`; a plain fade under Reduce Motion). The launch screen itself is `UILaunchScreen` in project.yml: colour `Ground` + image `LaunchMark` (vector PDFs, light and dark, same geometry as the icon and `HaloRing`).
- `HaloPhone/Features/Pairing/`, `Incoming/`, `Settings/`: each a model plus a view. Pairing has Halo's own keypad (no text field; the capsule is one VoiceOver element with Paste and Delete actions). Incoming is a fitted card (`haloFittedSheet()`).
- `HaloPhone/Features/FirstRun/`: the one-time Set Up Halo screen (`FirstRunGate` picks it or Home at app start; done flag UserDefaults `firstRunDone`; anyone with a paired Mac skips it). Its Allow Local Network step is the first `link.start()`, so iOS's Local Network alert comes after the explanation.
- The Start Timer sheet is `CustomTimerSheet` at the end of `Features/Home/ActionRows.swift`.
- `Shared/` (app and extension): `SendItem`, `SharedInbox` (the App Group folder), `ItemLoader` (NSItemProvider to `SendItem`).
- `HaloShare/ShareViewController.swift` + `ShareView.swift`: the "Send To Mac" share extension (a bottom card: item with size and thumbnail from `SendItem.thumbnail()`, the Mac, a status line, Done; it no longer closes by itself).
- `HaloPhoneTests/`: Swift Testing; models are tested through the mock with zero delays. The test scheme launches the host app with `-mock searching`, so it never knocks on a real Mac. `LiveLinkEndToEndTests.swift` runs only when `HALO_E2E_DIR` is set (below).

## Rules

- State is enums: one `ConnectionState`, one `HomeModel.Sheet`, one `Activity`, one phase per model. No Bool clusters. (Bools exist only where a system API demands a presentation binding.)
- Views and models know only `any LinkService`. Never import HaloLink outside `LiveLinkService.swift`.
- Text never truncates: wrap or stack. Tiles stack at accessibility sizes. Chrome (header buttons, transport buttons) is capped with `.dynamicTypeSize(...)`; content scales.
- Title Case labels, sentences for explanations, no em dashes, plain words.
- One accent, taken from the current artwork (same rule as the Mac's `Media.swift`); ink when there is none. Text on the accent uses `haloOnAccent`.
- Glass tinting, not overlays or opacity, changes how a glass surface looks: strokes and `.opacity` on glass did not show (tried).
- Model data types are `nonisolated`; anything called back by NSItemProvider or Photos stays in a `nonisolated` type so the callback is not assumed to be on the main actor.
- Received files go in `ReceivedFiles.directory` (Documents/Received), which the Files app shows under "Halo".

## Debug launch arguments (Debug builds only)

- No `-mock`: the real Mac (`LiveLinkService`).
- `-mock live|searching|pairing|connected|transferring|incoming|notFound|localNetworkDenied`: the fake Mac instead, and where it starts.
- `-screen settings|timer`: open that sheet at launch. `-pairingCode 000000`: type a code. `-scrollBottom YES`: start Home at Mac Actions.
- Home states: `-mock connected` (Mac card, Send pill, remote, actions), `-mock transferring` (Sending card), `-mock searching|notFound|localNetworkDenied|pairing` (the full-screen state; Lose Connection in the ladybug menu for Connection Lost).
- `-splash hold`: keep the launch ring on screen (the in-app copy of the launch image) for a screenshot.
- First run: `-firstRun YES` shows the setup screen (`-mock` runs skip it unless forced; `-firstRun NO` skips it), `-firstRunStep 1|2|3` starts on that step (3 starts looking for the Mac). Try it with `-mock live -firstRun YES`.
- Pairing: `-mock pairing` (keypad), add `-pairingCode 000000` for the wrong-code state, `-pairingCode 123456` for paired.
- Incoming: `-mock incoming` (arrives, then the Arrival Card); add `-incomingProgress 0.67` to hold it at 67% receiving.
- Timer: `-mock connected -screen timer`. Settings: `-mock connected -screen settings` (accessibility frame: set the simulator's text size to an accessibility size).
- The ladybug button in the header (Debug only) triggers incoming files, failures and forget. `-screenshots YES` hides it for marketing shots.

## How the link is wired

- `project.yml`: `packages: HaloLink: path: ../Link`, and `- package: HaloLink` on the app target. Regenerate with xcodegen.
- Pairing keys: `KeychainPairingStore(service: "$(HALO_ID_PREFIX).link", accessGroup: "group.$(HALO_ID_PREFIX).phone")`. An App Group id works as a keychain access group, so no extra entitlement; the share extension can read the keys. Device id: UserDefaults `linkDeviceID`. The paired Mac: `pairedMacName`, `pairedMacID`.
- Finding the Mac: `start()` browses; a paired Mac connects by itself. A Mac never paired (or one that forgot this phone) is "knocked": the phone connects so the Mac can show a code, and `state` becomes `.pairing`. If the Mac has pairing closed the header says Pair On Your Mac (`.failed(.pairingClosed)`) and the phone knocks again every 3 s. Nothing after 10 s: `.failed(.macNotFound)` while still browsing. Local Network off: `.failed(.localNetworkDenied)` (HaloLink reports the browser's policy denial).
- A wrong code throws `LinkError.wrongCode` and the phone knocks again at once, so the Mac shows a fresh code.
- Coming back to the front (`didBecomeActive`) starts looking again; iOS drops the connection in the background.
- Sending: items queue as `.waiting` and go one at a time, oldest first, whenever connected; progress comes from HaloLink's transfer events. Share extension items are still queued in the App Group inbox and sent by the app when it comes to the front and on every connect (`HomeModel.drainInbox`).
- Receiving: HaloLink writes straight into `ReceivedFiles.directory` (unfinished files wait in its hidden `.partial` folder and resume). The transfer appears on its first byte; `.done` lands 0.3 s after the verified file so the incoming sheet always sees it unfinished. `IncomingModel` then applies the Save To setting.
- Clipboard: the phone's is read only on the tap (`readClipboard`, swappable in tests). The Mac's comes back as a reply to a request; an empty text means the Mac's clipboard is empty. The Mac asking for the phone's clipboard is answered only while the app is in front.
- Media: commands wait for the Mac's answer; `LinkError.rejected` when it declines (nothing playing). Volume drags coalesce: one send out, only the newest value waits. `nowPlaying` comes only from the Mac's pushes; the position moves on locally each second while playing.
- Actions: lock, timer and Focus wait for the Mac's answer. The Mac cannot switch Focus (no public API), so Focus is always declined today.
- `forgetMac()` deletes this phone's key and looks again; the Mac keeps its key until it pairs this phone anew or is told Forget.

## End-to-end check (no real Mac UI touched)

```sh
DIR=$(mktemp -d)
(cd ../Mac && swift build && .build/debug/Halo --link-check "$DIR" > "$DIR/log.txt") &   # headless link, pairing open, own pasteboard, keys in memory
TEST_RUNNER_HALO_E2E_DIR="$DIR" xcodebuild -project HaloPhone.xcodeproj \
  -scheme HaloPhone -destination "id=$SIM" test -only-testing:HaloPhoneTests/LiveLinkEndToEnd > build/e2e.log 2>&1; echo $?
pkill -TERM -f -- "--link-check"; cat "$DIR/log.txt"                                      # what the Mac side received
```

It pairs with the code the Mac side writes to `$DIR/code`, sends a file and text each way, the clipboard each way, play/pause (declined: nothing plays headless), volume (set to its current level), a timer and Focus (declined). Never lock. Restart `--link-check` for each run: pairing closes once a phone pairs.

## Trying it on a real iPhone

1. Signing: in Xcode, set your team on the HaloPhone and HaloShare targets (or put `DEVELOPMENT_TEAM = <team id>` in `Config/Local.xcconfig`). Automatic signing registers the App Group. Turn on Developer Mode on the phone.
2. Mac: Halo must be a build with the link (`../Mac/build.sh`, then quit the old Halo and open `build/Halo.app`, or `./build.sh --install`). macOS asks once to let Halo use the local network: Allow.
3. Mac: right-click the notch, Pair iPhone. Pairing stays open 2 minutes.
4. iPhone (same Wi-Fi): run Halo from Xcode. iOS asks for Local Network: Allow (if it was denied, the header says Local Network Is Off and offers Settings). The pairing sheet opens; type the code from the notch.
5. Try: a photo from Send, Send Clipboard, Get Mac Clipboard, play/pause and volume, a timer. Hover a file in the Mac's tray and press the iPhone arrow to send it back.

## Not done yet

- App icon (the asset slot is empty), string catalog, signing team.
- The share extension does not send by itself; it queues for the app (the shared Keychain store is ready if that changes).
- Not run on a real iPhone yet; the Local Network prompt and Photos saving of a received photo are unchecked.
- Hand-drawn glyphs: icons are SF Symbols for now.
- Not exercised on screen: the share extension, Photos / Files pickers, drop, paste, Save To Photos, Save To Files export, swipe to delete, See All.
