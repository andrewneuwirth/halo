# Halo repo

Four parts, each with its own notes. Read the one for the part you are changing:

- `Mac/AGENTS.md`: the macOS notch app (specs in `Mac/docs/`).
- `Link/README.md`: the HaloLink package shared by Mac and Phone.
- `Phone/AGENTS.md`: the iPhone companion.
- `TarsCore/AGENTS.md`: Tars, the voice assistant (SwiftPM package used by `Mac/` and, until the move is done, Command Center).
- `AgentNotify/AGENTS.md`: agent alerts (`notify.sh`, banner fallback). Its live install is `~/.agent-notify`; editing this folder does not change it until you copy files there.

Paths: `Mac/` and `AgentNotify/` depend on `../../Kit` (outside this repo); `Mac/` and `Phone/` depend on `../Link`. `TarsCore/` has no outside dependencies; `Mac/` and `~/Developer/Tars/Command-Center` depend on it by relative path.
