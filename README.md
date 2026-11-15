# Halo

A companion for the MacBook notch, from [newi tools](https://newitools.app/halo/). Hover the notch to peek, click it to
open, right-click it for settings. Every part can be turned off or reordered in **Customize Halo…**, and new users get a
short walkthrough on first launch.

- **Now Playing** from any app (Music, Spotify, browsers), with artwork, controls, a waveform in the wings and synced **lyrics**.
- **Timer** with a ring in the wings, and your Focus status.
- **Notes**: a notepad in the notch (Control-Option-Command-N).
- **Tray**: drop files near the notch to hold them.
- **Devices**: AirPods and Mac battery, the sound output, per-app volume.
- **Weather**, air quality, sunrise and sunset.
- **Volume and brightness HUD** in the notch, external monitors included (DDC/CI).
- **Keep Awake**, optionally with the lid closed (one-time setup, see [Closed Lid](#closed-lid-optional)).
- **Lights**: the keyboard backlight.
- **Lock screen** widgets: battery, weather, timer, Now Playing.
- **Agent alerts** from Claude Code and Codex.
- **iPhone link**: send photos, files, links and the clipboard both ways, control music, start timers (the `Phone/` app).

## Requirements

macOS 26 on Apple silicon. Halo is made for a MacBook with a notch; on other displays it draws a notch-shaped bar at the
top of the screen.

## Build from source

Xcode 26 (Swift 6.2). MacToolsKit comes from [mac-tools-kit](https://github.com/andrewneuwirth/mac-tools-kit); keep a
checkout at `../Kit` (beside this repository) to work on both, otherwise SwiftPM fetches it.

```sh
cd Mac
swift build && .build/debug/Halo --self-check   # must print "self-check ok"
./build.sh                                      # build/Halo.app (Now Playing needs cmake for the bundled adapter)
open build/Halo.app
```

To sign with your own identity or bundle id, copy `Mac/config.example.env` to `Mac/config.local.env`. For the iPhone app,
copy `Phone/Config/Local.example.xcconfig` to `Phone/Config/Local.xcconfig`, set your team, then `xcodegen generate` in
`Phone/`.

| Folder | What it is |
|---|---|
| `Mac/` | Halo, the macOS app (SwiftPM). Notes for contributors: `Mac/AGENTS.md`, design: `Mac/docs/SPEC.md`. |
| `Link/` | HaloLink, the encrypted local-network link both apps use (`swift test`). |
| `Phone/` | The iPhone companion (xcodegen project). |
| `AgentNotify/` | The script Claude Code and Codex hooks call to send alerts to Halo. |
| `ZenExtension/` | A browser extension that reports YouTube's length and position to Now Playing. |

## Closed Lid (optional)

Keep Awake can also keep the Mac awake with the lid closed. macOS only allows that through `pmset disablesleep`, which
needs an administrator, and Halo never asks for your password or edits system files. So you add one sudoers rule yourself
that lets your account run exactly the two commands Halo uses, and nothing else. Until then the option reads
**Closed Lid Needs Setup…** and opens the same steps inside Halo (right-click → Keep Awake → Closed Lid Setup…).

```sh
sudo visudo -f /etc/sudoers.d/halo-closed-lid
```

Add this line (with your own short user name, from `whoami`), save and quit. `visudo` checks it before saving:

```
yourname ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0
```

To undo it: `sudo rm /etc/sudoers.d/halo-closed-lid`.

Halo turns `disablesleep` back off when Keep Awake ends, when you quit, and if it crashes (a watchdog and a small launch
agent), and below 20% battery. Things to know: a closed Mac in a bag stays awake and can get hot, so use it on a desk,
plugged in; and any app running as you can run those two commands without a password too (they only switch sleep on and
off). If sleep ever stays off: `sudo pmset -a disablesleep 0`.

## Privacy

Halo has no server and collects nothing. It talks to a few public services for lyrics, artwork and weather, and to your
iPhone only on your own network. Details: [PRIVACY.md](PRIVACY.md).

## License

MIT, see [LICENSE](LICENSE). Bundled: [mediaremote-adapter](Mac/Vendor/mediaremote-adapter/LICENSE) (BSD 3-Clause).
