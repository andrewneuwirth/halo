# Halo

the owner's notch app for macOS, its iPhone companion, the link between them, and the agent alerts they show. One private repo; each folder builds on its own.

| Folder | What it is | Build |
|---|---|---|
| `Mac/` | Halo, the macOS notch app (SwiftPM, macOS 26). Installs to `/Applications/Halo.app`. | `cd Mac && swift build && swift run Halo --self-check`; install with `./build.sh --install` |
| `Link/` | HaloLink, the Swift package both apps use to talk over the local network (pairing, encryption, wire format). | `cd Link && swift test` |
| `Phone/` | Halo Phone, the iOS companion app (xcodegen project, uses `../Link`). | `cd Phone && xcodegen generate`, then build and test on the "Halo Phone" simulator (see `Phone/AGENTS.md`) |
| `AgentNotify/` | Claude Code / Codex alerts: `scripts/notify.sh` hands alerts to Halo and falls back to the `agent-banner` binary. History kept from the old AgentNotify repo. | `cd AgentNotify && swift build -c release` (live install is `~/.agent-notify`, see `AgentNotify/AGENTS.md`) |
| `TarsCore/` | Reserved: a shared package Halo may depend on later. Not created yet. | |

Outside this repo: `../Kit` (MacToolsKit, the Mac Tools design system, its own repo) is used by `Mac/` and `AgentNotify/` by relative path, so keep this repo at `~/Developer/Mac-Tools/Halo`, next to `Kit`.
