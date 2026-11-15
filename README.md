<div align="center">

<img src="docs/icon.png" width="128" height="128" alt="Halo app icon">

# Halo

A Dynamic Island for your Mac's notch. Music, timers, notes, files and alerts, right where your eyes already are.<br>
Hover the notch to peek, click it to open, right-click it for settings.

[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple)](https://newitools.app/halo/)
[![Latest release](https://img.shields.io/github/v/release/andrewneuwirth/halo)](https://github.com/andrewneuwirth/halo/releases/latest)
[![CI](https://github.com/andrewneuwirth/halo/actions/workflows/ci.yml/badge.svg)](https://github.com/andrewneuwirth/halo/actions/workflows/ci.yml)
[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)](Mac/Package.swift)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[**Download**](https://github.com/andrewneuwirth/halo/releases/latest) · [Website](https://newitools.app/halo/) · [Changelog](https://newitools.app/halo/changelog/) · [Privacy](PRIVACY.md)

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/now-playing-dark.jpg">
  <img src="docs/now-playing-light.jpg" width="760" alt="Halo's open notch on the Now Playing tab: artwork, title, progress and playback controls">
</picture>

</div>

No account, no server, nothing collected. SwiftUI in an AppKit panel, macOS 26, Apple silicon. Every part can be turned
off or reordered in **Customize Halo…**, and new users get a short walkthrough on first launch.

## Features

| Now Playing | Timer and Notes | Tray |
| --- | --- | --- |
| Any app that shows in macOS Now Playing (Music, Spotify, browsers), with artwork, controls, a waveform in the wings and synced **lyrics**. | A timer with a ring in the wings, your Focus status, and a notepad in the notch (Control-Option-Command-N). | Drop files near the notch to hold them there until you need them. |
| **Devices and Weather** | **HUD and Keep Awake** | **Alerts and lock screen** |
| AirPods and Mac battery, the sound output, per-app volume. Weather, air quality, sunrise and sunset. | Volume and brightness in the notch, external monitors included (DDC/CI). Keep Awake, optionally with the lid closed ([setup](#closed-lid-optional)). The keyboard backlight. | Claude Code and Codex alerts (off until you turn them on). Lock screen widgets: battery, weather, timer, Now Playing. |

<p align="center"><img src="Mac/docs/screens/controls-page.png" width="560" alt="The Controls tab: volume and brightness sliders, Keep Awake and switches for Open at Login, Lock Screen Widgets, Lyrics and the HUD"></p>

## iPhone companion (coming soon)

The Halo iPhone app sends photos, files, links and the clipboard both ways, controls the music and volume, and starts
timers on the Mac, over your own Wi-Fi, encrypted after you pair with a 6-digit code shown in the notch. It isn't on the
App Store yet; the source is in `Phone/` and builds with Xcode.

<table>
<tr>
<td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/home-dark.webp"><img src="docs/home-light.webp" alt="The iPhone app: the connected Mac, Send To Mac, the music remote and Mac actions"></picture><br><sub>Home</sub></td>
<td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/pairing-dark.webp"><img src="docs/pairing-light.webp" alt="Pairing with the code from the notch"></picture><br><sub>Pairing</sub></td>
</tr>
</table>

## Install

Download `Halo-0.1.0.dmg` from [Releases](https://github.com/andrewneuwirth/halo/releases/latest), open it and drag Halo
to Applications. It's signed with Developer ID and notarized by Apple, updates itself, and needs macOS 26 on an Apple
silicon Mac. Halo is made for a MacBook with a notch; on other displays it draws a notch-shaped bar at the top of the
screen.

### Build from source

Xcode 26 (Swift 6.2). MacToolsKit comes from [mac-tools-kit](https://github.com/andrewneuwirth/mac-tools-kit); keep a
checkout at `../Kit` (beside this repository) to work on both, otherwise SwiftPM fetches it.

```sh
git clone https://github.com/andrewneuwirth/halo.git Halo && cd Halo/Mac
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

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) and [Mac/AGENTS.md](Mac/AGENTS.md). Security issues: [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). Halo is part of [newi tools](https://newitools.app/halo/). Bundled:
[mediaremote-adapter](Mac/Vendor/mediaremote-adapter/LICENSE) (BSD 3-Clause).
