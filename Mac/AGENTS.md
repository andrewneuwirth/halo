# AGENTS.md: Halo

Halo, a notch app for macOS, built on the newi tools design system (MacToolsKit's tokens in the Kit repo). `docs/SPEC.md` is the source of truth for geometry, the state machine, the module contract and who owns which file: read it before changing anything. Keep this small and solid.

## Identity

- Bundle id `app.newitools.Halo` (build.sh writes it; override in the gitignored `config.local.env`, see `config.example.env`). Queue labels, the aggregate device and pasteboards use `app.newitools.halo.*`; distributed notification `app.newitools.halo.duck` (in: another app is about to duck the volume, so the HUD skips it); LaunchAgent `app.newitools.halo.keepawake-backstop`.
- `PREVIOUS_BUNDLE_ID` in `config.local.env` → Info.plist `HaloPreviousBundleID` → `Migration.swift`: its UserDefaults domain is copied once into the new one (never overwriting, `migratedFrom` marks it), the Keychain service stays `<previous id>.link` (otherwise `app.newitools.halo.link`), and the old-label backstop agent is unloaded and removed after the new one loads. Application Support/Halo and the logs keep their names.

## Stack

- Swift 6.2 tools, Swift 5 language mode, SwiftPM, macOS 26. One AppKit panel hosting SwiftUI. Depends on `../../Kit` (MacToolsKit: tokens, login item) and `../Link` (the iPhone link). Optional: the private folder (see "Private modules" below).
- `main.swift`: app start, launch order, `--self-check`.
- `Theme.swift`: `HaloMotion` and `HaloType`, the only motion timings and font sizes.
- `Geometry.swift`: `NotchGeometry` (which screen, how big the notch is), `HaloMetrics` (every derived size), `NotchShape`.
- `Module.swift`: the `HaloModule` contract, `ModuleRegistry`, `HaloContext`.
- `NotchController.swift`: `NotchState`, the one enum that is the notch, and every transition.
- `NotchPanel.swift`: `NotchPanels` (one fixed transparent window per screen, the mouse and scroll monitors, screen and fullscreen watching, the notepad's keyboard hand-off, Control-Shift-L to hide or show every panel, `SwipeSkip`), `NotchPanel`, `PanelPlace`, file drop, right-click menu.
- `NotchView.swift`: the shape, wings, flash pill, expanded shell with tabs, drop overlay.
- `Components.swift`: `HaloRing`, `HaloIconButton`, `HaloChip`, `HaloEmptyState`.
- `Support.swift`: `HaloPaths`, `Shell`.
- `Modules/`: one file per feature, plus `Media.swift` (the shared Now Playing service, and `PlayerScript`: shuffle/repeat of Music and Spotify by AppleScript) and `Focus.swift`.
- `Modules/Notes.swift`: the notepad tab (`TypingModule`: the panel becomes key while it is open), its Control-Option-Command-N shortcut (Carbon hot key, no grant).
- `Modules/HUD.swift`: `HUDModule` (no tab): volume/brightness keys through an event tap, the HUD flash, any volume or mute change from any source, `OSDGuard` (pauses/resumes OSDUIHelper), `Brightness` (DisplayServices by dlopen), the colour picker.
- `Modules/DDC.swift`: external monitor brightness over DDC/CI (`DDC`: IOAVService by `dlsym`, monitor matching, VCP 0x10 read/write; `MonitorBrightness`: the shared per-monitor levels, coalesced writes, `--ddc-check`).
- `Modules/AppVolume.swift`: per-app volume (`AppVolume`, `AppTap`: CoreAudio process taps), shown on the Devices tab's second page. `AudioDevices` (shared CoreAudio helpers).
- `Modules/Controls.swift`: the Controls tab: volume and brightness sliders, and the right-click menu's items drawn as switches, a Keep Awake pop-up and chips (`appSettings()` and `moduleSettings()` in `NotchPanel.swift` feed both).
- `LockLayer.swift`: the lock screen layer (a status line under the system clock: battery, headphones, AQI, temperature, sunrise/sunset, timer; a compact Now Playing card with working buttons), never-key panels per screen, shown through `HaloLockScreen` while locked (docs/LOCKSCREEN.md). `--lock-check <folder>` renders it to PNGs and runs a real invisible show/hide cycle. Log: `~/Library/Logs/Halo/LockScreen.log`.
- `LockScreen/LockSpace.swift` (target `HaloLockScreen`): the private Space above the lock screen. `Sources/HaloLockProbe/`: the stage-1 probe, kept working.
- `Modules/Agents.swift`: `AgentsModule` (no tab): Claude Code and Codex alerts from `~/.agent-notify/notify.sh` (replaces AgentNotify's banner window; see "Agent alerts" below). `AgentInbox`: the inbox file format and `clean()` (strips `:::name{…}` directives, markdown, code fences, HTML tags).
- `Modules/KeepAwake.swift`: `KeepAwakeModule` (no tab): IOKit idle-sleep assertion, cup in the wings while on (with a lid badge while Closed Lid holds).
- `Modules/ClosedLid.swift`: Keep Awake's Closed Lid option: `sudo -n /usr/bin/pmset -a disablesleep 1|0` (only those two commands, through a NOPASSWD sudoers rule the person adds (`Modules/ClosedLidGuide.swift` shows how, in `/etc/sudoers.d/halo-closed-lid`); never a password prompt, never a sudoers write), the journal, the watchdog, the backstop script and launch agent, the battery guard. See "Closed Lid" below.
- `Link/Link.swift`: `LinkModule`, the iPhone companion's Mac side (`HaloLinkHost`). No tab (`showsTab = false`: the strip holds six); it shows as a flash pill and opens on itself. `SystemVolume` (CoreAudio output volume). `Link/LinkCheck.swift`: `--link-check`, the same module headless for the end-to-end test.
- `Vendor/mediaremote-adapter/`: upstream at commit 14eed93 (BSD 3-Clause), built by `build.sh` with cmake into `build/adapter/` and bundled (framework, perl script, licence text), never linked. `Media.swift` runs it as a perl child (`stream`), starts it again if it dies (2 s, then every 60 s while it keeps dying), and sends commands as one-shot processes. The stream is read, and artwork shrunk to 256 px, off the main thread.
- `Modules/Lights.swift`: the Lights tab: the keyboard backlight row (`KeyboardLight`), and above it a row per shown `LightsSource` (private folder only); with neither, `No Keyboard Light`.
- `Modules/Updates.swift`: `UpdatesModule` (no tab): app and tool updates in their own window (`openWindow`, from the right-click menu's `Updates`), not the notch. Daily check (hourly wake, checks when a day old), a system notification on new ones, optional `Install Updates Automatically` (skips open apps; App Store items only open their page). `Modules/UpdateEngine.swift`: finding (Homebrew formulae/casks, npm globals, Sparkle feeds, Apple's lookup for App Store apps; apps a cask owns go through Homebrew only, and a cask whose app already updated itself is dropped), installing, and for Sparkle the checks: EdDSA signature against the app's `SUPublicEDKey`, same Team ID, `codesign --verify` + `spctl` (notarized), macOS minimum + CPU, newer; the old app is moved to `~/Library/Application Support/Halo/Updates/Backups/<bundle id>/` and put back if the in-place check fails. `Version`: Sparkle-style comparison. Not covered: Electron/Squirrel updaters, feeds set only at run time, `.pkg` downloads, apps outside `/Applications` and `~/Applications`.
- `Customize.swift`: each `ModuleID`'s name, symbol, one-line detail and `hasTab` (must match `showsTab`), `Onboarding` (who is new), `CustomizeStore`. `CustomizeUI.swift`: the Customize window (right-click → Customize Halo…: Modules, Permissions, Shortcuts, iPhone, About), the first-launch walkthrough (welcome, modules, permissions, shortcuts, iPhone, done; only when `Onboarding.isNewUser`: no `onboarded`, no `lastModule`, no `migratedFrom`), drawn module art, and `--customize-preview <folder>` (PNGs offscreen, light and dark, fake data).
- `ModuleRegistry` (in `Module.swift`): `all` modules, `order` (UserDefaults `modules.order`, the tab order) and `off` (`modules.off`). `modules` is the running ones in order. `setOn` stops a module (`disable()`, default `stop()`; Keep Awake also turns itself off) or starts it again, live; every module's `stop()` must undo its `start()` so it can start again. Agents, HUD and Lock Screen are `SelfSwitching`: they always start, and Customize flips their older keys (`agentAlerts`, `hudKeys`, `lockScreenWidgets`). `ModuleID` is a struct: the built-in ids plus any a private module adds (`ModuleID.add`, with its `ModuleInfo`; `card: true` puts it in `ModuleID.cards`, the flashes that grow a card and show over fullscreen). The Now Playing reader runs only while Now Playing, Lyrics, the iPhone link or the lock screen is on. Someone new starts with Updates and agent alerts off (`offForNewUsers`).
- `Modules/LockScreen.swift`: `LockScreenModule`, the lock layer as a module (no tab).
- `Halo.entitlements`: the Location entitlement, Apple Events, and `device.audio-input` (per-app volume's process taps). The hardened runtime refuses Location without it, silently: no prompt and the Weather page stays on `Loading Weather`.

## Commands

```sh
swift build              # compile check
swift run Halo --self-check   # pure-logic checks, prints "self-check ok"
.build/debug/Halo --customize-preview <folder>   # Customize + walkthrough PNGs, offscreen, fake data
.build/debug/Halo --link-check <folder>   # the iPhone link alone, headless; see ../Phone/AGENTS.md "End-to-end check"
.build/debug/Halo --closed-lid-check script <folder>   # backstop script vs temp journals, mock pmset: no real change
.build/debug/Halo --closed-lid-check on-off|hang        # REAL disablesleep: on then off, or on then wait for kill -9
./build.sh               # build/Halo.app
./build.sh --install     # replace /Applications/Halo.app and relaunch: only when the owner asks
./build.sh --release     # Developer ID + hardened runtime + timestamp, ignores config.local.env; then ../../Kit/tools/release-app.sh build/Halo.app dist
build/Halo.app/Contents/MacOS/Halo --lock-check "$PWD/docs/screens"   # lock layer PNGs + invisible Space cycle (needs the bundle for Now Playing)
swift run HaloLockProbe --self-check   # the stage-1 probe
.build/debug/Halo --osd-check quit|crash|hang   # pauses OSDUIHelper then leaves that way; ps must show it back in S
.build/debug/Halo --ddc-check   # REAL external monitor brightness: reads, drags within 2 steps, reads back, restores
.build/debug/Halo --updates-check     # every update found, installs nothing
.build/debug/Halo --updates-window    # the Updates window alone (no notch, no other module)
.build/debug/Halo --updates-sparkle-check /Applications/<App>.app <folder>   # a Sparkle update end to end on a COPY in <folder>
open -a /Applications/Halo.app --args --open notes   # launch open on a page (any ModuleID raw value, or customize for the Customize window), for screenshots
build/Halo.app/Contents/MacOS/Halo --demo <folder> --open tray   # screenshots: tray.json, notes.json, weather.json and agent-inbox/ read from <folder>, a sample track in Now Playing (quit the running Halo first)
```

## What differs from `docs/SPEC.md`

- `Waveform` takes an optional `height:` and `eased:` (false in the wing: 12 steps a second). It is a Core Animation keyframe loop on layers (`WaveBars`), not a `TimelineView`: SwiftUI is not touched while it moves.
- Devices also flashes on disconnect and shows `Plugged In`; a lone ring has no name under it.
- Artwork fallback cleans browser titles first (`Media.cleanTitle`: drops `Artist - `, `(Official Video)`-style brackets, `| ...`, `ft.`) and matches cleaned names; a browser track with no iTunes hit then takes the YouTube results page's first video with the same cleaned title naming the artist (title or channel), `hqdefault.jpg` cropped square. Hits and misses (30 min) are kept per key in memory. Test: `.build/debug/Halo --art-check <title> <artist> <folder>`.
- A line for the same track without duration or position (Zen sends them only now and then) keeps the last ones and runs on (`Media.carried`).
- Lyrics drops a trailing ` - Topic` from the artist (YouTube's auto-generated channels) before the lookup.
- The expanded shell does not clip the module content, so the artwork glow reaches the margin; the notch shape clips everything.
- Timelines that must pause use `.animation(minimumInterval:paused:)`, not `.periodic`.

## Checking it on screen

- Canopy runs in the same notch at the same window level. With music playing it opens on hover, covers Halo and takes clicks in the middle of the notch. Capture Halo alone with `screencapture -x -o -l <Halo window id>`, and enter from the outer edge of Halo's left wing to open Halo without opening Canopy.
- Tabs and buttons have accessibility labels, so `AXPress` reaches them when a click cannot.
- The hit rect reaches one point above the screen: a pointer pushed against the top edge reports `y == screenFrame.maxY`. Test hover and tabs with the pointer at the very top, not a few points below.
- A file drag opens the drop target only within 120 pt beside and 60 pt below the notch (`HaloMetrics.dragGuard`).
- Focus needs Full Disk Access (granted by hand); Weather needs Location (one prompt on first opening the tab).
- Grants added with the 2026-11-12 features: Automation for Music and for Spotify (a prompt each, the first time one is the source), Accessibility (right-click → Allow Accessibility For The HUD), Screen & System Audio Recording (a prompt the first time an app is turned down).
- Halo shows on every screen: the screen the pointer is on shows the state; others rest as a bare notch (a drawn one on an external display, hidden there over fullscreen).

## The iPhone link (`Link/Link.swift`)

- Pairing is closed by default (`acceptsNewDevices = false`). Right-click the notch: `Pair iPhone` opens it for 2 minutes and opens the notch on the link page; `Stop Pairing`; `Forget <phone>` while one is connected. When a phone asks, the code holds the wide pill (`.urgent`) and the page shows it large. Pairing closes once a phone pairs.
- Files from the phone land in `~/Downloads` (unfinished ones in its hidden `.partial`, so a cut transfer resumes) and join the tray through `FileDropReceiver`, like a drop. Text and non-web links from the phone go on the Mac clipboard; web links open in the browser.
- Clipboard: the phone's clipboard is written to the general pasteboard; a request is answered with the pasteboard's text, link or image (empty text when there is none).
- Now Playing is pushed on every change of `Media` (track, play state, seek, artwork), never on a clock, with the 256 px artwork as JPEG and the output volume. Volume changed with the keys is only sent with the next change.
- Requests: media commands go through `Media.send` (declined when nothing plays); volume through CoreAudio; lock through login.framework's `SACLockScreenImmediate` (dlsym, the menu bar's Lock Screen); timer through `TimerStarter` (the notch timer; the phone's label is dropped); Focus is declined, because Halo only reads Focus and macOS has no public call to switch it.
- Tray tiles get an iPhone arrow on hover while a phone is connected: Send to iPhone. Folders are not offered.
- Grants: Local Network (one macOS prompt the first time Halo listens), Downloads (one prompt the first time a file arrives). Keychain: `<prefix>.link` (see Identity), one key per phone id.

## Where data lives

- UserDefaults `hudKeys` (Bool, default true): the volume/brightness HUD. `monitorBrightness`: `[vendor-model-serial: 0...1]`, each external monitor's last written level (used when a DDC read fails). `lockScreenWidgets` (default true). `lastColour`: the last picked hex.
- `~/Library/Logs/Halo/`: `LockScreen.log` (each lock/unlock, panel visibility timing, leftovers check), `HUD.log` (tap installed/failed, grant changes, brightness keys seen and on which display, DDC reads, unanswered monitors, failed writes). `lyricsUnderNotch` (default true). `awakeUntil` (epoch; 0 = indefinitely; absent = off), `awakeDisplay`.
- UserDefaults `awakeClosedLid` (Bool): the Closed Lid option. `~/Library/Application Support/Halo/keepawake.json` (`{pid, until}`, present only while Halo holds disablesleep 1), `keepawake-backstop.sh`; `~/Library/LaunchAgents/app.newitools.halo.keepawake-backstop.plist` (the agent under the previous id's label is removed once the new one loads); log `~/Library/Logs/Halo/KeepAwake.log`.
- UserDefaults `updates.lastChecked` (Date), `updates.autoInstall` (Bool, default off). Log `~/Library/Logs/Halo/Updates.log` (failed installs).
- UserDefaults `agentAlerts` (Bool, default true). `~/Library/Application Support/Halo/agent-inbox/`: notify.sh's hand-off files, removed as read.
- UserDefaults `linkDeviceID`: this Mac's id on the iPhone link. `lastModule`: the tab last opened. `timerEnd`, `timerTotal`, `timerRemaining`: the timer. `weatherCity`: optional manual city (`defaults write app.newitools.Halo weatherCity "Cupertino"`).
- `~/Library/Application Support/Halo/`: `weather.json`, `tray.json`, `notes.json` (newest first, blank notes dropped).
- Per-app volume levels are memory only: quitting Halo gives every app its own sound back.
- `~/Library/Caches/<bundle id>/lyrics/`: lyric hits.

## Private modules (`Sources/Halo/Private`, gitignored)

- A developer can compile their own modules into Halo without them being in this repo: make `Sources/Halo/Private` a symlink to a folder inside another local SwiftPM package. `Package.swift` then compiles that folder into the Halo target with `HALO_PRIVATE` defined and links the package's product named after its folder. The folder defines `@MainActor func privateModules() -> [any HaloModule]` (appended after the built-in modules in `main.swift`) and registers each id with `ModuleID.add`. An optional `bundle.sh` in it is sourced by `build.sh` after `Info.plist` is copied (usage strings; set `ENTITLEMENTS` to add entitlements).
- Generic hooks for such a folder, set in `privateModules()` before any module starts (none names a private feature): `LightsModule.sources` (`LightsSource`: a row on the Lights tab, its menu items on the Lights card in Customize and the right-click menu, its self-check run in the Lights module's), `CustomizeExtras.permissions` (Permissions page rows while their module is on) and `.automation` (an Automation section on the Shortcuts page: distributed notifications), `HUDModule.lastDuck` (an in-process duck time the HUD skips, beside `app.newitools.halo.duck`), `MenuAction.offControls`, `ModuleID.add`.
- Without the symlink Halo builds exactly as published. SwiftPM caches the evaluated manifest per checkout, so after adding or removing the link run `swift package purge-cache` before building. Check the public build in a fresh clone (`git clone -b <branch> . /tmp/halo-public`, with `../../Kit` beside it or fetched), and the private one here, with the self-check each time.

## Agent alerts (`Modules/Agents.swift`)

- Hand-off: the AgentNotify hooks (`~/.claude/settings.json`, `~/.codex/config.toml`/`hooks.json`, untouched) call `~/.agent-notify/notify.sh`, which writes one JSON file per event into `~/Library/Application Support/Halo/agent-inbox/` (written as `.tmp`, renamed to `.json`). Halo watches the folder with a `DispatchSource` (no polling) and claims a file by deleting it. A file still there after 3 s is taken back by notify.sh, which then shows the old `~/.agent-notify/bin/agent-banner` window; with Halo not running it shows the banner at once. So an alert is never lost or doubled.
- Payload: `{kind, state, project, detail, elapsed, sound, meta: [chip], onClick, session, duration}`; `{clear: session}` on a new prompt removes that session's alerts. Files older than 60 s are dropped.
- Display: the module is `.urgent` while any alert is up, so the flash pill holds and grows a card (`HaloMetrics.alertBody`): kind, project, state, two lines of summary, elapsed, chips, `+N More`. Shown over fullscreen too (`NotchLogic.rest`). Done/failed leave after `duration` (default `HaloMotion.alertHold`, 8 s), never while the list is open (hover); waiting stays until clicked or the session goes on. Hover opens the list; a row click runs its AppleScript through `osascript` (Automation prompt for Terminal/iTerm the first time) and dismisses it.
- Settings: `Agent Alerts` (UserDefaults `agentAlerts`, default on; off = Halo stops reading the inbox, so alerts fall back to the banner) and `Test Alert`. Test the hand-off: `~/.agent-notify/notify.sh test`; the fallback: `AGENT_NOTIFY_HALO=off ~/.agent-notify/notify.sh test`.

## Closed Lid (`Modules/ClosedLid.swift`)

The risk is a Mac that never sleeps again. Rules:
- The journal is written atomically BEFORE `disablesleep 1`, and removed only after `disablesleep 0` succeeded. Without a journal nothing touches sleep, so another app's setting (Insomnia) is never undone.
- Ways back to 0: Halo (Keep Awake off, Closed Lid off, timer end, quit or SIGTERM: `stop()` waits on the queue); the watchdog (a `/bin/sh` child reading a pipe only Halo holds, runs the script with `--gone <pid>` the moment Halo dies in any way, SIGKILL and crashes included); the launch agent (RunAtLoad + every 60 s: restores when the journal's pid is not a running Halo or its end passed, and retries a failed command); Halo's launch (undoes any leftover journal first).
- No signal handler does work: fork/exec of sudo is not async-signal-safe, and the pipe closing needs no code in the dying process.
- `sudo -n` refused: the option turns itself off and reads `Closed Lid Needs Setup…`; that item, the page's `Set Up Closed Lid…` chip and Keep Awake's `Closed Lid Setup…` open the guide window (`ClosedLidGuide`: what it does, the `visudo` steps with this user's name in the rule, undo, risks; its button turns Closed Lid and Keep Awake on). Its rule must stay exactly the two commands `ClosedLid.pmset` runs (self-checked). On battery below 20% (`ClosedLid.batteryFloor`) it turns off and flashes `Closed Lid Off: Low Battery`.
- The menu shows what `pmset -g` says: `System Sleep: Normal`, `Off With Lid Closed` (Halo's) or `Off By Another App`.
- If another app also sets disablesleep, Halo turning Closed Lid off sets it back to 0 under that app. Test only with `HALO_PMSET_CMD` (mock) except the one real on/off and kill -9 check, and leave SleepDisabled as found.

## Rules

- The window frame never animates and never changes with state: all motion is SwiftUI inside it.
- The notch is one `NotchState` and one pending `Task`. No Bool flags, no generation counters.
- Public API only: no SkyLight/CGS, no status item. Exceptions, each asked for by the owner and scoped:
  - `Sources/Halo/LockScreen` (target `HaloLockScreen`) uses SkyLight's private Space calls, looked up at run time, for the lock screen layer (docs/LOCKSCREEN.md). Nothing else may import SkyLight; a missing symbol turns the layer off silently;
  - the iPhone's Lock action calls login.framework's `SACLockScreenImmediate`, looked up at run time;
  - the HUD (`HUD.swift`) uses Accessibility for one event tap on system-defined events only (the media keys, never typing), DisplayServices brightness by `dlopen`, and pauses OSDUIHelper with SIGSTOP. Without Accessibility it does nothing. OSDUIHelper must always come back: `OSDGuard` resumes it on quit (`willTerminate`, `atexit`), crash signals, a watchdog shell that outlives a SIGKILL, sleep, screen lock, session switch, the setting going off and Accessibility being withdrawn. Test with `--osd-check` after touching it;
  - external monitor brightness (`Modules/DDC.swift`) uses IOKit's private IOAVService (`IOAVServiceCreateWithService`, `IOAVServiceReadI2C`, `IOAVServiceWriteI2C`), looked up by `dlsym`, only for DDC/CI VCP 0x10 (luminance) at I2C address 0x37 on a `DCPAVServiceProxy` whose `Location` is `External`. A missing symbol turns external brightness off. Never software dimming (gamma) on the owner's OLED. Test with `--ddc-check` (changes the level by at most 2 steps and restores it);
  - the keyboard backlight (`Modules/KeyboardLight.swift`) uses CoreBrightness's private `KeyboardBrightnessClient` (`copyKeyboardBacklightIDs`, `brightnessForKeyboard:`, `setBrightness:forKeyboard:`), loaded by `dlopen` and looked up at run time; missing, the Lights tab's Keyboard row is not shown;
  - per-app volume reads TCC's audio-capture preflight (`TCCAccessPreflight`/`TCCAccessRequest`) and libsystem's `responsibility_get_pid_responsible_for_pid`, both looked up at run time and failing safe.
- Nothing ticks while collapsed except what is drawn: per-frame motion is Core Animation (waveform, timer ring), countdown digits are `Text(timerInterval:)`, the lyric caption sleeps until the next line.
- A module never touches the panel or another module's types; it reaches the rest through `HaloContext`.
- Colours, radii, spacing and motion come from MacToolsKit, never literals. Font sizes and timings live only in `Theme.swift`, notch sizes only in `Geometry.swift`.
- No em dashes in UI text. Title Case labels.
