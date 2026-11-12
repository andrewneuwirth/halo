# AGENTS.md: AgentNotify

**Now the fallback.** Since 2026-11-12 alerts show in Halo's notch (`../Mac`, `Sources/Halo/Modules/Agents.swift`): `notify.sh` writes each one as JSON into `~/Library/Application Support/Halo/agent-inbox/` and only runs `agent-banner` when Halo isn't running or hasn't taken the file within 3 s (or Halo's `Agent Alerts` switch is off). `AGENT_NOTIFY_HALO=off` forces the banner, to test the fallback. Keep the banner binary installed.

An always-on-top banner for Claude Code and Codex sessions ("done" / "waiting for you", project, last reply, elapsed time, tool/file chips). It's a borderless window, not a notification, so Do Not Disturb, Focus and fullscreen apps don't hide it. Clicking it runs an AppleScript that focuses the terminal tab that fired it.

## Stack

- Swift 6.2 tools (Swift 5 mode), SwiftPM, macOS 26. One executable target `AgentNotify` (`Sources/AgentNotify/main.swift`, `Banner.swift`), AppKit + SwiftUI. Colours and radii come from `../../Kit` (MacToolsKit), so the banner follows light and dark like the rest of the Mac Tools family.
- `scripts/notify.sh` (bash, needs `jq`) and `scripts/summarize.py` (python3 stdlib): tracked copies of the live hook scripts.

## Commands

```sh
swift build -c release                     # .build/release/AgentNotify
~/.agent-notify/notify.sh test             # show a sample banner with the live install
~/.agent-notify/notify.sh status [N]       # last N events from sessions.log
```

No tests beyond `summarize.py --self-check`.

## Live install (outside the repo; don't move it)

- `~/.agent-notify/bin/agent-banner`: the built `AgentNotify` binary. Deploying a new build = copying `.build/release/AgentNotify` there; only do that when the owner asks.
- `~/.agent-notify/notify.sh`, `summarize.py`: the live scripts. Edit `scripts/` here, then copy over when asked.
- Runtime state, never commit: `~/.agent-notify/run/` (per-session `.start`/`.term` stamps), `sessions.log`, `error.log`, `last-codex-payload.json`.
- Hooks call `~/.agent-notify/notify.sh` by absolute path. Don't edit them:
  - `~/.claude/settings.json`: `claude-start` (UserPromptSubmit), `claude-stop` (Stop), `claude-waiting` (Notification).
  - `~/.codex/config.toml` `notify` (Codex Computer Use's client, which chains to `notify.sh codex`) and `~/.codex/hooks.json`.

## Banner CLI

`agent-banner --kind claude|codex|generic --state done|waiting|failed --project P --detail D --elapsed E --sound Glass --meta "chip|chip" --on-click "<AppleScript>" --slot N [--duration 8]`. `--slot` stacks concurrent banners; `notify.sh` sets it from the number of running banners.

## Halo hand-off

Payload (jq-built, one file per event, renamed in from `.tmp`): `{kind, state, project, detail, elapsed, sound, meta: [chip], onClick, session, duration}`; `claude-start` sends `{clear: session}` so a waiting alert leaves when the session goes on. Halo claims a file by deleting it; notify.sh's 3 s check claims it back with `rm`, so exactly one of them shows it.

```sh
python3 scripts/summarize.py --self-check     # the markup-stripping cases (kept in step with Halo's AgentInbox.clean)
AGENT_NOTIFY_HALO=off ~/.agent-notify/notify.sh test   # the banner fallback
```

## Rules

- The idle "Claude is waiting for your input" reminder is deliberately skipped (the Stop banner already said it). Permission requests and questions still show.
- `notify.sh codex` must keep chaining to Codex Computer Use's client, or that feature breaks.
- Keep transcript contents local: `summarize.py` only reads the last ~600 transcript lines and prints a 240-char summary, with directive fences (`:::writing{…}`), markdown, code fences and HTML tags stripped (`clean()`; `--clean` does the same for Codex's message).
