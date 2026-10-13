# AGENTS.md: AgentNotify

An always-on-top banner for Claude Code and Codex sessions ("done" / "waiting for you", project, last reply, elapsed time, tool/file chips). It's a borderless window, not a notification, so Do Not Disturb, Focus and fullscreen apps don't hide it. Clicking it runs an AppleScript that focuses the terminal tab that fired it.

## Stack

- Swift 6.2 tools (Swift 5 mode), SwiftPM, macOS 26. One executable target `AgentNotify` (`Sources/AgentNotify/main.swift`, `Banner.swift`), AppKit + SwiftUI. Colours and radii come from `../Kit` (MacToolsKit), so the banner follows light and dark like the rest of the Mac Tools family.
- `scripts/notify.sh` (bash, needs `jq`) and `scripts/summarize.py` (python3 stdlib): tracked copies of the live hook scripts.

## Commands

```sh
swift build -c release                     # .build/release/AgentNotify
~/.agent-notify/notify.sh test             # show a sample banner with the live install
~/.agent-notify/notify.sh status [N]       # last N events from sessions.log
```

There are no tests.

## Live install (outside the repo; don't move it)

- `~/.agent-notify/bin/agent-banner`: the built `AgentNotify` binary. Deploying a new build = copying `.build/release/AgentNotify` there; only do that when the owner asks.
- `~/.agent-notify/notify.sh`, `summarize.py`: the live scripts. Edit `scripts/` here, then copy over when asked.
- Runtime state, never commit: `~/.agent-notify/run/` (per-session `.start`/`.term` stamps), `sessions.log`, `error.log`, `last-codex-payload.json`.
- Hooks call `~/.agent-notify/notify.sh` by absolute path. Don't edit them:
  - `~/.claude/settings.json`: `claude-start` (UserPromptSubmit), `claude-stop` (Stop), `claude-waiting` (Notification).
  - `~/.codex/config.toml` `notify` (Codex Computer Use's client, which chains to `notify.sh codex`) and `~/.codex/hooks.json`.

## Banner CLI

`agent-banner --kind claude|codex|generic --state done|waiting|failed --project P --detail D --elapsed E --sound Glass --meta "chip|chip" --on-click "<AppleScript>" --slot N [--duration 8]`. `--slot` stacks concurrent banners; `notify.sh` sets it from the number of running banners.

## Rules

- The idle "Claude is waiting for your input" reminder is deliberately skipped (the Stop banner already said it). Permission requests and questions still show.
- `notify.sh codex` must keep chaining to Codex Computer Use's client, or that feature breaks.
- Keep transcript contents local: `summarize.py` only reads the last ~600 transcript lines and prints a 240-char summary.
