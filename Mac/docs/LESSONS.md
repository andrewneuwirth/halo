# Lessons from another notch app's changelog (getcanopy.pro/changelog, read 2026-11-12)

Bugs they shipped and fixed, turned into checks for Halo. Verify each when touching the area.

## Now playing state
- [ ] Notch must close/idle when the player pauses or QUITS (they stayed "open as if music were playing" after
      Spotify/Music closed). Test: quit the source app mid-song; adapter process exit; adapter restart.
- [ ] Switching source (web video -> Music/Spotify, and back to a PAUSED app) shows the right track and artwork,
      never the previous source's art and never "Not Playing" for a paused app. Artwork is keyed to the track key.
- [ ] Play/Pause works for browser players (YouTube etc.), not only Music/Spotify.
- [ ] Rapid skips stay smooth: debounce state, cancel stale artwork/lyrics lookups (token per track key).
- [ ] Any per-track extra (art fallback, lyrics) can never show another song's result.

## CPU / energy
- [ ] No 100%+ CPU, including after toggling Low Power Mode and after sleep/wake. No timers, TimelineViews or
      display links running while collapsed and idle. Check with Activity Monitor after 10 minutes idle.
- Found 2026-11-12 (Halo at ~9% CPU with music playing, collapsed): every SwiftUI change re-lays out the whole
  NSHostingView window. The wing's 12 Hz waveform tick did that 12 times a second, and the wing ring's 0.45 s
  `MT.Motion.value` spring, restarted by its 0.5 s progress tick, never settled, so the window redrew at the display
  rate the whole time. Fix: waveform as a Core Animation loop, ring ticks not animated. Now ~1%. Rule: never put an
  implicit animation on a value a TimelineView changes, and keep per-frame motion out of SwiftUI.
- Found 2026-11-12 (Timer): the same pattern as the Now Playing ring, a 1 s TimelineView under HaloRing's 0.45 s
  spring. Fix: the ring is one CABasicAnimation on strokeEnd over the remaining time (10 fps range, re-synced on
  wake because the media clock stops in sleep), the digits are `Text(timerInterval:)`. Lyric line under the notch:
  one `Task.sleep` until the next line's stamp, never a poll.
- [ ] Artwork kept at drawn size, not full resolution (their memory fix).
- [ ] Waveform works without any onboarding/permission step (theirs stayed flat if onboarding was skipped).

## Notch geometry and windows
- [ ] Album art and content not clipped on other notch sizes (they clipped on 15-inch MacBook Air). Derive from
      NSScreen, never hard-coded widths; test with a simulated narrower/wider notch.
- [ ] Works on screens without a notch and on external displays.
- [ ] Never appears in the Dock (LSUIElement; no activation policy flips left behind).
- [ ] A click on the notch while a transient HUD/flash is showing opens the player (theirs closed it instead).
- [ ] Scrubber grows only while dragging, not on a tap.

## Lyrics
- [ ] Normalise titles before lookup: strip "- Remastered", "(Remastered 2011)", "- Single Version", "feat." etc.
- [ ] Back off when the provider is down (no retry storm); cache misses for a while.

## Settings and misc
- [ ] Every settings toggle is actually clickable in the panel (theirs had dead toggles).
- [ ] Weather list open + data refresh must not crash (index out of range on reload): render from a snapshot.
- [ ] Ask for no permission the feature doesn't need (they removed mic and camera requests).

## HUD and OSDUIHelper (2026-11-12)
- A CoreAudio volume write does not raise the system HUD on macOS 26/27 (checked with the helper running and not);
  swallowing the key in the event tap is what keeps the system HUD away. The SIGSTOP guard is a backstop.
- `proc_name` needs a 2·MAXCOMLEN+1 buffer: with MAXCOMLEN+1 it returns 0 and the helper is never found.
- The watchdog's pipe write end must be FD_CLOEXEC, or a later child (the media adapter) keeps it open after a SIGKILL.
- [ ] After any change: `--osd-check quit|crash|hang` (kill -9 the hang), then `ps -axo stat,comm | grep OSDUI` is not T.

## External monitor brightness, DDC/CI (2026-11-12)
- DisplayServices answers error 1000 for an external monitor: it only drives Apple panels. Third-party monitors
  need DDC/CI over IOAVService (the DCPAVServiceProxy with `Location = External`, created after the framebuffer
  shim carrying the monitor's `ProductAttributes`). The MSI MAG321UP OLED answers out of the box: read 65 ms,
  5/5 single reads good, write returns in 5 ms.
- A write returning success does not prove the monitor took it (I2C has no app-level ack): verify by reading back.
- A DDC read needs ~50 ms between the request and the reply; reading sooner gets garbage. Check the reply's
  checksum (XOR from 0x50), not just its length.
- [ ] After touching DDC: `.build/debug/Halo --ddc-check` must read, coalesce a 30-step drag into <= ~8 writes,
  read back the last value and restore the original. Never test with big jumps: the owner is looking at the screen.

## Per-app volume
- An aggregate with a headset as its sub-device lists the headset's own input streams before the tap's: skip them,
  and switch them off for the IOProc (`kAudioDevicePropertyIOProcStreamUsage`) so the mic never opens (Bluetooth
  call profile = buzzing). The output is the clock and the tap is drift-compensated: no sample-rate change.
- Start the IOProc only once the aggregate is alive; before that it reads silence while the app is already muted.

## Later milestones
- EQ: no buzzing on Bluetooth headsets (sample-rate/format changes), turning EQ OFF removes its effect fully,
  moving a band must not distort or drop the volume (gain compensation).
- Lock screen: widgets must not remain on the desktop after unlock; no blur seams on new macOS versions;
  low power on the lock screen.
- Updates (if ever added): a failed update must never leave the app closed, old or deleted.
