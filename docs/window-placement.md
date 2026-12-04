# Window Placement

Hotkit can put any window on a given monitor, at a given size and position,
maximized or minimized, in a snap zone, and above or below other windows. The
same placement settings drive quick windows, a single-window action, and
layouts that restore many windows at once. Layouts can be saved from the
windows you have open.

```jsonc
"placements": {
  // Edge maximized on monitor 1, opened if it isn't running.
  "edgeMain": {
    "match": { "exe": "msedge.exe", "class": "Chrome_WidgetWin_1" },
    "launch": "msedge.exe --new-window",
    "launchIfMissing": true,
    "placement": { "monitor": 1, "state": "maximized" }
  }
},
"layouts": {
  "desk": {
    "windows": [
      { "rule": "edgeMain" },
      { "match": { "exe": "Code.exe" }, "placement": { "monitor": 2, "snap": "leftTwoThirds" } },
      { "match": "ahk_exe WindowsTerminal.exe", "placement": { "monitor": 2, "snap": "rightThird" } }
    ]
  }
},
"bindings": [
  { "modifier": "caps", "keys": "Left", "action": "window.place", "args": [{ "snap": "left" }] },
  { "modifier": "caps", "keys": "+Right", "action": "window.place", "args": [{ "monitor": "next" }] },
  { "modifier": "caps", "keys": "L", "action": "layout.restore", "args": ["desk"] },
  { "modifier": "caps", "keys": "+L", "action": "layout.save", "args": ["saved"] }
],
"schedules": [
  { "name": "morning", "cron": "0 8 * * mon-fri", "action": "placement.apply", "args": ["edgeMain"] }
]
```

## Actions

| Action | Args | Does |
| --- | --- | --- |
| `placement.apply` | rule id, or a rule object | Places the rule's window, launching it first when `launchIfMissing` is set |
| `window.place` | placement object, or a rule id | Places the active window |
| `layout.restore` | layout id | Restores every window of a layout |
| `layout.save` | layout id | Saves the open windows as a layout |

The tray has *Actions › Window Layouts*, with an item to restore each layout and
*Save Current Layout…*, which asks for a name.

## Placement

A placement is an object. Every field is optional; a field you leave out keeps
the window's current value. Sizes and offsets are a number, in logical pixels
(800 is 800 pixels at 100% scale and 1200 at 150%), or a percentage of the area,
such as `"50%"`.

| Field | Values | Default |
| --- | --- | --- |
| `monitor` | `1`, `2`, …, `"primary"`, `"mouse"`, `"active"` (the active window's), `"window"` (its own), `"next"`, `"previous"` | `"window"`, or `"mouse"` when `at` is `"mouse"` |
| `fallback` | `"primary"` or `"skip"`: what happens when the monitor doesn't exist | `"primary"` |
| `area` | `"work"` (without the taskbar) or `"monitor"` (the whole screen) | `"work"` |
| `snap` | `left`, `right`, `top`, `bottom`, `topLeft`, `topRight`, `bottomLeft`, `bottomRight`, `leftThird`, `centerThird`, `rightThird`, `leftTwoThirds`, `rightTwoThirds`, `full`, or `center` (centered, same size) | |
| `grid` | `{ "columns", "rows", "column", "row", "columnSpan", "rowSpan" }`, numbered from 1 | |
| `margin` | gap in logical pixels around a snap or grid zone | `0` |
| `width`, `height` | pixels or `"N%"` of the area | current size |
| `at` | a point of the area: `topLeft`, `top`, `topRight`, `left`, `center`, `right`, `bottomLeft`, `bottom`, `bottomRight`; or `"mouse"` | same spot relative to the area |
| `anchor` | the point of the window that goes on `at` | same as `at`; `center` for `"mouse"` |
| `x`, `y` | offset from `at`, pixels or `"N%"`, positive to the right and down | `0` |
| `keepInside` | shrink and move the window so it fits the area | `true` |
| `state` | `"normal"`, `"maximized"`, or `"minimized"` | current; `"normal"` when a size, position, snap, or grid is given |
| `alwaysOnTop` | `true` or `false` | current |
| `zOrder` | `"top"` or `"bottom"` | current |
| `activate` | focus the window afterwards | `true` for `placement.apply` and `window.place` |

Examples:

```jsonc
{ "snap": "left" }                                        // left half of the current monitor
{ "monitor": 2, "grid": { "columns": 3, "rows": 2, "column": 3 } }  // top-right sixth of monitor 2
{ "at": "mouse", "width": "40%", "height": "60%" }        // centered on the mouse
{ "at": "bottomRight", "x": -20, "y": -20, "width": 480, "height": 320 }
{ "monitor": "next" }                                     // same spot and size on the next monitor
{ "monitor": 1, "state": "maximized", "alwaysOnTop": true }
```

Snap and grid zones line up the window's visible edges, so neighboring windows
sit flush like Windows Snap. Windows doesn't treat them as snapped, though:
there is no snap group, and dragging the window keeps its size.

Moving a window to another monitor without a size keeps its size at the new
monitor's scale and its position relative to the area, so a window centered on
one monitor is centered on the other.

## Rules

A rule says which window to place, how to open it, and where it goes.

| Field | Meaning |
| --- | --- |
| `match` | A window matcher object (`exe`, `class`, `title`, `titleNotEmpty`, `appUserModelId`, `visible`, `topLevel`, `minWidth`, `minHeight`; see [Quick Windows](configuration.md#quick-windows)), or a WinTitle string in RegEx title mode. Only visible, unowned windows match unless `visible` or `topLevel` is `false` |
| `app` | An `apps` id: its `match` and `run` are used when `match` or `launch` is left out |
| `launch` | Command that opens the window |
| `launchIfMissing` | Run `launch` when no window matches (default `false`) |
| `launchTimeoutSeconds` | How long to wait for the launched window (default 15) |
| `windows` | `"first"` (default) places the window used most recently; `"all"` places every match |
| `placement` | The placement |
| `description` | Name used in messages |

Windows on other virtual desktops count as matches.

## Layouts

A layout lists rules to restore together:

| Field | Meaning |
| --- | --- |
| `windows` | The entries: a rule object, or `{ "rule": "<id>" }` plus fields that override it. An overriding `placement` changes only the fields it names |
| `activate` | Focus the first entry's window afterwards (default `true`) |

Restoring a layout:

1. Each entry takes the most recently used matching window that no earlier entry
   took, so three Edge entries place three different Edge windows.
2. Entries without a window and with `launchIfMissing` are launched together,
   and each takes the first new window that matches.
3. Windows are placed from the last entry to the first, each raised on top, so
   the first entry ends in front.
4. Apps such as browsers move their window to its old position shortly after it
   opens, so launched windows are placed again a second later.

A toast lists entries that had no window or couldn't be moved; the rest of the
layout is still restored.

## Saving Layouts

`layout.save` records the open app windows on the current virtual desktop,
front to back: process and class (and app id for packaged apps and web apps),
monitor, position and size as percentages of the work area, minimized or
maximized state, and always on top. It skips tool windows, dialogs, hidden quick
windows, and Hotkit's own windows.

Saved layouts go to `layouts.json` next to `config.json`, so saving never
rewrites your config or restarts Hotkit. `layout.restore` finds them by name.
A name defined under `layouts` in `config.json` can't be saved over.

Saved entries have `launchIfMissing: false` and a `launch` command (the app id
for packaged apps, otherwise the program's path). To have a restore open
missing windows, set `launchIfMissing` to `true` in `layouts.json`, or copy the
layout into `config.json` and edit it there. Percentages keep a saved layout
usable on a computer whose monitors have other sizes.

## Quick Windows

Quick windows use the same placement for windows they open. See
[Quick Windows](configuration.md#quick-windows): `placement` and `placeOn`.

## Edge Cases

- **Missing monitor.** A numbered monitor that isn't connected falls back to
  the primary monitor, or leaves the window alone with `"fallback": "skip"`.
  Percentages fit the window to whichever monitor it lands on.
- **Mixed scaling.** Placement works in physical pixels. When a window moves to
  a monitor with another scale, the app resizes itself; Hotkit sets the size
  again until it holds.
- **Maximized or minimized windows.** They are restored (without taking focus)
  before a move, so the normal size lands on the target monitor, then maximized
  or minimized again when `state` says so. Maximizing focuses the window.
- **Windows of apps running as administrator.** Windows blocks the move unless
  Hotkit also runs as administrator; the toast says the window couldn't be
  moved.
