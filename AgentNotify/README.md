# AgentNotify

An on-top banner for terminal agent sessions (Claude Code and Codex): "done", "waiting for you", the project, what the agent said, how long the turn took, and a click that jumps back to the terminal tab that fired it.

It draws its own borderless window instead of posting a notification, so Do Not Disturb, Focus and fullscreen apps don't hide it.

## Layout

| Path | What it is |
|---|---|
| `Sources/AgentNotify/` | The banner executable (Swift, AppKit + SwiftUI, macOS 26, colours from ../../Kit) |
| `scripts/notify.sh` | The hook wrapper: stamps start times, summarises the turn, picks the click-to-focus AppleScript, launches the banner, appends to `sessions.log` |
| `scripts/summarize.py` | Reads a Claude Code transcript and prints the last reply plus tool/file chips |

## Build

```sh
swift build -c release    # .build/release/AgentNotify
```

## How it's wired (live copy lives outside this repo)

The running copy is in `~/.agent-notify/`, not here:

- `~/.agent-notify/bin/agent-banner` is the built `AgentNotify` executable.
- `~/.agent-notify/notify.sh` and `~/.agent-notify/summarize.py` are the live scripts. `scripts/` here is a tracked copy of them; edit here, then copy over.
- `~/.agent-notify/run/`, `sessions.log`, `error.log` and `last-codex-payload.json` are runtime state. Don't commit them.

The hooks call `~/.agent-notify/notify.sh` by absolute path:

- Claude Code, `~/.claude/settings.json`: `notify.sh claude-start` (UserPromptSubmit), `claude-stop` (Stop), `claude-waiting` (Notification).
- Codex, `~/.codex/config.toml` `notify` (chained through Codex Computer Use's client) and `~/.codex/hooks.json`.

So the live scripts must stay at that path. Manual checks: `~/.agent-notify/notify.sh test` shows a sample banner; `~/.agent-notify/notify.sh status` lists recent events.
