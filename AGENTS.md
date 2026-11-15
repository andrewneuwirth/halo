# Halo repo

Each part has its own notes. Read the one for the part you are changing:

- `Mac/AGENTS.md`: the macOS notch app (specs in `Mac/docs/`).
- `Link/README.md`: the HaloLink package shared by Mac and Phone.
- `Phone/AGENTS.md`: the iPhone companion.
- `AgentNotify/AGENTS.md`: agent alerts (`notify.sh`, banner fallback). Its live install is `~/.agent-notify`; editing this folder does not change it until you copy files there.

Paths: `Mac/` and `AgentNotify/` depend on `../../Kit` (outside this repo); `Mac/` and `Phone/` depend on `../Link`. `Mac/` can also compile in a gitignored private folder (`Mac/Sources/Halo/Private`, see `Mac/Package.swift` and `Mac/AGENTS.md`); nothing in this repo needs it.
