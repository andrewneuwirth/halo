# Halo: Design And Architecture Spec

Halo is the owner's own notch app: a Mac Tools app at `~/Developer/Mac-Tools/Halo/Mac` (in the Halo repo), bundle id `com.example.halo`, built like Pier (SwiftPM, swift-tools 6.2, Swift 5 language mode, macOS 26, AppKit window hosting SwiftUI, depends on `../../Kit`). This file is the single source of truth for the builders. Where it and a builder's instinct disagree, this file wins; where it is silent, do the smallest thing that works.

Scope now (milestones 1-2): notch shell, Now Playing with controls and waveform, synced lyrics, AirPods and Mac battery, weather, quick timer and Focus status, file drop tray.
Later, not now (seams only): per-app EQ, custom lock screen, iPhone photo catch.

Ground rules that bind every file:
- Colours, radii, spacing and motion come from MacToolsKit (`MT.Space`, `MT.Radius`, `MT.Motion`, `Color.mt*`). The only numbers Kit lacks live in two scaffold files: `Theme.swift` (type sizes, timings) and `Geometry.swift` (notch-derived sizes). Feature files contain no colour, radius, spacing, motion or font literals: they use `MT.*`, `HaloType.*`, `HaloMotion.*`, `HaloMetrics`.
- Every multi-step flow is one enum. No Bool clusters. Async results carry a token (a cancelled `Task` or a track key) and stale ones are dropped.
- Canopy was studied for technique only. No Canopy code, assets, wording, shapes or constants-as-identity.
- No em dashes in UI text. Title Case labels.
- Touch only `Halo/`. Never edit Kit or Pier. Never run `./build.sh --install`.

---

## 0. Halo's Identity In Five Lines

1. **Invisible at rest.** With nothing to say, Halo is exactly the hardware notch: nothing is drawn outside it.
2. **Rings.** Everything measurable is a ring (track progress around the artwork disc, timer, batteries). That is the "halo" and the family link to Usage Rings.
3. **Tabs flank the notch.** When open, three module tabs sit left of the notch and three right, in the strip beside the hardware cutout.
4. **Always dark.** The body is true black (`Color.black`, the one allowed non-token colour, because it must fuse with the cutout). The panel is forced to dark appearance so `mtInk`, `mtInkMuted`, `mtHairline`, `mtFillInset`, `mtFillHover`, `mtRingTrack` resolve to their dark values.
5. **One accent, borrowed.** The only colour besides ink and status colours is `Media.tint`, the average colour of the current artwork. No Halo accent token exists and none is invented.

---

## 1. Notch Geometry And Window

All geometry is in points. `backingScaleFactor` is never used.

### 1.1 Which Screen

One panel per screen (every `NSScreen` at least 400 pt tall), from `NotchGeometry.all()`, the built-in notched display first. One shared `NotchController` (one state): the screen the pointer is on is the active one and shows the state; every other screen rests as a bare notch (`PanelPlace.inactiveState`). The active screen follows the pointer only while the notch is not open (peek, expanded, drop target keep their screen).
1. A screen with `safeAreaInsets.top > 0` and both auxiliary areas: the hardware notch.
2. Any other screen (an external display, clamshell): a drawn ("fake") notch, `HaloMetrics.fakeNotchWidth` (185) wide and as tall as its menu bar, top centre, visible at rest. `NotchGeometry.fake` is true; it hides over fullscreen.
3. No screen: state `.hidden`.
The notchless capsule metrics (`hasNotch == false`) are still computed and self-checked but no screen uses them now.

Never read Pier's `screenName` default. No per-screen setting. Re-run `target()` on `NSApplication.didChangeScreenParametersNotification`, `NSWorkspace.activeSpaceDidChangeNotification`, `NSWorkspace.didWakeNotification`.

### 1.2 Measuring

```
Notch screen:    W = auxRight.minX - auxLeft.maxX      H = safeAreaInsets.top     topOffset = 0
                 centreX = screen.frame.midX   (the notch is centred; do not trust aux origins)
Notchless:       menuBarH = frame.maxY - visibleFrame.maxY; if < 10 use NSStatusBar.system.thickness
                 W = 0     H = menuBarH - MT.Space.s4     topOffset = MT.Space.s4 / 2     centreX = frame.midX
```

This Mac (16" MBP, 1728 x 1117): W 185, H 32. A 24 pt menu bar gives a notchless H of 20.

### 1.3 Derived Sizes (`HaloMetrics`)

Named geometry constants (in `Geometry.swift` only): `tab = 24`, `stripMin = 28`, `body = 150`, `minOpenWidth = 360`.

| Name | Formula | Notch (185 x 32) | Notchless (H 20) |
|---|---|---|---|
| `wing` | H + s18 | 50 | 38 |
| `sideStrip` | 3·tab + 2·s4 + 2·s12 | 104 | 104 |
| idle | notch: (W, H). notchless: (2·wing, H), drawn at opacity 0 | 185 x 32 | 76 x 20, invisible |
| activity | (W + 2·wing, H) | 285 x 32 | 76 x 20 |
| peek | resting size + (s12, s6) | 197 x 38 or 297 x 38 | 88 x 26 |
| flash | (W + 2·sideStrip, H) | 393 x 32 | 208 x 20 |
| `stripHeight` | max(H, stripMin) | 32 | 28 |
| `expanded` | (max(W + 2·sideStrip, minOpenWidth), stripHeight + body) | 393 x 182 | 360 x 178 |
| `content` | (expanded.w - 2·s18, body - s6 - s12) | 357 x 132 | 324 x 132 |
| `wingSlot` | (wing - s8 - s6, H - 2·s4) | 36 x 24 | 24 x 12 |
| `flashSlot` | (sideStrip - s12 - s8, H - 2·s4) | 84 x 24 | 84 x 12 |
| `container` (window) | (expanded.w + 2·Radius.card + 2·s26, topOffset + expanded.h + 2·s26: the shadow is offset down by s8) | 473 x 234 | 440 x 232 |

Drop target uses the `expanded` size. Module views must fit `content` and must work at 324 wide.

Corner radii (all Kit tokens):

| State | Notch: top (ear) / bottom | Notchless: all corners |
|---|---|---|
| idle | 0 / `Radius.row` | H/2 |
| activity | `Radius.control` / `Radius.row` | H/2 |
| peek, flash | `Radius.control` / `Radius.card` | height/2 |
| expanded, dropTarget | `Radius.card` / `Radius.section` | `Radius.section` |

### 1.4 The Shape (`NotchShape`)

One `Shape` with animatable `(width, height, topRadius, bottomRadius)` and a non-animated `concave: Bool` (= `hasNotch`). It is centred on `rect.midX`, anchored at `rect.minY + topOffset`.
- `concave == false`: `RoundedRectangle(cornerRadius: bottomRadius, style: .continuous)`.
- `concave == true`: body = `Path(roundedRect:cornerRadii: RectangleCornerRadii(bottomLeading: b, bottomTrailing: b), style: .continuous)` of `width x height`, plus two ears. Each ear is the area between the top edge, the body wall and a quarter curve: left ear = move `(minX - t, 0)`, line `(minX, 0)`, line `(minX, t)`, quad curve back to `(minX - t, 0)` with control `(minX, 0)`; mirror on the right. The ears sit outside `width`, which is why `container` has `2·Radius.card` of side room.
- Clamp inside `path(in:)`: `b = min(bottomRadius, height / 2, width / 4)`, `t = min(topRadius, height / 2)`. Springs may overshoot size freely; the clamp keeps radii from ever producing a broken corner.
- `.continuous` corners are mandatory: circular arcs look cheap next to the hardware notch.

Styling: fill `Color.black`. Stroke `Color.mtHairline`, 0.5 pt, opacity = openness (0 for idle/activity, 1 expanded). Shadow under the open states only: `Color.black` at `HaloMetrics.shadowOpacity` x openness, radius `s18`, y `s8`.

### 1.5 The Window (`NotchPanel`)

- `NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)`.
- `level = .popUpMenu` (101, above the menu bar at 24 and status items at 25). `collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]`.
- `isOpaque = false`, `backgroundColor = .clear`, `hasShadow = false`, `isMovable = false`, `hidesOnDeactivate = false`, `animationBehavior = .none`, `canBecomeKey = false` except while the notch is open on a `TypingModule` (Notes): then the active panel becomes key, and on close the keyboard goes back to the app that had it, `appearance = NSAppearance(named: .darkAqua)`, `ignoresMouseEvents = true` at start.
- Public API only. No SkyLight/CGS, no event tap, no status item, nothing that changes menu bar layout.
- Frame: `x = centreX - container.w / 2`, `y = screen.frame.maxY - container.h`, size `container`. Set with `setFrame(_:display:)` only when it differs. The window's top edge is the physical top of the screen. **The frame never animates and never changes with state.** All motion is SwiftUI inside a fixed window.
- Content view: `NotchHostView` (NSView, drag destination) containing `NotchHostingView<NotchView>: NSHostingView` which overrides `safeAreaInsets` to `NSEdgeInsets()` and `safeAreaRect` to `bounds` (otherwise SwiftUI pushes content 32 pt below the notch), overrides `acceptsFirstMouse(for:)` to `true`, and overrides `menu(for:)` for the right-click menu. `sizingOptions = []`. The root view also has `.ignoresSafeArea()`.
- `orderFrontRegardless()` once at launch.

### 1.6 Pointer Tracking

The window is far bigger than the shape, so it is click-through except over the shape.

`hitRect` (screen coordinates) = the current state's target shape rect, not the mid-animation one: centred on `centreX`, top at `screen.frame.maxY` (extended to the very top even when `topOffset > 0`), plus 1 pt at the bottom. For `.expanded` it is inflated by `s10` left, right and bottom so a small overshoot of the hand does not close it.

Monitors (mouse-only global monitors need no Accessibility permission). Install both a global and a local monitor for each; the global one sees events going to other apps, the local one sees events going to Halo:
- `.mouseMoved`, `.leftMouseDragged`: `inside = hitRect.contains(NSEvent.mouseLocation)`. When `inside` changes: `panel.ignoresMouseEvents = !inside` and `controller.pointer(inside:)`. While state is `.dropTarget`, `ignoresMouseEvents` stays `false`.
- `.leftMouseDown`: if inside and the state is not `.expanded`, `controller.click()`. The local monitor returns the event untouched. Two paths because a click in the menu bar strip does not reliably reach a window.
- `.leftMouseUp`: record `dragBaseline = NSPasteboard(name: .drag).changeCount`; re-evaluate `inside` (a held button suppresses collapse, see 2.3); `controller.dragNear(false)`.
- `.leftMouseDragged` also drives drag detection: a file drag is in flight when the drag pasteboard's `changeCount != dragBaseline` and its `types` contain `.fileURL`. Then `controller.dragNear(guardRect.contains(mouse))`, where `guardRect` = the idle shape rect inflated by 120 horizontally and 60 downward.

`NotchHostView` calls `registerForDraggedTypes([.fileURL])`. `draggingEntered`/`draggingUpdated` return `.copy` when the point is inside the current shape rect, else `[]`. `performDragOperation` reads `readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])` and calls `controller.dropped(_:)`. It never touches file contents.

Right-click on the shape: an `NSMenu` with `Open at Login` (checkmark, `LoginItem.isEnabled` / `LoginItem.set`) and `Quit Halo`. This is the whole settings surface.

### 1.7 Fullscreen

Per display (`NotchGeometry.isFullscreen`), re-read on `activeSpaceDidChangeNotification`, `didActivateApplicationNotification`, wake and screen changes. A drawn notch's screen is fullscreen when an on-screen layer-0 window covers its whole frame, menu bar strip included (a zoomed window never does; bounds need no Screen Recording grant). The notched screen keeps `NSApp.currentSystemPresentationOptions.contains(.fullScreen)`: there a fullscreen window sits below the notch, exactly where a zoomed one does.
- Notch screen: the resting state is forced to `.idle` (no wings, flashes dropped) so nothing draws beside the notch over fullscreen content. Hover and click still open Halo.
- Drawn notch: state `.hidden` (opacity 0, `ignoresMouseEvents = true`).
- The volume/brightness HUD alone still flashes over fullscreen (a key the owner just pressed must answer).

---

## 2. The Notch State Machine

### 2.1 The State

```swift
enum NotchState: Equatable {
    case hidden                 // no usable screen, or fullscreen on a notchless screen
    case idle                   // exactly the notch; nothing drawn outside it
    case activity(ModuleID)     // resting with wings: the top signalling module (a second one is derived)
    case flash(ModuleID)        // short wide pill: something just happened, or a module is urgent (.agents: with a card below)
    case peek                   // pointer is on the shape; resting content, slightly grown
    case expanded(ModuleID)     // open on one module
    case dropTarget             // a file drag is near; open and waiting for the drop
}
```

This enum is the only stored notch state in `NotchController`. Beside it the controller holds exactly one `pending: Task<Void, Never>?`: every delayed transition (hover dwell, exit grace, flash hold) runs in it, and every new input cancels it first. That cancelled task is the stale-transition token; there is no generation counter and there are no Bool flags.

Derived, never stored:
- `registry.active`: modules whose `signal != .none`, urgent first, then by `priority` descending.
- `rest()`: the state Halo returns to when nothing is happening:
  ```
  hidden                                   if no geometry
  flash(.agents)                           if fullscreen and agents is urgent (an agent alert shows over fullscreen)
  hidden                                   if fullscreen && !hasNotch
  idle                                     if fullscreen (notch screen)
  flash(m)                                 if registry.active.first is urgent (m)
  activity(registry.active.first.id)       if registry.active is non-empty
  idle                                     otherwise
  ```
- Peek content and size follow `rest()`. In `.activity` and `.peek`, if `registry.active.count >= 2` the wings split: left = first module's `compactLeading`, right = second module's `compactLeading`. With one module: left = its `compactLeading`, right = its `compactTrailing`.
- `openTarget()`: the module a hover or click opens = the flashing module, else `registry.active.first`, else the `lastModule` UserDefault, else `registry.modules.first`.

### 2.2 Motion Tokens

All notch animation goes through `HaloMotion` (in `Theme.swift`), which maps to Kit tokens and returns `nil` under Reduce Motion via `MT.Motion.allowed`:

| `HaloMotion` | Kit token | Used for |
|---|---|---|
| `open` | `MT.Motion.panel` (spring 0.3 / 0.85) | every transition that grows the shape |
| `close` | `MT.Motion.value` (smooth 0.45, a zero-bounce spring) | every transition that shrinks the shape |
| `nudge` | `MT.Motion.quick` (easeInOut 0.15) | content leaving, tab change, hover fills, hidden fade |
| `contentIn(after:)` | `MT.Motion.quick.delay(d)` | content arriving, with `openDelay = 0.08` or `closeDelay = 0.20` |

Timings (the only non-token motion numbers, defined once in `HaloMotion`): `hoverDwell = 300 ms`, `exitGrace = 120 ms`, `flashHold = 3 s`, `dropSettle = 100 ms`, `hapticGap = 500 ms`.

Why these, from the Canopy study:
- **Asymmetry is the feel.** Canopy opens with a lively spring and closes critically damped. Halo gets the same asymmetry from tokens: `panel` is the faster, springier one (open), `value` is a no-bounce settle (close). A close that bounces looks like the shape is unsure whether to leave.
- **Overshoot.** `panel` at damping 0.85 overshoots well under 1%, far less than Canopy's 0.65. That is the one place tokens cost character. It is isolated in `HaloMotion.open`: if a bouncier `notch` token is ever added to `tokens.json` and Kit, that one line changes. Do not write a local spring.
- **Never animate the window.** Only the shape's four numbers animate, inside a fixed transparent panel. That is why it stays fluid.
- **Corner morphing.** Radii ride the same spring as the size (one `animatableData`), so corners and outline arrive together; the clamp in 1.4 stops overshoot from denting a corner.
- **Content never fights the shape.** Content leaves fast and arrives late: outgoing content fades with `nudge` (gone in the first third of the morph), incoming content fades in with `contentIn` after a short delay, into a shape that is already nearly its final size. Expanded content is laid out once at its final size, pinned to the top and clipped by the shape: the shape reveals it, it never reflows. It also scales from `HaloMetrics.contentRestScale` to 1 (anchor `.top`) with the open spring.
- **No matched geometry.** One shape, interpolated numbers.
- **Haptic.** `NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)` on entering `.peek` and on an accepted drop, at most once per `hapticGap`.

### 2.3 Transitions

Each row is applied as `pending?.cancel(); withAnimation(animation) { state = new }`.

| # | From | Trigger | To | Shape animation | Content |
|---|---|---|---|---|---|
| 1 | hidden | geometry available and not (fullscreen && notchless) | `rest()` | `nudge` (opacity) | - |
| 2 | any | screen lost, or fullscreen on notchless | hidden | `nudge` (opacity) | - |
| 3 | idle | `registry.active` becomes non-empty | activity(m) | `open` | wings `contentIn(openDelay)` |
| 4 | activity(m) | `registry.active` becomes empty | idle | `close` | wings `nudge` out |
| 5 | activity(a) | top active module changes | activity(b) | none (same size) | wings cross-fade `nudge` |
| 6 | idle, activity, flash | `flash(m)` called, or a module turns urgent | flash(m) | `open` | wide pill `contentIn(openDelay)` |
| 7 | flash(m) | `flashHold` elapsed, module not urgent | `rest()` | `close` | pill `nudge` out, wings `contentIn(closeDelay)` |
| 8 | idle, activity | pointer enters `hitRect` | peek | `open`, haptic | unchanged |
| 9 | flash(m) | pointer enters `hitRect` | expanded(m) | `open` | as row 10 |
| 10 | peek | pointer still inside after `hoverDwell`, or click at once | expanded(`openTarget()`) | `open` | resting content `nudge` out; strip and module `contentIn(openDelay)` |
| 11 | peek | pointer outside for `exitGrace` | `rest()` | `close` | unchanged |
| 12 | expanded(a) | tab click or `expand(b)` | expanded(b) | none | module a `nudge` out, module b `contentIn(openDelay)` |
| 13 | expanded | pointer outside `hitRect` for `exitGrace` with no mouse button down, or `collapse()` | `rest()` | `close` | module `nudge` out, wings `contentIn(closeDelay)` |
| 14 | idle, activity, flash, peek | `dragNear(true)` | dropTarget | `open` | drop overlay `contentIn(openDelay)` |
| 15 | dropTarget | `dropped(urls)` with at least one file URL | expanded(.tray) | none | overlay `nudge` out, tray `contentIn(openDelay)`, haptic |
| 16 | dropTarget | `dragNear(false)` (left the guard rect, or mouse up) after `dropSettle` and still dropTarget | `rest()` | `close` | overlay `nudge` out |
| 17 | idle, activity, flash, peek | `expand(m)` from a module | expanded(m) | `open` | as row 10 |

Rules that close the gaps:
- `flash(m)` is ignored in `expanded`, `dropTarget`, `hidden`, and in fullscreen. A new flash replaces the current one and restarts the hold. An urgent module holds `.flash` with no timer until its signal changes.
- Any change in `registry.active` while in `idle`, `activity` or `flash` re-applies `rest()` (rows 3 to 6). While in `peek` or `expanded` nothing changes state; the next return to `rest()` picks it up.
- **A held mouse button blocks collapse** (`NSEvent.pressedMouseButtons != 0`): scrubbing and dragging a file out of the tray never close the notch mid-gesture. The check re-runs on mouse up.
- `dragNear(true)` is ignored in `expanded`, so dragging a file out of the tray does not re-trigger the drop target.
- On `expanded(m)`, write `m.rawValue` to the `lastModule` default.
- The module's `expanded()` view exists only while state is `.expanded(thatModule)`. Its `.task` and `.onAppear` are therefore "the notch opened on me", and its timelines stop when it closes.

Pure logic kept testable (`nonisolated static`, checked by `--self-check`): `NotchLogic.rest(active:fullscreen:hasNotch:hasGeometry:)` and `HaloMetrics.shape(for:resting:)`.

---

## 3. Visual Design

### 3.1 Type And Colour

Kit has no type tokens, so `HaloType` (in `Theme.swift`) is the only place font sizes exist:

| Token | Font | Use |
|---|---|---|
| `display` | 30 medium, rounded, monospaced digits | temperature, timer countdown |
| `lyric` | 15 semibold | current lyric line |
| `title` | 13 semibold | track title, place name, headings |
| `body` | 12 regular | artist, descriptions |
| `caption` | 11 medium | secondary values, chips, tile names |
| `micro` | 10 semibold, monospaced digits | everything inside a collapsed pill, time labels |
| `label` | 9 semibold, uppercase, tracking `HaloType.labelTracking` (1.8) | section labels (family style) |

Colour roles: primary text and glyphs `Color.mtInk`; secondary `Color.mtInkMuted`; dividers and the shape stroke `Color.mtHairline`; wells and chips `Color.mtFillInset`; hover `Color.mtFillHover`; ring tracks `Color.mtRingTrack`; status `mtGood` / `mtWarn` / `mtBad`, always paired with a symbol or number; `Media.tint` for the waveform, the scrubber fill and the artwork glow. Body `Color.black`. Glass is not used on the notch body (black is what fuses with the cutout).

Every icon-only control has `.help(...)` and `.accessibilityLabel(...)`. Hover feedback uses `.animation(MT.Motion.allowed(MT.Motion.quick), value: hover)`.

### 3.2 Collapsed: Wings (`activity`, `peek`)

```
 notch screen, activity: 285 x 32                     notchless: 76 x 20 capsule
 ┌────────────┬───────────────────────┬────────────┐   ╭──────────────────╮
 │ s8 [36x24] │    hardware notch     │ [36x24] s8 │   │ s8 [24x12][24x12] s8 │
 ╰────────────┴───────────────────────┴────────────╯   ╰──────────────────╯
   wing 50          W 185                 wing 50
```

Each wing shows one slot of `metrics.wingSlot`, vertically centred, leading slot aligned to the outer left, trailing slot to the outer right. Slot content uses `HaloType.micro` and glyphs no taller than the slot. Peek keeps the same content and only grows the shape by `s12 x s6`.

Now Playing in the wings: left = artwork disc (slot height minus 4) inside a 2 pt progress ring (`HaloRing`, tint `Media.tint`); right = the waveform. Timer: left = progress ring, right = remaining time (`4:59`). Music and a timer together: left = timer ring (higher priority), right = artwork disc.

### 3.3 Flash Pill

```
 393 x 32
 ┌─────────────────────────┬────────────────┬─────────────────────────┐
 │ s12 [ leading 84x24 ]   │ hardware notch │   [ trailing 84x24 ] s12 │
 ╰─────────────────────────┴────────────────┴─────────────────────────╯
```

Leading = glyph plus a short name (`AirPods Pro`, `Do Not Disturb`, `Timer`). Trailing = the value (`82%` with a ring, `On`, `Done`). Text truncates in the middle; never wraps.

### 3.4 Expanded Shell (scaffold)

```
 393 x 182 (notch)                                  notchless: 360 x 178, six tabs centred in one 28 pt row
 ┌──────────────────┬────────────────┬──────────────────┐ ─┐
 │ s12 (o)(o)(o)    │ hardware notch │    (o)(o)(o) s12 │  │ strip 32: tabs 24 x 24, gap s4
 ├──────────────────┴────────────────┴──────────────────┤ ─┤ s6
 │ s18 ┌──────────────────────────────────────────┐ s18 │  │
 │     │        module content  357 x 132         │     │  │ body 150
 │     └──────────────────────────────────────────┘     │  │
 ╰──────────────────────────────────────────────────────╯ ─┘ s12
```

- Tab order (registry order): left of the notch `Now Playing`, `Lyrics`, `Timer`, `Notes`; right of the notch `Weather`, `Devices`, `Tray`, `Controls`. Each side's tabs are centred in its `tabStrip` (room for `tabsPerSide = 4`: 132 pt), so open is 449 x 182 on this Mac and content 413 x 132. The flash pill keeps the three-tab `sideStrip` (104).
- Tab: 24 x 24 circle hit area, SF Symbol 12 pt semibold. Selected: `mtInk` glyph on `mtFillHover`. Unselected: `mtInkMuted`, `mtFillHover` on hover. A 4 pt `mtInk` dot under the tab when that module's `signal != .none`. `.help(module.title)`.
- The shell gives the module view exactly `metrics.content` and clips it. Modules do not draw their own background, title bar or outer padding.
- The seventh tab (Notes) widened the open strip (`tabsPerSide`); the eighth (Controls) fit without change. Link, HUD and Keep Awake have no tab.
- Controls page: left column the volume slider, then one brightness slider per display, each named at its end (`MacBook` when `Brightness.read()` works, then each external monitor; a monitor without DDC shows `<name>: Monitor brightness not available: turn on DDC/CI in the monitor's menu`), then the menu's pop-up items (`Keep Awake: <state>` with the menu's options) and actions (`Pick Color` with the last swatch and hex); right column every setting switch (`Open at Login`, `Lock Screen Widgets`, `Lyrics Under The Notch`, `Volume And Brightness HUD`). Built from `appSettings()` and each `MenuContributor`'s items, so the menu and the page never disagree.

### 3.5 Shared Components (scaffold, `Components.swift`)

Builders use these instead of restyling their own:
- `HaloRing`: circular progress, track `mtRingTrack`, round caps, starts at 12 o'clock, animates with `MT.Motion.value`.
- `HaloIconButton`: plain SF Symbol button with a circular `mtFillHover` hover fill. Sizes `.small` (24 hit / 12 pt glyph), `.regular` (28 / 14), `.large` (36 / 20).
- `HaloChip`: capsule on `mtFillInset`, `HaloType.caption`, hover `mtFillHover`.
- `HaloLevelBar`: every slider and the Now Playing scrubber. Interactive ones carry a round knob (`HaloMetrics.knob` 10 pt) at the value, 13 pt only while dragged (a tap does not grow it). No per-frame work.
- `HaloEmptyState`: centred column: 20 pt `mtInkMuted` symbol, `title` line, optional `body` detail in `mtInkMuted` (max 2 lines), optional `HaloChip` action. Every empty and error state in every module uses it.

### 3.6 Now Playing (expanded)

```
 357 x 132
 ┌────────┐  Title, 1 line, title                       ▂▅▃▆▂   waveform 23 x 16
 │artwork │  Artist · Album, 1 line, body, muted
 │ 64x64  │                                             (app icon 20, opens the player)
 └────────┘
   s10
 0:42  ━━━━━━━━━●──────────────────────────────  3:12            scrubber: bar 4, hit 16, micro labels
   s6
                  ⏮          ⏯          ⏭                        large button centre, regular either side
```

- Artwork: 64 x 64, `Radius.card`, continuous corners. Behind it a blurred copy tinted `Media.tint` (blur `s18`, half opacity) gives the glow. No artwork: the source app's icon on `mtFillInset`. Track change: cross-fade with `MT.Motion.value`.
- Title and artist that do not fit drift to their end and back as a marquee (only while the page is open); under Reduce Motion they truncate with a tail.
- Scrubber: track `mtRingTrack`, fill `Media.tint ?? .mtInk`, a knob only on hover. Position comes from `TimelineView(.periodic(from: .now, by: 0.5))` and `track.position()`, paused when not playing. Dragging updates a local value and calls `media.send(.seek(_:))` once on release. Hidden when `duration == nil`.
- Controls: `backward.fill`, `play.fill` / `pause.fill`, `forward.fill`. Shuffle and repeat buttons sit at the row's ends only when the source is Music or Spotify and Halo could read their modes (`Media.modes` not nil): never for browsers. The modes are read by AppleScript when the source changes and on every `com.apple.Music.playerInfo` / `com.spotify.client.PlaybackStateChanged` (Music's leaves the modes out, so it is a trigger, not the data), and set by AppleScript. Repeat cycles off, all, one (Spotify: off, all). A player that is not running is never launched. Automation is asked per app the first time.
- Two fingers swiped sideways on the notch (any state, pointer on the shape) skip a track: left = next, right = previous, once per swipe, never from momentum (`SwipeSkip`, 50 pt).
- Waveform: 5 bars, 3 pt wide, 2 pt gap, full-round caps, heights 3 to 16. **Decorative, not an FFT** (a real one needs an audio tap and a permission; that arrives with the EQ milestone). `TimelineView(.animation(minimumInterval: 1/12, paused: !playing))`, each bar a sum of two sines with a per-bar phase. Paused or Reduce Motion: bars rest at 3 pt. API `Waveform(playing: Bool, tint: Color, levels: [CGFloat]? = nil)`: `levels` is the seam for real audio later.
- Empty states (`HaloEmptyState`): `.idle` → `music.note`, `Nothing Playing`. `.unavailable` → `music.note.slash`, `Now Playing Unavailable`, detail `macOS did not report playback.` `.starting` → nothing drawn.

### 3.7 Lyrics (expanded)

```
 357 x 132, three lines centred vertically, top and bottom 20% faded by a gradient mask
            previous line                         body, mtInkMuted
        The Current Line, Up To Two Lines         lyric, mtInk
              next line                           body, mtInkMuted
```

- Line change: the stack slides up one line with `MT.Motion.allowed(MT.Motion.panel)`.
- A line with empty text is an interlude: three 4 pt dots in `mtInkMuted`, not a blank row.
- Clicking a line seeks to it (`media.send(.seek(line.time))`).
- States: loading → three `mtFillInset` bars (widths 60%, 80%, 50%); plain → the text in a `ScrollView`, `body`, with a `label` reading `NOT SYNCED`; instrumental → `pianokeys`, `Instrumental`; missing → `text.badge.xmark`, `No Lyrics Found`; no track → `quote.bubble`, `Nothing Playing`.
- Lyrics never signal. Compact views are empty.

### 3.8 Devices (expanded)

```
 357 x 132
   ( 82 )      ( 91 )   ( 88 )   ( 100 )
    Mac          L        R       Case         rings 48 x 48, 4 pt line, percent in micro at centre
   MACBOOK       AIRPODS PRO                   label
   On Battery    Output: AirPods Pro           caption, mtInkMuted
```

- Ring tint: `mtInk` normally, `mtWarn` at 20% or less, `mtBad` at 10% or less, `mtGood` while charging with a `bolt.fill` glyph over the ring's top.
- Headphones with only a main level: one ring. Missing values: the ring shows its track and `--`.
- No internal battery: the Mac ring is omitted. No headphones: only the Mac ring and `Output: <device name>`. Neither: `HaloEmptyState("hifispeaker", "Playing Through <name>")`.
- Flashes: headphones became the output (leading `airpodspro` or `headphones` + name, trailing lowest of L/R as ring + `82%`); Mac battery crossing 20% and 10% while discharging (leading `battery.25` + `Low Battery`, trailing `20%`); power plugged or unplugged (leading `bolt.fill` + `Charging` or `battery.75` + `On Battery`, trailing percent).

### 3.9 Weather (expanded)

```
 357 x 132
  ☁︎  52°                 Cupertino                    symbol 28, display temp; place in title
                          Heavy Rain                    body, mtInkMuted
                          H 61°   L 48°                 caption
                          Feels Like 50°                caption, mtInkMuted
  UPDATED 25 MIN AGO                                    label, only when older than 20 minutes
```

- One table maps WMO `weather_code` + `isDay` to an SF Symbol and a Title Case condition name.
- States: loading with no cache → `cloud`, `Loading Weather`; `needsCity` → `location.slash`, `Location Is Off`, action `Open Location Settings`; failed with no cache → `wifi.slash`, `Weather Unavailable`; failed with cache → the cached reading plus the age label.
- Weather never signals.

### 3.10 Timer And Focus (expanded)

```
 357 x 132
 ┌────────────── timer, about 2/3 ─────────────┐ │ ┌──── focus, 1/3 ────┐
 │ idle:      [1 Min] [5 Min] [10 Min] [25 Min] │ │ │   moon.fill (20)    │
 │ running:   ( ring 72, "4:59" inside )  ⏸  ✕  │ │ │   Do Not Disturb    │  title
 │ paused:    ( ring dimmed )            ▶  ✕  │ │ │   FOCUS             │  label
 │ finished:  Time Is Up          [Dismiss]     │ │ └────────────────────┘
 └──────────────────────────────────────────────┘ │  hairline divider
```

- Countdown text: `Text(timerInterval:countsDown:)` while running (no view tick), `HaloType.display` scaled down inside the ring via `.minimumScaleFactor`. No model tick.
- The ring (wing and page) is `CountdownRing`: a `CAShapeLayer` whose `strokeEnd` runs one `CABasicAnimation` from now to the end (10 fps range), re-laid out only on start, pause, resume and wake. Never a SwiftUI tick or spring.
- Focus card: on → symbol + name; off → `moon`, `Focus Off`, muted; unknown → `lock`, `Focus Unknown`, action `Grant Access`.
- Signals: running or paused → `.ambient` (leading = ring, trailing = remaining time; paused shows `pause.fill` in place of the ring's centre). Finished → `.urgent` (leading `bell.fill` + `Timer`, trailing `Done`) and the sound plays once; hovering opens the timer page with `Dismiss`.
- Focus change → `flash` (leading = symbol + name, trailing `On` or `Off`). Not on the first read after launch.

### 3.11 Tray (expanded) And Drop Overlay

```
 357 x 132
 3 FILES                                         Clear      label left, HaloChip right
 ┌──────┐ ┌──────┐ ┌──────┐
 │ icon │ │ icon │ │ icon │   → horizontal scroll           tile 72 x 92: icon 40, name caption 2 lines
 │ name │ │ name │ │ name │                                 hover: mtFillHover, small x button top right
 └──────┘ └──────┘ └──────┘
```

- Tile: `NSWorkspace.shared.icon(forFile:)` (never QuickLook thumbnails: reading file contents would prompt for Desktop/Documents/Downloads). On hover, over the name: Quick Look (`QLPreviewPanel`) and AirDrop (`NSSharingService .sendViaAirDrop`, files only); both are clicks, so a prompt there is the owner's doing. `.onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }`. `.help(url.path)`. Double-click opens the file.
- Empty: `HaloEmptyState("tray", "Tray Is Empty", detail: "Drag files onto the notch to hold them here.")`.
- Drop overlay (scaffold draws it for `.dropTarget`, in the content area): a dashed `mtHairline` rounded rect (`Radius.card`), `tray.and.arrow.down` 28 pt, `Drop To Hold` in `title`. The dash lightens to `mtInk` while the pointer is inside the shape.
- The tray never signals in this build.

---

## 4. Architecture

### 4.1 Target Layout

```
Halo/
  AGENTS.md  Package.swift  Info.plist  build.sh  .gitignore
  docs/SPEC.md
  Vendor/mediaremote-adapter/        upstream at commit 14eed93, minus .git, with LICENSE
  Sources/Halo/
    main.swift            app start, AppDelegate, --self-check
    Theme.swift           HaloMotion, HaloType
    Geometry.swift        NotchGeometry, HaloMetrics, ShapeSpec, NotchShape
    Module.swift          ModuleID, HaloSignal, PillSlot, HaloModule, FileDropReceiver, ModuleRegistry, HaloContext
    NotchController.swift NotchState, NotchLogic, NotchController
    NotchPanel.swift      NotchPanel, NotchHostView, NotchHostingView, monitors, right-click menu
    NotchView.swift       shape, wings, flash pill, expanded shell, tabs, drop overlay
    Components.swift      HaloRing, HaloIconButton, HaloChip, HaloEmptyState
    Support.swift         HaloPaths, Shell
    Modules/
      Media.swift         Track, MediaState, MediaCommand, Media (adapter stream, commands, artwork, tint)
      NowPlaying.swift    NowPlayingModule, its views, Waveform
      Lyrics.swift        LyricLine, LyricsState, parseLRC, currentIndex, Lyrics, LyricsModule, its views
      Devices.swift       MacBattery, Headphones, OutputState, DevicesModule, its views
      Weather.swift       WeatherPlace, WeatherReading, WeatherState, WeatherModule, its views
      Timer.swift         TimerState, TimerModule, its views
      Focus.swift         FocusState, FocusMonitor
      Tray.swift          TrayStore, TrayModule, its views
    Link/
      Link.swift          LinkModule (HaloLinkHost: pairing, files, clipboard, Now Playing, requests), SystemVolume, its views
      LinkCheck.swift     LinkCheck: `--link-check <folder>`, the link headless for the iPhone end-to-end test
```

`Package.swift` is Pier's with the name changed (`path: "Sources/Halo"`, `.swiftLanguageMode(.v5)`, dependency `../../Kit`). No `resources:`; `build.sh` copies bundle files by hand. No test target (family convention): logic is checked by `Halo --self-check`.

### 4.2 Module Contract (`Module.swift`, exact)

```swift
import SwiftUI
import MacToolsKit

enum ModuleID: String, CaseIterable, Codable {
    case nowPlaying, lyrics, timer, notes, weather, devices, tray   // this order is the tab order
    case link, hud, awake                                            // no tab (showsTab false)
}

/// What a module wants from the collapsed notch right now.
enum HaloSignal: Equatable {
    case none       // nothing to show
    case ambient    // show my wing views while resting (music playing, timer running)
    case urgent     // hold the wide pill until I change this (timer finished)
}

/// Which collapsed slot a compact view is being drawn in. Sizes: metrics.wingSlot, metrics.flashSlot.
enum PillSlot { case wing, flash }

@MainActor
protocol HaloModule: AnyObject {
    var id: ModuleID { get }
    var title: String { get }          // Title Case; tab tooltip and accessibility label
    var symbol: String { get }         // SF Symbol name for the tab
    var priority: Int { get }          // higher wins the wings when several modules signal
    var signal: HaloSignal { get }     // must read @Observable state, so the registry sees changes

    func start(_ halo: HaloContext)    // called once at launch, after every module exists
    func stop()                        // called from applicationWillTerminate

    func compactLeading(_ slot: PillSlot) -> AnyView    // left of the notch
    func compactTrailing(_ slot: PillSlot) -> AnyView   // right of the notch
    func expanded() -> AnyView                          // fills metrics.content; exists only while open on this module

    func selfCheck()                   // precondition-based checks of pure logic; no I/O, no network
}

extension HaloModule {
    var priority: Int { 0 }
    var signal: HaloSignal { .none }
    func stop() {}
    func compactLeading(_ slot: PillSlot) -> AnyView { AnyView(EmptyView()) }
    func compactTrailing(_ slot: PillSlot) -> AnyView { AnyView(EmptyView()) }
    func selfCheck() {}
}

/// A module that takes files dropped on the notch. The first registered conformer receives them.
@MainActor
protocol FileDropReceiver: AnyObject {
    func receive(_ urls: [URL])
}

@MainActor @Observable
final class ModuleRegistry {
    let modules: [any HaloModule]                       // tab order
    init(_ modules: [any HaloModule])
    func module(_ id: ModuleID) -> (any HaloModule)?
    /// Modules whose signal is not .none: urgent first, then priority descending, then tab order.
    var active: [any HaloModule] { get }
}

/// Everything a module may reach. Handed to start(_:); keep the reference.
@MainActor
final class HaloContext {
    let notch: NotchController
    let media: Media
    let registry: ModuleRegistry
    init(notch: NotchController, media: Media, registry: ModuleRegistry)
}

extension EnvironmentValues {
    @Entry var haloMetrics: HaloMetrics = .fallback     // set by NotchView on every module view
}
```

Module rules:
- Each module is `@MainActor @Observable final class <Name>Module: HaloModule` with `init()` taking no arguments. Fixed values per module:

| Type | `id` | `title` | `symbol` | `priority` | Signals |
|---|---|---|---|---|---|
| `NowPlayingModule` | `.nowPlaying` | `Now Playing` | `music.note` | 50 | `.ambient` while `media.track?.playing == true` |
| `LyricsModule` | `.lyrics` | `Lyrics` | `quote.bubble` | 0 | never |
| `TimerModule` | `.timer` | `Timer` | `timer` | 70 | `.ambient` running or paused, `.urgent` finished; flashes on Focus change |
| `WeatherModule` | `.weather` | `Weather` | `cloud.sun` | 0 | never |
| `DevicesModule` | `.devices` | `Devices` | `headphones` | 60 | never ambient; flashes (3.8) |
| `TrayModule` (also `FileDropReceiver`) | `.tray` | `Tray` | `tray` | 0 | never |

- Views are private to the module's file and take the module (or the context) as a `let`. They read `@Environment(\.haloMetrics)`.
- A module never touches `NSPanel`, monitors, or another module's types. Cross-module reach is only `HaloContext`.
- To raise the wide pill for `flashHold`: `halo.notch.flash(id)`. During a flash the shell draws `compactLeading(.flash)` and `compactTrailing(.flash)`, so those must render the event that just happened.

### 4.3 Shell Types (scaffold, exact public surface)

```swift
// Geometry.swift
struct NotchGeometry: Equatable {
    let screenFrame: CGRect
    let hasNotch: Bool
    let notch: CGSize            // W x H; W == 0 when notchless
    let topOffset: CGFloat
    var centreX: CGFloat { screenFrame.midX }
    init(screen: NSScreen)
    @MainActor static func target() -> NotchGeometry?
}

struct ShapeSpec: Equatable {
    var size: CGSize
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var opacity: Double          // 0 only for idle on a notchless screen and for hidden
    var openness: Double         // 0 collapsed, 1 expanded or dropTarget: drives stroke and shadow
}

struct HaloMetrics: Equatable {
    let hasNotch: Bool
    let notch: CGSize
    let topOffset: CGFloat
    init(_ geometry: NotchGeometry)
    static let fallback: HaloMetrics            // the 185 x 32 notch; previews and the environment default
    var wing: CGFloat { get }
    var sideStrip: CGFloat { get }
    var wingSlot: CGSize { get }
    var flashSlot: CGSize { get }
    var stripHeight: CGFloat { get }
    var expanded: CGSize { get }
    var content: CGSize { get }
    var container: CGSize { get }
    static let contentRestScale: CGFloat        // 0.94
    static let shadowOpacity: Double            // 0.35
    nonisolated func shape(for state: NotchState, resting: NotchState) -> ShapeSpec
}

struct NotchShape: Shape {                      // animatableData: width, height, topRadius, bottomRadius
    var width: CGFloat, height: CGFloat, topRadius: CGFloat, bottomRadius: CGFloat
    var concave: Bool
    var topOffset: CGFloat
}

// NotchController.swift
enum NotchLogic {
    nonisolated static func rest(active: [(id: ModuleID, signal: HaloSignal)],
                                 fullscreen: Bool, hasNotch: Bool, hasGeometry: Bool) -> NotchState
}

@MainActor @Observable
final class NotchController {
    private(set) var state: NotchState          // starts .hidden
    private(set) var metrics: HaloMetrics
    init(registry: ModuleRegistry)

    // For modules
    func flash(_ id: ModuleID)                  // wide pill for HaloMotion.flashHold; see 2.3 for when it is ignored
    func expand(_ id: ModuleID)                 // open on a module
    func collapse()                             // back to rest

    // For NotchPanel only
    func pointer(inside: Bool)
    func click()
    func dragNear(_ near: Bool)
    func dropped(_ urls: [URL])
    func place(_ geometry: NotchGeometry?, fullscreen: Bool)
    var hitRect: CGRect { get }                 // screen coordinates, for the current state
    var guardRect: CGRect { get }
}

// Theme.swift
enum HaloMotion {
    static var open: Animation? { get }         // MT.Motion.allowed(MT.Motion.panel)
    static var close: Animation? { get }        // MT.Motion.allowed(MT.Motion.value)
    static var nudge: Animation? { get }        // MT.Motion.allowed(MT.Motion.quick)
    static func contentIn(after delay: Double) -> Animation?
    static let openDelay: Double                // 0.08
    static let closeDelay: Double               // 0.20
    static let hoverDwell: Duration             // 300 ms
    static let exitGrace: Duration              // 120 ms
    static let flashHold: Duration              // 3 s
    static let dropSettle: Duration             // 100 ms
    static let hapticGap: Duration              // 500 ms
}

enum HaloType {
    static let display: Font, lyric: Font, title: Font, body: Font, caption: Font, micro: Font, label: Font
    static let labelTracking: CGFloat           // 1.8
}

// Components.swift
struct HaloRing: View {
    init(progress: Double, lineWidth: CGFloat = 3, tint: Color = .mtInk)      // progress 0...1; fills its frame
}
struct HaloIconButton: View {
    enum Size { case small, regular, large }
    init(_ symbol: String, label: String, size: Size = .regular, action: @escaping () -> Void)   // label = help + accessibility
}
struct HaloChip: View {
    init(_ title: String, symbol: String? = nil, action: @escaping () -> Void)
}
struct HaloEmptyState: View {
    init(_ symbol: String, _ title: String, detail: String? = nil,
         actionTitle: String? = nil, action: (() -> Void)? = nil)
}

// Support.swift
enum HaloPaths {
    static let support: URL      // ~/Library/Application Support/Halo, created on first use
    static let caches: URL       // ~/Library/Caches/com.example.halo, created on first use
}
enum Shell {
    /// Runs a tool off the main thread. nil when it cannot launch or exits non-zero. Never blocks the UI.
    static func run(_ executable: String, _ arguments: [String]) async -> Data?
}
```

How the shell wires up (scaffold):
- `main.swift` follows Pier: top-level `MainActor.assumeIsolated`, `.accessory`, `AppDelegate`. If `CommandLine.arguments.contains("--self-check")`: build the registry, run the scaffold's own checks (`NotchLogic.rest`, `HaloMetrics.shape`) and every module's `selfCheck()`, print `self-check ok`, `exit(0)`, without creating a window or starting anything.
- Launch order: `Media()` → modules → `ModuleRegistry` → `NotchController` → `HaloContext` → `NotchPanel` → `media.start()` → `module.start(halo)` for each → `controller.place(NotchGeometry.target(), fullscreen:)`.
- The module list is one array literal in `main.swift`: `[NowPlayingModule(), LyricsModule(), TimerModule(), WeatherModule(), DevicesModule(), TrayModule()]`. A later module = one new `ModuleID` case, one file, one entry here.
- `NotchController` watches signals with `withObservationTracking { registry.active.map { ($0.id, $0.signal) } } onChange: { Task { @MainActor in … re-arm … } }` and applies 2.3.
- `dropped(_:)` forwards to `registry.modules.compactMap { $0 as? FileDropReceiver }.first?.receive(urls)`, then row 15.
- `applicationWillTerminate`: `media.stop()`, each `module.stop()`. SIGTERM is turned into `NSApp.terminate` as in Pier, so a plain kill still stops the perl child.

### 4.4 Shared Service: `Media` (owned by nowplaying, used by lyrics; exact public surface)

```swift
struct Track: Equatable {
    var title: String
    var artist: String?
    var album: String?
    var duration: Double?          // seconds
    var elapsed: Double            // seconds, measured at `stamp`
    var stamp: Date
    var rate: Double               // 0 when paused
    var playing: Bool
    var bundleID: String           // parentApplicationBundleIdentifier ?? bundleIdentifier
    var key: String { get }        // "\(title)|\(artist ?? "")|\(album ?? "")": identity token for lyrics and artwork
    func position(at now: Date = .now) -> Double   // elapsed + (now - stamp) * rate, clamped to 0...duration
}

enum MediaState: Equatable {
    case starting                  // stream launched, no line yet
    case idle                      // nothing playing
    case active(Track)             // playing or paused
    case unavailable               // adapter missing, or the stream died twice
}

enum MediaCommand { case play, pause, toggle, next, previous, seek(Double) }   // seek in seconds

@MainActor @Observable
final class Media {
    private(set) var state: MediaState          // starts .starting
    private(set) var artwork: NSImage?          // separate from Track so a late image does not churn it
    private(set) var tint: Color?               // average artwork colour, lifted for contrast on black
    var track: Track? { get }                   // the Track when state is .active
    init()
    func start()                                // called by AppDelegate, not by a module
    func stop()
    func send(_ command: MediaCommand)
    func openSourceApp()
}
```

### 4.5 File Ownership

The scaffold runs first and alone. It creates every file below, including a compiling stub at each feature path (a module class with the fixed values from 4.2 and `expanded()` returning a `HaloEmptyState`; for `Media.swift` the full type surface from 4.4 with `state = .unavailable` and empty method bodies). Each feature builder then **replaces its own files whole** and touches nothing else. Feature builders do not build; the integrator does.

| Owner | Files (exclusive) |
|---|---|
| **scaffold** | `Package.swift`, `Info.plist`, `build.sh`, `.gitignore`, `AGENTS.md`, `Vendor/mediaremote-adapter/**`, `Sources/Halo/main.swift`, `Theme.swift`, `Geometry.swift`, `Module.swift`, `NotchController.swift`, `NotchPanel.swift`, `NotchView.swift`, `Components.swift`, `Support.swift`, and the first stub of every file under `Sources/Halo/Modules/` |
| **nowplaying** | `Sources/Halo/Modules/Media.swift`, `Sources/Halo/Modules/NowPlaying.swift` |
| **lyrics** | `Sources/Halo/Modules/Lyrics.swift` |
| **devices** | `Sources/Halo/Modules/Devices.swift` |
| **weather** | `Sources/Halo/Modules/Weather.swift` |
| **timerfocus** | `Sources/Halo/Modules/Timer.swift`, `Sources/Halo/Modules/Focus.swift` |
| **tray** | `Sources/Halo/Modules/Tray.swift` |
| **controls** | `Sources/Halo/Modules/Controls.swift` (the Controls tab: draws the menu's own items, names no other module's type) |
| **lockscreen** | `Sources/Halo/LockScreen/` (target `HaloLockScreen`: the private-API Space, the only SkyLight code), `Sources/Halo/LockLayer.swift` (Halo's widgets, owned by `AppDelegate`, not a module), `Sources/HaloLockProbe/` (docs/LOCKSCREEN.md) |
| **integrator** | may edit any file to make it build and pass section 7; `docs/SPEC.md` stays in step with what ships |

Rules for parallel work:
- A feature builder needing something the scaffold does not offer writes it privately in its own file (`private`/`fileprivate`), and lists it in its report so the integrator can hoist a duplicate. It does not edit scaffold files.
- All non-view top-level names in a feature file are either listed in 4.1 or `private`/`fileprivate`, so six files written blind cannot collide.
- `Info.plist` usage strings and `build.sh` are scaffold-owned and already contain everything section 6 lists.

### 4.6 Data And Defaults

| Where | What | Owner |
|---|---|---|
| UserDefaults `lastModule` | raw `ModuleID` last opened | scaffold |
| UserDefaults `timerEnd` (Double, epoch), `timerTotal`, `timerRemaining` | timer persistence | timerfocus |
| UserDefaults `weatherCity` (String) | optional manual city, set by hand with `defaults write` | weather |
| `HaloPaths.support/weather.json` | last `WeatherReading` and resolved coordinates | weather |
| `HaloPaths.support/tray.json` | array of file paths | tray |
| `HaloPaths.support/notes.json` | `[Note]` (id, text, edited ISO 8601), newest first | notes |
| UserDefaults `monitorBrightness` (`[vendor-model-serial: Double]`) | each external monitor's last written brightness | hud |
| UserDefaults `hudKeys`, `lyricsUnderNotch`, `awakeUntil`, `awakeDisplay`, `awakeClosedLid` | settings and Keep Awake | hud, lyrics, awake |
| `weather.json` reading also keeps `aqi` (US AQI), `sunrise`, `sunset` (today and tomorrow) for the lock screen | | weather |
| UserDefaults `lockScreenWidgets` (Bool, default true), `lastColour` (hex) | lock screen layer on/off; last picked colour | lockscreen, hud |
| `~/Library/Logs/Halo/LockScreen.log`, `HUD.log` | every lock/unlock/display sleep and panel visibility; HUD tap start/fail and brightness keys | lockscreen, hud |
| `HaloPaths.caches/lyrics/<sha256 of track key>.json` | lyric hits | lyrics |

Added for the iPhone link (milestone "iPhone companion"): `HaloModule.showsTab` (default true; the link has no tab because the strip holds six), `TimerStarter` (the timer module conforms; the link starts the notch timer through it), `PhoneLink` (the link conforms; the tray's Send to iPhone and the right-click menu reach it through `registry.phone`). A module still never names another module's type.

### 4.7 Seams For Later Milestones

- **Per-app EQ**: a new module (`ModuleID` case + file) plus an audio-tap service in `HaloContext`; `Waveform(levels:)` already accepts real levels.
- **Custom lock screen**: a separate window controller beside `NotchPanel`; reads `Media`. Nothing in the shell assumes it is the only window.
- **iPhone photo catch**: a second `FileDropReceiver`-style source that calls `TrayModule.receive(_:)`; the tray already holds plain file URLs.

---

## 5. Feature Plans

### 5.1 Media (`Media.swift`, nowplaying)

Approach: the open-source **mediaremote-adapter** (BSD 3-Clause). `/usr/bin/perl` is an Apple binary still entitled to talk to MediaRemote; the script loads the bundled `MediaRemoteAdapter.framework` and prints JSON. The framework is bundled, never linked. No TCC prompt, no helper with an Apple-looking bundle id.

Bundling (scaffold, in `build.sh`): source vendored at `Vendor/mediaremote-adapter/` from the scratch clone `…/scratchpad/halo/upstream/mediaremote-adapter` (commit `14eed9389241d06e29f7326c19e9ebc6ec8a5f36`), without `.git`, with `LICENSE`.

```sh
ADAPTER=build/adapter
if [ ! -d "$ADAPTER/MediaRemoteAdapter.framework" ]; then
  cmake -S Vendor/mediaremote-adapter -B "$ADAPTER" -DCMAKE_BUILD_TYPE=Release
  cmake --build "$ADAPTER" --target MediaRemoteAdapter
fi
mkdir -p "$APP/Contents/Frameworks"
cp -R "$ADAPTER/MediaRemoteAdapter.framework" "$APP/Contents/Frameworks/"
cp Vendor/mediaremote-adapter/bin/mediaremote-adapter.pl "$APP/Contents/Resources/"
cp Vendor/mediaremote-adapter/LICENSE "$APP/Contents/Resources/mediaremote-adapter-LICENSE.txt"
codesign --force --sign "${IDENTITY:--}" "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"   # inside-out: framework first
codesign --force --options runtime --sign "${IDENTITY:--}" "$APP"
```

`cmake` is `/opt/homebrew/bin/cmake`. If the adapter cannot be built (cmake missing, or compiling vendored code is not approved), `build.sh` prints a warning and continues without it: Halo then shows `.unavailable`, everything else works. The licence text ships in the bundle (clause 2); the author's name is never used to promote Halo (clause 3).

Process lifecycle:
- Paths: `Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl")` and `Bundle.main.privateFrameworksURL/MediaRemoteAdapter.framework`. Either missing (always the case under `swift run`) → `.unavailable`.
- Stream: one long-lived `Process`: `/usr/bin/perl <pl> <fw> stream --micros --debounce=100`, stdout to a `Pipe`, stderr to `nullDevice`. Read with `for try await line in pipe.fileHandleForReading.bytes.lines` (lines exceed the pipe chunk size; never treat one read as one line).
- `terminationHandler` → main actor → start again after 2 s. A death of a stream that lived under 30 s, straight after another, → `.unavailable`, and from then a retry every 60 s for as long as Halo runs (mediaremoted can be late at login or crash). Only a stream that lived 30 s resets the count: a line proves nothing, because the adapter prints one right after launch.
- Artwork: the reader task is detached. It takes `artworkData` out of each line (the base64 is never kept), and when it changed decodes a 256 px thumbnail with ImageIO and computes the tint from it, all off the main thread. Lines are applied in order, which is what keeps an image off a later track.
- `stop()` clears the handler and terminates the child.

Parsing: each line is `{"type":"data","diff":Bool,"payload":{…}}`, parsed with `JSONSerialization` into `[String: Any]` kept across lines.
- `diff == false`: payload replaces the kept dictionary. `{}` means nothing is playing → `.idle`, clear artwork.
- `diff == true`: merge; a `null` value removes the key.
- Build a `Track` only when `title` and `bundleIdentifier` are present. With `--micros`: `durationMicros`, `elapsedTimeMicros`, `timestampEpochMicros` (divide by 1 000 000). `rate = playing ? (playbackRate > 0 ? playbackRate : 1) : 0`. Missing timestamp → the time the line arrived.
- Artwork (`artworkData`, base64) often arrives in a later line: decode only when the string changed; clear it when `track.key` changes; never blank on `playing: false`.
- Assign `state` only when it actually changed.

Artwork fallback: if no adapter artwork 1.5 s after a key change and `artist != nil`: one `GET https://itunes.apple.com/search?term=<artist title>&media=music&entity=song&limit=5`, take the first result whose `artistName` and `trackName` match case-insensitively, swap `100x100bb` for `600x600bb`. Drop the result unless the key still matches and no adapter artwork arrived meanwhile. Still nothing: the view shows the source app icon.

`tint`: when `artwork` changes, `CIAreaAverage` over the image → HSB → brightness forced to 0.9, saturation capped at 0.6. `nil` with no artwork.

Commands: each is a one-shot `Process`, output to `nullDevice`: `send 0` play, `1` pause, `2` toggle, `4` next, `5` previous, `seek <Int(seconds x 1_000_000)>`. `.toggle` flips the local `Track` at once (`elapsed = position()`, `stamp = .now`, `playing.toggle()`, `rate`), then the stream settles it. `.seek` also updates the local `elapsed`/`stamp`. `openSourceApp()`: `NSWorkspace.shared.urlForApplication(withBundleIdentifier:)` → `openApplication(at:configuration:)`.

Risk: this rides on a private-API loophole through perl; a macOS update can end it. `.unavailable` must look deliberate (3.6).

### 5.2 Lyrics (`Lyrics.swift`, lyrics)

```swift
struct LyricLine: Equatable { var time: Double; var text: String }

enum LyricsState: Equatable {
    case none                               // no track, or not looked up
    case loading(key: String)
    case synced(key: String, [LyricLine])
    case plain(key: String, String)
    case instrumental(key: String)
    case missing(key: String)
}

func parseLRC(_ lrc: String) -> [LyricLine]
func currentIndex(_ lines: [LyricLine], at position: Double) -> Int?     // lines.lastIndex { $0.time <= position }
```

- Source: lrclib.net, no key. Header `User-Agent: Halo/0.1` and nothing personal.
- Trigger: the expanded view's `.task(id: halo.media.track?.key)`: sleep 0.6 s (skipping through songs fires nothing; task cancellation is the token), then look up. Skip when `artist` or `duration` is nil. Lyrics are fetched only while the Lyrics tab is open.
- Lookup: `GET https://lrclib.net/api/get?track_name=&artist_name=&album_name=&duration=<Int(duration.rounded())>`. On 404: `GET /api/search?track_name=&artist_name=`, take the result with `syncedLyrics != nil` and the smallest `abs(duration - track.duration)` if that is 3 s or less. 429 or a network error → `.missing` for now; never retry in a loop. One lookup per track.
- Record fields used: `duration`, `instrumental`, `plainLyrics`, `syncedLyrics`.
- Before assigning a result: drop it unless its key equals the current `track.key`.
- `parseLRC`: stamp regex `\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]`; a line may carry several stamps; `[ar:…]` tags and `<mm:ss.xx>` word stamps are dropped; fractions are 2 or 3 digits; empty-text lines are kept (interludes); sort by time. No ASCII assumptions.
- `selfCheck()`: `parseLRC("[00:01.33] A\n[ar:x]\n[00:07.27][01:10.5] B\n[00:09.99] ")` gives 4 lines at `1.33, 7.27, 9.99, 70.5`, the third with empty text; `currentIndex` is nil before the first stamp.
- Highlight: `TimelineView(.periodic(from: .now, by: 0.25))` → `track.position()` → `currentIndex`; paused when `!track.playing`.
- Cache: memory `[String: LyricsState]` by key; hits also written to `HaloPaths.caches/lyrics/<sha256 of key>.json` (`syncedLyrics`, `plainLyrics`, `instrumental`), no expiry. Misses stay in memory only.

### 5.3 Devices (`Devices.swift`, devices)

```swift
struct MacBattery: Equatable { var percent: Int; var charging: Bool; var onAC: Bool }
struct Headphones: Equatable { var name: String; var left, right, case_, main: Int? }
enum OutputState: Equatable { case builtIn(name: String), headphones(Headphones), other(name: String) }
```

- Output: CoreAudio `AudioObjectAddPropertyListenerBlock` on `kAudioHardwarePropertyDefaultOutputDevice` (main queue, hop with `MainActor.assumeIsolated`); read `kAudioObjectPropertyName` and `kAudioDevicePropertyTransportType` (Bluetooth or BluetoothLE = headphones candidate). No permission.
- Headphone battery: `await Shell.run("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"])`; parse `device_connected[]`, match the entry whose key equals the CoreAudio device name, read `device_batteryLevelLeft/Right/Case/Main` (strings like `"85%"`; tolerate missing keys and odd formats). Poll on each change to a Bluetooth output and again at +3 s and +10 s, then stop; read once more each time the Devices tab opens. Carry a token (the device name at request time); drop stale results. Never IOBluetooth or CoreBluetooth (they prompt).
- Mac battery: `IOPSNotificationCreateRunLoopSource` on the main run loop, `self` through the context pointer; read `IOPSCopyPowerSourcesInfo` → list → description, filter `kIOPSInternalBatteryType`. `nil` on desktops. "Plugged in, not charging" is `onAC && !charging`.
- Not verified live: no headphones were connected during the probe, so the `"NN%"` format is unconfirmed.

### 5.4 Weather (`Weather.swift`, weather)

```swift
enum WeatherPlace: Codable, Equatable { case automatic, manual(name: String, lat: Double, lon: Double) }
struct WeatherReading: Codable, Equatable { var temp, feelsLike, high, low: Double; var code: Int; var isDay: Bool; var place: String; var fetched: Date }
enum WeatherState: Equatable { case loading, ready(WeatherReading), needsCity, failed(last: WeatherReading?) }
```

- Data: Open-Meteo, no key: `https://api.open-meteo.com/v1/forecast?latitude=&longitude=&current=temperature_2m,apparent_temperature,weather_code,is_day&daily=temperature_2m_max,temperature_2m_min&forecast_days=1&temperature_unit=<fahrenheit|celsius>&timezone=auto`. Unit from `Locale.current.measurementSystem`.
- Place: if the `weatherCity` default is set, geocode it once (`https://geocoding-api.open-meteo.com/v1/search?name=&count=1&format=json`), store as `.manual`, and never touch CoreLocation. Otherwise `CLLocationManager` (`kCLLocationAccuracyKilometer`, `requestWhenInUseAuthorization()`, one-shot `requestLocation()`), label from `CLGeocoder.reverseGeocodeLocation`. **The location request is made the first time the Weather tab is opened, not at launch.** Denied or restricted → `.needsCity`; its action opens `x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices`.
- Refresh: when the tab opens with a cache older than 15 minutes; and, so the lock screen's temperature, AQI and sunrise stay current, in the background when the reading is older than 30 minutes: at launch, every 30 minutes (one `Task.sleep`), on wake and on `com.apple.screenIsLocked` (the lock layer reads the module live, so a reading landing after the lock still shows). Background refreshes never raise the Location prompt and never run faster than every 30 minutes. Show the cached reading at once on launch. A request token (an incrementing Int) stops a slow old response overwriting a newer one. `requestLocation()` failure → last cached coordinates.

### 5.5 Timer And Focus (`Timer.swift`, `Focus.swift`, timerfocus)

```swift
enum TimerState: Equatable {
    case idle
    case running(end: Date, total: TimeInterval)
    case paused(remaining: TimeInterval, total: TimeInterval)
    case finished
}

enum FocusState: Equatable { case off, on(name: String, symbol: String), unknown }

@MainActor @Observable
final class FocusMonitor {
    private(set) var state: FocusState      // starts .unknown
    func start(onChange: @escaping (FocusState) -> Void)    // not called for the first read
    func stop()
    nonisolated static func read() -> FocusState
}
```

- Timer: store the end `Date`, never a decrementing counter. Completion is one `Task.sleep` until `end`, re-armed on `didWakeNotification` (already past → finish at once). Finish: `NSSound(named: "Glass")?.play()`, state `.finished`, signal `.urgent`. No `UNUserNotificationCenter` (a prompt, and Focus would mute it; the notch is the alert). Presets `1 Min`, `5 Min`, `10 Min`, `25 Min` as chips: no text field, the panel never takes key focus. Persist to the defaults in 4.6 so a relaunch resumes.
- Focus: read `~/Library/DoNotDisturb/DB/Assertions.json` (`data[0].storeAssertionRecords` non-empty = on; `assertionDetails.assertionDetailsModeIdentifier`) and `ModeConfigurations.json` (`data[0].modeConfigurations[id].mode` → `name`, `symbolImageName`). Watch the **directory** with a `DispatchSource` file-system-object source (files are replaced atomically). Read failure → `.unknown`. `Grant Access` opens `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`. Known limit: a schedule-driven Focus can read as on slightly outside its hours.
- `selfCheck()`: remaining-time maths for running, paused, and an `end` in the past.

### 5.6 Tray (`Tray.swift`, tray)

```swift
@MainActor @Observable
final class TrayStore {
    private(set) var files: [URL]
    func add(_ urls: [URL])         // file URLs only, deduped by standardized path, newest first
    func remove(_ url: URL)
    func clear()
    func prune()                    // drop entries that no longer exist
}
```

- `TrayModule.receive(_:)` → `store.add`. Incoming drag handling, the drop overlay and the state change are the shell's (1.6, 2.3 rows 14 to 16); the tray builder writes no drag-destination code.
- Holds URLs only: never moves, copies or reads the files. Unsandboxed, no bookmarks.
- Persist `tray.json` on every change; `prune()` on load and each time the tray page appears. `// shortcut: paths, so a renamed or moved file drops out; store url.bookmarkData() if that annoys.`
- Drag out: `.onDrag` per tile, single file. After a drag, `prune()` on the next mouse up removes a file that was moved away. Promised files (Mail, Photos, browser images) are not `.fileURL` and are ignored in this build.
- `selfCheck()`: dedupe and ordering of `add`.

---

### 5.7 Added 2026-11-12 (ideas from Atoll, GPL-3, read for technique only; all code written fresh)

- **HUD** (`HUD.swift`, `HUDModule`, no tab, `ModuleID.hud`). With Accessibility and the `hudKeys` setting on, a session event tap on NX_SYSDEFINED events only takes volume up/down, mute and brightness up/down (Shift-Option: quarter steps), sets them itself (CoreAudio virtual main volume and mute on the default output; brightness on the display under the pointer: DisplayServices on the built-in display, `dlopen`, or DDC/CI on an external monitor, see **External monitor brightness**), swallows the key and its key-up, and flashes the notch for `HaloMotion.hudHold` (1.5 s): icon + output name, level bar. A key Halo cannot show (open on another page, hidden) or cannot set (no software volume) goes to the system. Any change of the default output's volume or mute from any source (Hammerspoon, the iPhone, a menu) also flashes it; Halo's own changes are not shown twice (`echo` 0.6 s). Hovering the HUD opens a page with the volume slider and, side by side below it, one brightness slider per display (`MacBook`, then each monitor by its short name, `MAG321UP`). The brightness pill shows the display's name and its level, or `Not Available` for a monitor that does not answer DDC. `OSDGuard`: when Halo handles a key and OSDUIHelper is running, it is SIGSTOPped, and it is SIGCONTed on quit, `atexit`, crash signals, by a watchdog `sh` reading a pipe only Halo holds (survives SIGKILL), on sleep, screen sleep, lock, session switch, setting off and Accessibility withdrawn. Never polled.
- **External monitor brightness** (`DDC.swift`). `DDC`: IOKit's private IOAVService, looked up by `dlsym` (any symbol missing: external brightness off, logged). Monitors are found by walking the IOService plane: an `IOMobileFramebufferShim` (`AppleCLCD2` before macOS 13) with `DisplayAttributes.ProductAttributes`, then the next `DCPAVServiceProxy` with `Location = External` is its service; each is matched to the online non-built-in `CGDirectDisplayID` with the same `LegacyManufacturerID`/`ProductID`/`SerialNumber` (vendor and model alone if the serial differs; identical monitors in order). DDC/CI at I2C 0x37, register 0x51: Get VCP 0x10 (`82 01 10 cs`, wait 50 ms, read 12 bytes, reply checked for opcode, result, VCP code and checksum, up to 5 tries 40 ms apart) and Set VCP (`84 03 10 hi lo cs`). All I2C on one serial queue. `MonitorBrightness.shared` (started by the HUD): reads each monitor when Halo starts and when one connects (`didChangeScreenParametersNotification`); a monitor that never answers uses the last written level (`monitorBrightness` default), or with none is unavailable: the pages say `Monitor brightness not available: turn on DDC/CI in the monitor's menu`, the pill `Not Available`, `HUD.log` logs it, and the next key press or screen change asks again. Writes are coalesced per monitor: at most one per 100 ms, always the latest value. Never polled, never gamma dimming. Measured on the MAG321UP OLED (2026-11-12): read 65 ms, write 5 ms, a 30-step drag sent 7 writes.
- **Colour picker**: right-click → `Pick Color` (`NSColorSampler`); the hex goes on the clipboard; the HUD pill shows a swatch and the hex.
- **Per-app volume** (`AppVolume.swift`, Devices tab → `slider.horizontal.3`): one row per app playing (and any app the owner changed), grouped by responsible app. A tap (`CATapDescription`, stereo mixdown, `.mutedWhenTapped`, private) plus a private aggregate (the current output as main and clock, the tap drift-compensated) and an IOProc that copies the tap into the output with a per-buffer gain ramp. Only for apps below 100% or muted; back at 100% the tap is destroyed. Re-tapped on output change and when an app's processes change. Levels live in memory only.
- **Keep Awake** (`KeepAwake.swift`, no tab): `IOPMAssertionCreateWithName` PreventUserIdleSystemSleep, or PreventUserIdleDisplaySleep with `Keep Display On`; Indefinitely / 1 h / 3 h / until a whole hour; one `Task.sleep` to the end; persisted. While on it signals `.ambient` (priority 10): a cup in the wings and the end time. `Closed Lid` (`ClosedLid.swift`) adds `sudo -n pmset -a disablesleep 1` while Keep Awake is on, journaled in `keepawake.json` and undone by Halo, a pipe watchdog, a 60 s launch agent and the next launch (AGENTS.md "Closed Lid"); a lid badge on the cup while held; off by itself below 20% on battery.
- **Lyric line under the notch** (`LyricsModule` is a `NotchCaption`): while a song with synced lyrics plays and `lyricsUnderNotch` is on, the resting wings grow by `captionRow` (20) and show the current line. The module re-arms on every `Media.track` change and sleeps until the next line's stamp; the shape animates once when the line appears or goes, not per line.
- **Notes** (`Notes.swift`, tab after Timer, `TypingModule`): list of notes (first line as title) and a `TextEditor`; autosave 0.4 s after typing and at once on close and quit to `notes.json`; delete asks once (`DeleteStep`). Control-Option-Command-N (Carbon `RegisterEventHotKey`) toggles the notch on the notepad with the cursor in the note. While open: the panel is key, the pointer leaving does not close it; Escape, a click elsewhere or the shortcut does.

- **Agent alerts** (`Agents.swift`, `AgentsModule`, no tab, `ModuleID.agents`, priority 80): Claude Code and Codex alerts handed over by `~/.agent-notify/notify.sh` through `HaloPaths.support/agent-inbox/` (AGENTS.md "Agent alerts"). `.urgent` while any alert is up: `flash(.agents)` is `notch.width + 2·sideStrip` by `notch.height + alertBody` (84), bottom radius `section`; the notch row shows the agent mark and name, the count and the state symbol; the card (`NotchAlert.alertBody()`) shows project, state (`Done` mtGood, `Waiting For You` mtWarn, `Failed` mtBad), two lines of summary (`AgentInbox.clean`), elapsed (static text) and up to three chips. Shown over fullscreen. Done/failed leave after their duration (one `Task.sleep`, held while the list is open); waiting stays until clicked or the session's next prompt. Hover opens the list page; a row runs its AppleScript and dismisses; a cross dismisses. Settings: `Agent Alerts`, `Test Alert`. `openTarget()` skips a `lastModule` with no tab.
- **Tars** (`Tars.swift`, `TarsModule`, no tab, `ModuleID.tars`, priority 90): the voice assistant, `TarsSession` from `../TarsCore`. Off by default (UserDefaults `tars`); the session exists only while on. `.urgent` while its state is not idle, so it holds `flash(.tars)` (same size as `flash(.agents)`), above agent alerts and over fullscreen. The notch row shows the Tars mark and, while listening or asking, the Core Animation `Waveform`; the card (`NotchAlert.alertBody()`) shows the words (at most 4 updates a second), the step, the answer, the problem or the numbered choices. Hover opens its page: the last answer in full, `Train Wake Word`, `Speak Replies`. The mouse wheel tap arrives as the distributed notification `com.example.tars.toggle` (Hammerspoon), observed only while on. Settings: `Tars Wake Word`, `Speak Replies`, `Train Wake Word…`.

## 6. Permissions And Settings

| Feature | Grant | When it is asked |
|---|---|---|
| Notch shell, hover, click, drag detection | none (mouse-only global monitors) | never |
| Now Playing, controls | none | never |
| Lyrics, artwork fallback | none (network) | never |
| Output device, headphone battery | none | never |
| Mac battery | none | never |
| Weather | Location (When In Use), one system prompt | first time the Weather tab opens; never if `weatherCity` is set |
| Focus status | Full Disk Access, granted by hand in System Settings; no prompt appears | only when the user presses `Grant Access` on the Focus card |
| Timer | none (no notifications) | never |
| File tray | none (icons only, file contents never read) | never |
| iPhone link | Local Network (one system prompt); Downloads folder (one prompt) | the first time Halo listens; the first time a file arrives from the phone |

| Shuffle and repeat | Automation, Music and Spotify separately (`NSAppleEventsUsageDescription`, entitlement `com.apple.security.automation.apple-events`) | the first time each is the source |
| Volume/brightness HUD | Accessibility, granted by hand | right-click → `Allow Accessibility For The HUD…` (the system prompt); without it nothing is tapped and the system HUD is left alone |
| Per-app volume | Screen & System Audio Recording (`NSAudioCaptureUsageDescription`) | the first time an app is turned down or muted |
| Notes, Keep Awake, colour picker, swipe | none | never |
| Agent alerts, click to focus the terminal | Automation for Terminal (or iTerm2) | the first time an alert is clicked |
| Tars | Microphone and Speech Recognition (entitlement `device.audio-input`); Screen & System Audio Recording (echo cancelling over music); Contacts, Reminders, Calendars (entitlements `personal-information.addressbook`, `.calendars`); Automation for Messages, Music, Chrome, Finder, System Events; Accessibility (clicks, window moves); Full Disk Access ("who texted me") | microphone and speech: the first wheel tap or `Train Wake Word…` with Tars on; the rest the first time a command needs it |

Not used, on purpose: Bluetooth, Notifications, Location beyond Weather. The microphone only with Tars on (owner-approved, 2026-11-12).

`Info.plist`: `CFBundleIdentifier com.example.halo`, `CFBundleName`/`CFBundleDisplayName` `Halo`, `CFBundleExecutable Halo`, `CFBundlePackageType APPL`, `CFBundleShortVersionString 0.1.0`, `CFBundleVersion 1`, `CFBundleIconFile AppIcon`, `LSMinimumSystemVersion 26.0`, `LSUIElement true`, `NSHighResolutionCapable true`, and `NSLocationWhenInUseUsageDescription` + `NSLocationUsageDescription` = `Halo uses your location to show the local weather in the notch.`, `NSLocalNetworkUsageDescription` = `Halo talks to your iPhone on this network to send files, the clipboard and Now Playing.`, `NSBonjourServices` = `[_halolink._tcp]`; for Tars `NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription`, `NSContactsUsageDescription`, `NSRemindersFullAccessUsageDescription`, `NSCalendarsFullAccessUsageDescription`, with `NSAppleEventsUsageDescription` and `NSAudioCaptureUsageDescription` widened to cover it. No other usage strings.

Signing: like Pier, the first `Apple Development` identity if present (keeps Location and Full Disk Access across rebuilds), else ad hoc with a printed note. Icon: `swift ../../Kit/tools/icon.swift <accent hex> circle.dashed build/AppIcon.icns` (reads Kit, does not edit it).

Settings, all of them: right-click the notch, or the Controls tab (everything but pairing and Quit) → `Open at Login`, `Lock Screen Widgets`, `Pair iPhone` / `Stop Pairing`, `Forget <phone>` (while one is connected), `Lyrics Under The Notch`, `Volume And Brightness HUD` (or `Allow Accessibility For The HUD…`), `Pick Color`, `Agent Alerts`, `Test Alert`, `Keep Awake` ▸ (Indefinitely, For 1 Hour, For 3 Hours, Until ▸ the next 12 hours, Keep Display On, Closed Lid, the `System Sleep:` line, Turn Off), `Quit Halo`. Modules add items through `MenuContributor`. Manual weather city: `defaults write com.example.halo weatherCity "Cupertino"`. Nothing else is configurable. Open at Login is never switched on automatically.

---

## 7. Verification Checklist (integrator)

Never `--install`, never quit Canopy, Pier or anything else, never click a permission dialog. Canopy is running in the same notch, so expect overlap in screenshots and say so in the report.

Build:
1. `swift build` in `Halo/` succeeds with no warnings about unused stubs.
2. `swift run Halo --self-check` prints `self-check ok` and exits 0.
3. `./build.sh` produces `build/Halo.app`. `codesign --verify --deep --strict build/Halo.app` passes. The bundle contains `Contents/Frameworks/MediaRemoteAdapter.framework`, `Contents/Resources/mediaremote-adapter.pl` and `mediaremote-adapter-LICENSE.txt` (or the build printed the adapter warning, and the report says so).
4. `grep -rnE "Color\(hex|\.system\(size|spring\(|easeInOut\(|cornerRadius: [0-9]|padding\([0-9]" Sources/Halo/Modules` returns nothing; in the shell files the only hits are inside `Theme.swift` and `Geometry.swift`.
5. `grep -rn "—" Sources` returns nothing in string literals.

Launch `build/Halo.app` (from `build/`, not `/Applications`), then check:
6. Window: one Halo window, level 101, top-centred on the notched screen, frame equal to `container`, and the frame is identical in every state (`CGWindowListCopyWindowInfo` before and after hovering).
7. Idle: nothing visible outside the hardware notch. Clicks and menus beside the notch still work (the window is click-through).
8. Hover: the shape grows at once (peek), opens after about 0.3 s, and closes shortly after the pointer leaves. Opening is quick, closing has no bounce. Moving fast across the notch does not leave it stuck open or half-open.
9. Click on the notch opens it at once. Tabs switch modules with a cross-fade and no shape jump. The last tab is remembered on the next open.
10. Content is not pushed down by the safe area: the tab strip sits level with the notch.
11. Now Playing: with music playing, wings show the artwork disc with its ring and a moving waveform; the expanded page shows title, artist, artwork, a moving scrubber. Play/pause, next and previous work and the button flips at once. Pausing stops the waveform and, since `signal` turns `.none`, the wings close. Kill the perl child once: it restarts. Media state `.unavailable` shows the empty state, not a blank page.
12. Lyrics: a known song shows synced lines that advance; skipping quickly fires at most one request per settled track (check with the log or a proxy); an instrumental and an unknown track show their empty states.
13. Devices: Mac ring matches `pmset -g batt`. Plugging and unplugging power raises the flash pill for about 3 s. With headphones (if any are to hand): connect raises the flash; rings match the Bluetooth menu. Report if untested.
14. Weather: the Location prompt appears only when the Weather tab is first opened (do not click it; report that it appeared). With `weatherCity` set, a reading shows and no prompt appears.
15. Timer: `1 Min` runs with the ring in the wings; with music also playing the wings split (timer left, artwork right). At zero the sound plays and the wide pill holds until `Dismiss`. Quit and relaunch mid-timer: it resumes.
16. Focus: toggling Do Not Disturb raises a flash and updates the card, or the card shows `Focus Unknown` with `Grant Access` (report which).
17. Tray: dragging a file from Finder toward the notch opens the drop target; dropping lands it in the tray; it survives a relaunch; dragging a tile to the Desktop works and the notch stays open during the drag; deleting the file removes the tile on the next open.
18. Fullscreen: with an app in fullscreen on the notched display, no wings or flashes appear, and hover still opens Halo.
19. Reduce Motion on: state changes are instant, nothing animates, everything still works.
20. Coexistence: Pier's bar and popups are unaffected; no status item was added; `com.apple.dock` defaults are untouched.
21. Quit from the right-click menu: no `perl … mediaremote-adapter.pl` child of Halo is left (`pgrep -fl mediaremote-adapter` shows only Canopy's).
22. If the menu bar draws over Halo on this OS (Darwin 27 single-window menu bar), report it; do not reach for private APIs.

---

## 8. Open Points For The Owner

- **Bounce.** Kit's springs give a quick open and a no-bounce close, but almost no overshoot. More bounce needs a new token in `tokens.json` and Kit; `HaloMotion.open` is the one line to change.
- **Adapter build.** Compiling the vendored mediaremote-adapter needs an explicit OK when the build reaches it; until then Now Playing and Lyrics show their unavailable states.
- **Clicks in the menu bar strip** are caught by a global mouse monitor instead of an event tap, so no Accessibility grant; to be confirmed on this OS (checklist 9).
- **Focus** probably needs Full Disk Access; unconfirmed on this OS.
- **Manual weather city** is a `defaults write`, because the notch never takes keyboard focus.
