# Halo roadmap (owner decisions, 2026-11-12)

Milestones 1-2 (notch shell, Now Playing, lyrics, devices, weather, timer/Focus, tray) are in docs/SPEC.md.

## Done 2026-11-12 (features from the Atoll study, written from scratch)
- Shuffle and repeat with real state, Music and Spotify only (distributed notifications + AppleScript read/set).
- Per-app volume (process taps, only for apps turned down; Devices tab, second page).
- Volume/brightness HUD in the notch (event tap, OSDUIHelper guard), also for volume changes from any source.
- Every screen: a drawn notch on external displays; content follows the pointer; per-display fullscreen.
- Keep Awake, lyric line under the closed notch, tray AirDrop + Quick Look, colour picker, two-finger swipe to skip.
- Notes tab with a global shortcut (Control-Option-Command-N). Seven tabs: four left, three right (`tabsPerSide`).
- Timer ring on Core Animation (no SwiftUI tick).

## Next: player follow-up
- ~~Shuffle and repeat buttons~~ done (real state, see above).
- Keep previous / play-pause / next for every source. No 5-second skip variant for web video (owner prefers ours).
- Collapsed notch: compact waveform beside the notch.

## Later milestones
1. iPhone companion app + Mac receiver (first version, owner-picked). Wired 2026-11-12: `../Link`, `Link/Link.swift`, `../Phone`
   (LiveLinkService); proven end to end on the simulator, not yet on a real iPhone. Focus toggle is declined (no public API).
   - Send from anywhere: Share Sheet action "Send to Mac" (photos, files, links, text).
   - Both directions: drop on the Mac's tray to send to the phone (lands in Photos / Files).
   - Shared clipboard, triggered by a tap, both ways.
   - Mac remote: now playing with artwork, play/pause, next/previous, scrubber, volume.
   - Mac actions: lock the Mac, start a notch timer, toggle Focus.
   UI: iOS 26 Liquid Glass, same tokens as MacToolsKit. Own protocol over Bonjour on the local network
   (Canopy's wire format was not decoded and is not needed). Not in v1: scan to Mac, notes/voice memo,
   Live Activity / Control Center, proximity effect (no reliable hardware on Macs).
2. Per-app EQ and output picker (real waveform levels arrive here via the audio tap). Per-app volume is done; `AppTap` is where EQ would process.
3. Custom lock screen. Stage 1 (probe) proven 2026-11-12 on macOS 27.0.1. Stage 2 built 2026-11-12 (`LockLayer.swift`):
   clock, Now Playing with buttons, weather, battery, timer on every screen; right-click or Controls → Lock Screen Widgets.
   Waiting on the owner's lock test (docs/LOCKSCREEN.md "Testing Stage 2").

## Done 2026-11-12 (agent alerts, weather)
- AgentNotify merged: Claude Code / Codex alerts drop from the notch (`Agents.swift`); notify.sh hands off through an inbox folder and falls back to the old banner when Halo is down. Summaries are stripped of directive/markdown/HTML markup in both summarize.py and Halo.
- Weather refreshes in the background every 30 min, on wake and on lock (lock screen values were hours old).

## Done 2026-11-12 (later)
- Controls tab (volume, brightness, Keep Awake, Pick Color, every setting switch): no right-click needed.
- One slider with a knob everywhere (HUD, per-app volume, Controls, Now Playing scrubber).
- Picked colour always flashes (forced over an open notch, 2 s); HUD tap re-installs when the Accessibility grant lands.
