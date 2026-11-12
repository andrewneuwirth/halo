# Lock Screen Layer

Stage 1 (proven 2026-11-12, macOS 27.0.1): a window of ours can be drawn above the macOS lock screen.
Stage 2 (built 2026-11-12, waiting on the owner's lock test): Halo's widgets on the lock screen, in the main app.

This is the one place Halo breaks its "public API only" rule (AGENTS.md). The private calls are kept in their own
target, `HaloLockScreen` (`Sources/Halo/LockScreen/`); Halo's side (`Sources/Halo/LockLayer.swift`) is public API.

## How It Works

The lock screen is a Space of its own, at absolute level 300. A normal window, at any window level, lives in a user
Space below it, so it is hidden while locked. The trick:

1. `SLSSpaceCreate` makes a private Space for our connection, `SLSShowSpaces` shows it. It sits at level 0.
2. On lock, `SLSSpaceSetAbsoluteLevel(space, 400)` lifts it above the lock screen (400 is the level macOS uses for
   notifications over the lock screen), and `SLSSpaceAddWindowsAndRemoveFromSpaces` moves our panel into it.
3. On unlock, the panel is ordered out first, then `SLSRemoveWindowsFromSpaces` takes it out and the Space drops
   back to level 0.
4. On quit, `SLSHideSpaces` and `SLSSpaceDestroy` remove the Space.

Lock and unlock come from the distributed notifications `com.apple.screenIsLocked` and `com.apple.screenIsUnlocked`.
At start, `CGSessionCopyCurrentDictionary()["CGSSessionScreenIsLocked"]` says whether we are already locked.

Canopy uses the same technique (checked in its binary: the same calls resolved with `dlsym`, level 400 on show and 0
on hide). Open-source SkyLightWindow does the same.

## Types (`LockSpace.swift`)

- `LockLayerState`: `unavailable(reason)`, `ready`, `shown`, `hidden`.
- `SkyLight` (internal): the private functions, resolved with `dlopen`/`dlsym`, `SLS` name first, `CGS` alias second.
- `LockSpace`: owns the Space. `show(window)`, `hide(window)`, `teardown()`, `spaces(of:)` for diagnostics.
  `show` and `hide` do nothing in the wrong state, so repeated notifications are harmless.
- `LockMonitor`: calls back with `.locked` / `.unlocked`; `LockMonitor.current` reads the session dictionary.

The panel itself is the caller's: borderless, non-activating, `ignoresMouseEvents`, `canBecomeKey` and
`canBecomeMain` false, so it can never take focus or a click from the password field.

## Private API And What Can Break

Private, from SkyLight: `SLSMainConnectionID`, `SLSSpaceCreate`, `SLSSpaceDestroy`, `SLSSpaceSetAbsoluteLevel`,
`SLSShowSpaces`, `SLSHideSpaces`, `SLSSpaceAddWindowsAndRemoveFromSpaces`, `SLSRemoveWindowsFromSpaces`,
`SLSCopySpacesForWindows` (diagnostics only, optional).
Undocumented but public: the `CGSSessionScreenIsLocked` key and the two `com.apple.screenIs…` notifications.

Likely breakage on an OS update: a symbol renamed or removed; a signature change (these are declared from yabai's
headers, not Apple's); the lock screen moving to a higher level than 400; WindowServer refusing private Spaces from
non-system apps. Their return values are not trusted (`SLSShowSpaces` returned `0xB0000000` on success on
macOS 27.0.1), so every call is treated as void.

## Failure Behaviour

If SkyLight or any required symbol is missing, or `SLSSpaceCreate` returns 0, `LockSpace` starts in
`.unavailable(reason)` and every call is a no-op: the feature is silently off, nothing crashes, the reason is logged.
A signature change that resolves but misbehaves cannot be caught this way; the probe's log is how to spot it.

Nothing may remain on the desktop after unlock (LESSONS.md): `hide` orders the window out before touching the
Space, and the probe logs our on-screen windows one second after every unlock (must be `[]`).

## Running The Probe

The probe is a separate executable. It does not touch the running Halo.

```sh
cd ~/Developer/Mac-Tools/Halo/Mac
swift run HaloLockProbe --self-check   # optional: no locking, invisible, prints "self-check ok"
swift run HaloLockProbe                # leave this Terminal running
```

1. Wait for `waiting: lock with Control-Command-Q` in Terminal.
2. Lock with Control-Command-Q.
3. Look near the top centre of the lock screen for a rounded glass card with the time and "Halo Lock Layer Test".
   It ignores the mouse and keyboard; the password field and Touch ID work as usual.
4. Unlock. The card must be gone, from the lock screen and the desktop.
5. Optional: repeat lock and unlock (it quits itself after 3 cycles or 10 minutes; Control-C quits it too).
6. Send `~/Library/Logs/HaloLockProbe.log` (it appends; delete it first for a clean run).

What the log says after a lock: `lock detected`, `level set 400; window added`, then `visible=true` and
`server: onscreen=true`, and the same `2 s later`. After unlock: `window removed`, `after unlock, our on-screen
windows: []`. Also say whether you saw the card: the log alone cannot prove it was drawn above the lock screen.

## Stage 2: The Widgets (`LockLayer.swift`)

- `LockLayer`, owned by `AppDelegate` (started after the modules, stopped first in `applicationWillTerminate`). Not a
  module: it reads the existing models (`Media`; `WeatherModule.reading`, `DevicesModule.battery`, `TimerModule.state`
  through the registry) and owns no data source, poller or timer of its own.
- On lock: one `LockPanel` per `NSScreen`, all moved into the one `LockSpace` (`show([NSWindow])`). The Space is
  created at launch so a lock only raises it. On unlock, display sleep or quit: `hide` (ordered out first), panels
  closed, and 1 s later a check that none of their window ids is still on screen; if one is, the layer turns itself off
  until Halo restarts. Display wake while still locked shows them again.
- Layout (owner's redesign, 2026-11-12; the system date and clock stay as they are, no clock of ours):
  - Status line, one panel per screen, mouse-transparent, `LockMetrics.status` (top at 25% of the height, just under
    the system clock): white SF Symbol + value with a soft shadow, no background. Laptop battery, headphones battery
    (Bluetooth output only, from Devices), `AQI 154 Unhealthy` (Open-Meteo air quality, fetched with the weather),
    temperature with the condition symbol, the next sunrise or sunset, and a timer while one is set.
  - Now Playing card, one panel per screen exactly the card's size (`LockMetrics.card`: 260 x 140, centred at 65% of
    the height, above the user picture and password field): glass; artwork, title, artist, waveform glyph; a thin
    progress bar (one Core Animation run to the end, a click seeks) with elapsed and `-remaining` (system-driven
    `Text(timerInterval:)`); shuffle (Music and Spotify only), previous, play/pause, next, and the current output
    (display only). Empty while nothing plays.
- Panels: borderless, non-activating, `canBecomeKey`/`canBecomeMain` false, `acceptsFirstMouse` true, level
  `CGShieldingWindowLevel`. Only the card's panel takes clicks. Typing, Escape and Touch ID stay with the lock screen.
- Power: no per-frame SwiftUI; the clock ticks once a minute, the timer digits are the system's; panels leave on
  display sleep. Unlocked, the layer costs nothing but two notification observers and an empty Space at level 0.
- Setting: right-click → `Lock Screen Widgets`, or the Controls tab (UserDefaults `lockScreenWidgets`, default on),
  read at each lock. Failure: any missing SkyLight symbol or `SLSSpaceCreate` returning 0 leaves the layer off and logs
  `space: unavailable(...)`.
- Log: `~/Library/Logs/Halo/LockScreen.log`: `space: ready id=…` at launch; per lock `lock: N panel(s) [ids] shown;
  track=… weather=… battery=… timer=…`, then `panel <id> visible=true at +<ms> ms` from the occlusion notification
  (how long the panel took to appear); per unlock `unlock: panels removed` and `1 s after unlock, lock panels still on
  screen: []`; `display slept: panels removed`.
- Appearing sooner: the probe's card showed ~2 s after the lock notification, with the window server reporting the
  window "not in window list" right after the move. Stage 2 now draws the panels before ordering them in
  (`displayIfNeeded`) and logs the real delay per panel; if it is still ~2 s, the delay is the lock screen's own
  transition, and the next step would be to keep the panels prepared in the Space at level 0 (not tried: it would leave a
  window of ours in a shown Space on the desktop).

## Checking Without Locking

`build/Halo.app/Contents/MacOS/Halo --lock-check "$PWD/docs/screens"` starts only Weather, Devices, Timer and Media
(not the HUD tap or the link), renders the whole screen as `lockscreen-live.png` (the real data) and `lockscreen-timer.png`
(sample values fill what is missing: a track, a timer, AQI and sunset, headphones) over the desktop picture, then moves real panels (alpha 0) into a real Space and
back and checks nothing is left on screen. ImageRenderer draws nothing under `.glassEffect`, so the PNGs show the black
tint without the blur.

## Testing Stage 2 (the owner)

1. Halo running from /Applications, with something playing (Music, Spotify or a browser).
2. Optional clean log: `rm ~/Library/Logs/Halo/LockScreen.log` (it is recreated).
3. Lock with Control-Command-Q. Under the system clock: the status line. Lower middle: the Now Playing card.
4. Click previous, play/pause and next on the Now Playing card: the music must answer.
5. Then type the password (without clicking the field first) and unlock; once more with Touch ID. Both must work as
   usual; Escape must still clear or dismiss as usual.
6. After unlock nothing of Halo's must remain on the desktop.
7. Optional: lock, let the display sleep (or wait), wake, check the cards came back; unlock.
8. Send `~/Library/Logs/Halo/LockScreen.log`, and say how long the cards took to appear.

## Wiring Into Halo (done in stage 2)

- `Package.swift`: `HaloLockScreen` is a dependency of the `Halo` target.
- `main.swift` (`AppDelegate`): owns the `LockLayer`.
- `AGENTS.md`: the exception is listed under Rules. `docs/SPEC.md` 4.5 lists `LockScreen/` and `LockLayer.swift`.

## Plan: The Widget Row (stage 2 as planned; see "Stage 2" above for what was built)


Once the probe shows the card:

- One `LockScreenPanel` (the probe's panel, made a Halo type) hosting one SwiftUI row of glass cards, placed below the
  system clock, never over the centre or bottom where the user picture and password field sit.
- Cards, each reading an existing service, no new data sources:
  - Clock: date and time, a `TimelineView` at minute granularity.
  - Now Playing: from `Media` (artwork, title, artist, play/pause/next). Only shown while something plays.
    Buttons need mouse events, so this card alone gets a hit area; everything else stays click-through.
  - Weather: from the Weather module's `weather.json` snapshot.
  - Battery: `IOPSCopyPowerSourcesInfo`, charging state and percent.
- Tokens, fonts and motion from MacToolsKit and `Theme.swift`, as everywhere in Halo.
- Low power on the lock screen (LESSONS.md): no timelines while the display sleeps, minute-level clock, no waveform.
- Checks: nothing on the desktop after unlock, no blur seams on glass, multiple displays (lock screen on each),
  a settings toggle to turn the layer off.
