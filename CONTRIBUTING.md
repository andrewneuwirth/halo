# Contributing

Thanks for helping. Read [Mac/AGENTS.md](Mac/AGENTS.md) first: it explains every source file, where data lives and the
rules. The design source of truth is [Mac/docs/SPEC.md](Mac/docs/SPEC.md).

## Build and check

```sh
cd Mac
swift build && .build/debug/Halo --self-check        # must print "self-check ok"
.build/debug/Halo --customize-preview /tmp/shots     # the Customize window and walkthrough as PNGs, made-up data
cd ../Link && swift test                             # the iPhone link
cd ../TarsCore && swift test                         # Tars
```

The self-check is the Mac app's test suite: pure logic only, never your real settings, screen or hardware. New non-trivial
logic gets a check next to the existing ones. Checks that touch real hardware (`--ddc-check`, `--closed-lid-check on-off`)
are documented in `Mac/AGENTS.md`; run them only on purpose. CI runs the build and self-check on every push and pull request.

## Style

- Apple frameworks and MacToolsKit only; the vendored adapter and SpeexDSP are the exceptions.
- Small, focused code. A module is one file and one `ModuleID`; turning it off must stop all its work.
- A one-line comment for each non-obvious *why*.
- Colours, radii, spacing and motion come from MacToolsKit; font sizes and timings from `Theme.swift`, notch sizes from `Geometry.swift`.
- Title Case labels, no em dashes in UI text. Swift 5 language mode.
- Never put real names, paths, email addresses or credentials in code, tests or docs; use `/Users/me`, `example.com`.

## Pull requests

Keep them focused on one change, describe what you checked, and include a screenshot for UI changes.
