# Configuration

All personal settings live in one folder:

| Order | Location |
| --- | --- |
| 1 | `--config-dir <dir>` command-line flag |
| 2 | `HOTKIT_CONFIG_DIR` environment variable |
| 3 | `%XDG_CONFIG_HOME%\hotkit` |
| 4 | `%USERPROFILE%\.config\hotkit` (default) |

```
hotkit\
  config.json        bindings, apps, quick windows, module settings
  plugins\*.ahk      optional private plugins (see plugins.md)
```

`config.json` is JSON with comments (`//`, `/* */`) and trailing commas allowed.
Hotkit keeps a copy of the schema next to `config.json`, as `config.schema.json`,
and refreshes it when Hotkit starts with a different version. It leaves an
existing `config.schema.json` alone unless it is a Hotkit schema. Point the
config at it so editors offer completion and validation:

```jsonc
{ "$schema": "./config.schema.json" }
```

A local file loads without network access or a trust prompt (VS Code asks
before loading a schema from a web domain it doesn't trust). The schema also
tells VS Code, and other editors built on its JSON support, to accept comments
and trailing commas, so the file isn't flagged even though it is named `.json`.

If the config folder is synced between machines running different Hotkit
versions, the copy matches whichever machine started Hotkit last.
Paths accept `%VAR%` and a leading `~`.

With `settings.watchConfig` on (the default), saving the file or adding/removing
a plugin restarts the app. The restart waits until the files have stopped
changing for one poll (about two seconds), so a save in progress is never read
half-written. If `config.json` then doesn't parse, the app keeps running with
the previous config and shows a toast instead of restarting. Problems are listed
under tray › *Show Config Problems*; everything else keeps working. To check
from a terminal:

```powershell
AutoHotkey64.exe src\Main.ahk --check [--config path\to\config.json]
python tools\check.py [--config path\to\config.json]
```

`tools\check.py` finds AutoHotkey (or `AHK_EXE`), refreshes the plugin list,
runs `--check`, then prints the warnings and errors the running app logged since
it last started. It exits non-zero when either has a problem.

The running app records each start, config problems, load failures, skipped
reloads and unhandled script errors in `%LOCALAPPDATA%\hotkit\hotkit.log`, so
anything shown as a dialog or toast can also be read afterwards. The log is
kept out of the config directory so that directory can be synced between
machines (with `--config-dir`, the log stays next to that config instead).

Hotkit refuses to start when it inherits an app package's virtualized profile
(for example when launched from a shell inside a packaged desktop app). In that
state its registry writes never reach Windows, so features like tray-icon
promotion silently do nothing. Pass `--allow-virtualized` to start anyway.

## Top-Level Keys

| Key | Purpose |
| --- | --- |
| `settings` | `watchConfig`, `debug`, `ignoreSimulatedKeys` (default `true`, see [Simulated keys](#simulated-keys)), `remoteWindows` (see [Remote sessions](#remote-sessions)), `updates` (see [Updates](#updates)), `keyboard.capsLock` / `keyboard.numLock` (`On`, `Off`, `AlwaysOn`, `AlwaysOff`) |
| `modifiers` | Keys that act as modifiers while held (e.g. CapsLock) |
| `layers` | Switchable sets of bindings; one is active at a time |
| `groups` | Named sets of bindings that can be switched on and off |
| `bindings` | The shortcuts |
| `schedules` | Actions run on a cron schedule, at an interval, or on events such as startup, lock, and unlock; see [schedules.md](schedules.md) |
| `apps` | Apps used by the `app.*` actions |
| `quickWindows` | Floating windows used by `quickWindow.*` |
| `placements` | Window placement rules used by `placement.apply`, `window.place`, and layouts; see [window-placement.md](window-placement.md) |
| `layouts` | Sets of windows restored by `layout.restore`; see [window-placement.md](window-placement.md#layouts) |
| `modules` | Per-module settings; any module accepts `"enabled": false` |
| `tray` | Tray icon and extra tray menu items |
| `plugins` | Settings handed to each plugin, keyed by plugin name |

## Bindings

```jsonc
{ "keys": ">^>!PgUp", "action": "brightness.adjust", "args": [5], "description": "Brighter" }
```

| Field | Meaning |
| --- | --- |
| `keys` | AutoHotkey hotkey: `^` Ctrl, `!` Alt, `+` Shift, `#` Win, `<`/`>` left/right, `A & B` combos, `UP` suffix for release |
| `action`, `args` | Action id and positional arguments ([actions.md](actions.md)) |
| `description` | Shown in the shortcut overlay; defaults to the action's description |
| `modifier` | Only active while that modifier's key is held |
| `layer` | Only active on that layer: a name, or a list of names. Omitted: every layer |
| `group` | Only active while that group is enabled |
| `whenActive` | WinTitle; only active while a matching window is focused |
| `waitRelease` | Run once per press; ignore key repeat until release |
| `runAfterRelease` | Run once the key and the modifier key are released, not on press (see below) |
| `allowSimulated` | Also fire when a program simulates the keys (see [Simulated keys](#simulated-keys)) |
| `onRelease` | Action to run when the key, or the binding's modifier key, is released (press-and-hold) |
| `onNextKey` | Action to run on the next press of any other key, which is consumed (see below) |
| `onCancel` | With `onNextKey`: action to run instead when that key is Escape |
| `exclusive` | Name shared by hold and `onNextKey` bindings; only one of them is active at a time |
| `gestures` | `{ "tap", "doubleTap", "hold", "holdMs": 500, "doubleTapMs": 250 }` instead of `action` |
| `enabled` | `false` skips the binding |

An action reference (in `onRelease`, `gestures`, `tray.items`) is either an id
string or `{ "action": "id", "args": [...] }`.

Two bindings conflict when they share keys, modifier, group and `whenActive`
and can be live on the same layer. Both are reported and the later one is
skipped. A binding limited to layers and one on every layer don't conflict: on
those layers, the layer binding wins.

### Run After Release

Remote Desktop and similar clients install their own keyboard hook when their
window gets focus, and from then on keys go to the session first. A binding
that focuses such a window on press loses the release of its modifier key, so
Hotkit still sees the modifier held after you let go. Set `runAfterRelease` and
the action waits until every key of the chord is released (the key, the modifier
key, and any Ctrl, Shift, Alt or Win in `keys`). On release it runs only if the
binding still applies (same window, layer and group). It can't be used on a Win
(`#`) chord with a modifier:

```jsonc
{ "modifier": "caps", "keys": "E", "action": "app.toggle", "args": ["remoteDesktop"], "runAfterRelease": true }
```

### Hold and Press-Then-Next-Key

Both run one action to start something and another to stop it, such as a
dictation tool's start/stop toggle. Key repeat never starts it twice.

```jsonc
"bindings": [
  // Hold: stops when Space or CapsLock is released, whichever comes first.
  { "modifier": "caps", "keys": "Space", "action": "run", "args": ["dictate.exe --toggle", "Hide"],
    "onRelease": { "action": "run", "args": ["dictate.exe --toggle", "Hide"] }, "exclusive": "dictation" },
  // Press: stops on the next press of any other key, which the focused app never sees.
  { "modifier": "caps", "keys": "^Space", "action": "run", "args": ["dictate.exe --toggle", "Hide"],
    "onNextKey": { "action": "run", "args": ["dictate.exe --toggle", "Hide"] },
    "onCancel": { "action": "run", "args": ["dictate.exe --cancel", "Hide"] }, "exclusive": "dictation" }
]
```

- A hold binding (`onRelease`) ends when its key or its modifier key is
  released. Other modifiers in the chord, such as Shift in `+Space`, can be let
  go without ending it.
- A press-then-next-key binding (`onNextKey`) ends on the next key press. That
  key is consumed; Escape runs `onCancel` instead, when set. Ctrl, Shift, Alt
  and Win alone don't end it, and keys still held from the chord count only
  after they are released. Holding the key that ended it doesn't start a new
  one, so pressing the same chord again just stops.
- Bindings with the same `exclusive` name are never active together: pressing
  one while another is active stops that one and starts nothing.

### Modifiers

```jsonc
"settings": { "keyboard": { "capsLock": "AlwaysOff" } },
"modifiers": { "caps": { "key": "CapsLock", "label": "CapsLock" } },
"bindings": [ { "modifier": "caps", "keys": "N", "action": "app.toggle", "args": ["notepad"] } ]
```

A binding on a modifier fires only when the Ctrl, Shift, Alt, or Win keys in its
`keys` are physically pressed, so keystrokes another program injects while the
modifier key is held (a dictation tool pasting with Ctrl+V, say) reach the app.
A binding that sets `allowSimulated` drops that check, and also counts the
modifier key as held when another program holds it. Use it when a remote
client forwards the modifier, as in
[Relay keys as a modifier](relay-keys.md#relay-keys-as-a-modifier).

Win chords on a modifier, such as CapsLock+Win+1, also work while a remote
session or virtual desktop window has focus. Those clients often take the Win key
for the remote machine before Hotkit's main keyboard hook sees it, so Hotkit
would see CapsLock+1 instead. Hotkit's own hook (see [Simulated keys](#simulated-keys))
still sees Win. While Win is held this way, Hotkit runs the matching Win binding
itself and keeps the key from the client, and a binding without Win, such as
CapsLock+1, doesn't fire. This covers simple action bindings, not
`gestures`, `onRelease`, `onNextKey`, or release (`up`) hotkeys.

The modifier key keeps its normal function unless you disable it (as above for
Caps Lock). `keyboard.toggleCapsLock` still toggles it on demand.

`suspendWhenActive` (a WinTitle or a list of them) pauses the modifier while a
matching window is active. Use it for windows that scramble keystrokes sent to
keyboard hooks (anti-keylogging protection in some remote-access sign-in
windows), where a held modifier would otherwise fire bindings on random keys:

```jsonc
"modifiers": { "caps": { "key": "CapsLock", "suspendWhenActive": ["ahk_exe SecureLogin.exe"] } }
```

Before 1.2.0 modifiers were defined under `layers` and bindings named them with
`layer`. Such a config still works; `--check` and the tray report each one to
move.

### Layers

A layer is a set of bindings you switch to; exactly one layer is active at a
time. Bindings with a `layer` only fire on that layer (or any layer in a list);
bindings without one fire on every layer. The usual setup puts the switch keys
on every layer, here Caps+1..3:

```jsonc
"layers": {
  "1": { "label": "Main", "default": true },
  "2": { "label": "Games", "description": "Arrow Keys on WASD" },
  "3": {}
},
"bindings": [
  { "modifier": "caps", "keys": "1", "action": "layer.activate", "args": ["1"] },
  { "modifier": "caps", "keys": "2", "action": "layer.activate", "args": ["2"] },
  { "modifier": "caps", "keys": "3", "action": "layer.activate", "args": ["3"] },
  { "layer": "1", "modifier": "caps", "keys": "N", "action": "app.toggle", "args": ["notepad"] },
  { "layer": "2", "keys": "w", "action": "send", "args": ["{Up}"] },
  { "layer": ["2", "3"], "keys": "F1", "action": "app.toggle", "args": ["notepad"] }
]
```

`layers` is either a list of names (`["1", "2", "3"]`, in that order) or an
object of name to settings, listed in natural order (2 before 10):

| Field | Meaning |
| --- | --- |
| `label` | Shown in toasts, the tray menu and the shortcut overlay. Default: `Layer <name>` for numbers, else the name |
| `description` | Second line of the toast, and shown in the tray menu |
| `default` | The layer to start on. Default: the first |

Switching shows a toast, checks the layer in tray › *Layer*, and is remembered
across restarts (in `state.json` beside `hotkit.log`), so saving the config
keeps you on the same layer. Starting on a layer other than the default shows
a toast that says so, and `hotkit.log` notes a switch to a layer with no
bindings of its own. The shortcut overlay lists the active layer's
bindings plus those on every layer; tick *All Layers* to see the rest. Actions:
`layer.activate`, `layer.next`, `layer.previous`.

### Simulated Keys

Shortcuts fire only on keys typed on a keyboard. Keystrokes that a program
simulates, such as a dictation tool pasting with Ctrl+V, a remote-access client
injecting keys, or another script, go to the focused app without triggering
anything. AutoHotkey itself can't tell them apart, so Hotkit runs its own
low-level keyboard hook that reads the flag Windows sets on injected keys.

Some programs are meant to trigger shortcuts, for example a mouse utility that
maps buttons to F13, or a remote machine that sends F24. Mark those bindings:

```jsonc
{ "keys": "F13", "action": "taskView.open", "allowSimulated": true }
```

`"settings": { "ignoreSimulatedKeys": false }` turns the check off. When in
doubt, the check lets the key through: if Windows skipped the hook because
Hotkit was busy, or Hotkit couldn't install it (listed under *Show Config
Problems*), shortcuts behave as if the setting were off. The hook is
re-installed every 30 seconds so it keeps running ahead of AutoHotkey's, and
shortly after the active window changes, so it stays ahead of clients that
install their own hook when they get focus. The hook also runs, even with the
setting off, when a binding on a modifier uses Win (see [Modifiers](#modifiers)).

### Suspend for a Window

```jsonc
"settings": { "suspendWhenActive": ["ahk_exe vncviewer.exe"] }
```

While a listed window is active, every shortcut is suspended, layer keys
included, and a forced `settings.keyboard` lock state is lifted, so the window
sees CapsLock and the rest as typed. Use it for a remote session whose machine
runs Hotkit with the same keys: there CapsLock works as the modifier, as if
you were at that machine. Focusing another window brings everything back.
When a minimized listed window stays the foreground window (nothing else took
focus), Hotkit stays suspended, since the window still gets the keys, and hands
focus to the next window so shortcuts come back. The tray tooltip says when Hotkit is paused, and
`hotkit.log` records each pause and resume. Keep a way out of the window that
doesn't need Hotkit, such as the client's own shortcut or the mouse.

With `"keyboard": { "keepWhileSuspended": true }`, a forced lock state also
holds while suspended: CapsLock still reaches the window, and Hotkit sets the
local toggle back once you release it. The correction reaches the window as a
simulated CapsLock press, so use this when the machine inside the session
forces CapsLock too, as its Hotkit does with `"capsLock": "AlwaysOff"`.

### Remote Sessions

For shortcuts on the machine inside a session, see
[Hotkeys inside remote and virtual sessions](relay-keys.md): relay keys are
more predictable than the automatic handling described here.

Remote Desktop, virtual desktop viewers, and similar clients forward keys to
another machine, which may run Hotkit too. List their windows and both
machines share the keyboard: your local bindings keep working in the session,
and any key no local binding takes reaches the remote machine.

```jsonc
"settings": {
  "remoteWindows": [
    "ahk_class TscShellContainerClass ahk_exe mstsc.exe",
    "ahk_exe vncviewer.exe"
  ]
},
"modifiers": {
  "caps": { "key": "CapsLock", "remoteKey": "F18" }
},
"bindings": [
  { "layer": "1", "modifier": "caps", "keys": "E", "action": "app.toggle", "args": ["remoteDesktop"] },
  { "layer": "1", "modifier": "caps", "keys": "Q", "action": "quickWindow.toggle", "args": ["Edge"], "yieldToRemote": true }
]
```

While a listed window is active:

- Hotkit keeps its keyboard hook ahead of the client's. Remote Desktop
  installs its own hook (in full screen, by default) whenever its window gets
  focus, and that hook would take every key, including the CapsLock release
  that left the CapsLock layer stuck on. Hotkit re-installs its hook just
  after the window is activated and then every second, except while a key is
  held.
- A modifier with a `remoteKey` is passed on as that key. Holding CapsLock
  holds F18 in the session, and the remote Hotkit, given the same `remoteKey`,
  treats F18 as CapsLock. CapsLock itself never reaches the session, so a
  forced `settings.keyboard.capsLock` state holds on both machines. Pick a
  key that nothing else uses. The modifier key itself is not held back, so
  use `remoteKey` with a key the session never sees anyway, such as
  CapsLock with `AlwaysOff`.
- When a local binding on a held modifier fires, Hotkit first releases the
  `remoteKey` in the session, so the remote machine doesn't see it stuck down.
- A binding with `"yieldToRemote": true` stands aside and its keys go to the
  remote machine.

To hand the whole keyboard to the remote machine, switch to a layer with
few bindings (for example only the layer keys): CapsLock combinations that
layer leaves unbound go through. Holding CapsLock across a local binding
releases it remotely, so press it again before a combination meant for the
remote machine. Both machines need a Hotkit version with `remoteKey`.

### Groups

```jsonc
"groups": { "gaming": { "description": "Gaming Keys", "enabled": false } },
"bindings": [
  { "keys": "F9", "action": "bindings.toggleGroup", "args": ["gaming"] },
  { "group": "gaming", "keys": "F1", "action": "send", "args": ["{Esc}"] }
]
```

## Apps

```jsonc
"apps": {
  "music": {
    "name": "Music",
    "run": "msedge.exe --app=https://music.example.com",
    "match": "Music ahk_exe msedge.exe",
    "options": ""
  }
}
```

`app.toggle` raises the app's window that you focused most recently (matched by
`match`, a WinTitle in RegEx title mode), minimizes it if it is already active,
or runs `run` when none exists. Hiding and showing with the same key returns to
the same window.
`app.cycle` switches between the app's windows instead: the most recent one
first, then each press rotates to the next. It skips windows on other virtual
desktops, never minimizes, and launches the app when no window exists. A common
pattern is `app.toggle` on a key and `app.cycle` on Shift plus the same key.

Give an app its process name in `exe` to control whether it runs:

```jsonc
"apps": {
  "notes": {
    "name": "Notes",
    "run": "notepad.exe",
    "match": "ahk_exe notepad.exe",
    "exe": "notepad.exe",
    "quitTimeoutMs": 3000
  }
}
```

`app.quit` asks the app's windows to close, waits `quitTimeoutMs` (3000 by
default; `0` skips the wait), and then ends any of its processes still running.
`app.toggleRunning` launches the app, or quits it when it runs. `app.send`
sends keys while the app runs, such as a global shortcut that only the running
app answers, and launches it otherwise; with `focus` set to `true` it first
activates the app's most recent window (matched by `match`).
`exe` covers every process with that name in your Windows session, except
Hotkit itself, so don't use it for shared programs such as `python.exe` or
`AutoHotkey64.exe`.

## Quick Windows

A quick window is a normal app window that is shown and hidden with one key,
optionally floating on top and hidden from the taskbar.

```jsonc
"quickWindows": {
  "scratchpad": {
    "exe": "notepad.exe",
    "launch": "notepad.exe",
    "match": { "class": "Notepad", "topLevel": true },
    "toolWindow": true,
    "alwaysOnTop": true,
    "claimExisting": false,
    "multipleWindows": true,
    "launchTimeoutSeconds": 10,
    "placement": { "at": "mouse", "width": "40%", "height": "50%" },
    "placeOn": "launch",
    "modes": []
  }
}
```

| Field | Meaning |
| --- | --- |
| `exe` | Process name to watch |
| `launch` | Command to start a new window; `{mode}` is replaced by the current mode |
| `match` | Window matcher: `exe`, `class`, `title` (RegEx), `titleNotEmpty`, `appUserModelId`, `visible`, `topLevel`, `minWidth`, `minHeight` |
| `toolWindow` | Hide from the taskbar and Alt+Tab while managed |
| `alwaysOnTop` | Keep above other windows |
| `claimExisting` | Adopt matching windows that were already open |
| `multipleWindows` | Allow `quickWindow.create` to open more |
| `placement` | Where the window goes, as in [window-placement.md](window-placement.md#placement), except `alwaysOnTop`, which is the field above. Without it, Hotkit leaves the size and position to the app or Windows. Fields left out keep the window's own value. To open at the cursor at half size, use `{ "at": "mouse", "width": "50%", "height": "50%" }` |
| `placeOn` | When to apply `placement`: `"launch"` (default) to windows the quick window opens, `"show"` every time it is shown, or `"never"`. Has no effect without `placement` |
| `modes` | Strings cycled by `quickWindow.cycleMode` |

Quick windows hide by turning fully transparent and click-through rather than minimizing, so showing them again is instant. A hidden window keeps its taskbar button and Alt+Tab entry (unless `toolWindow` is set); activating it from either reveals it.

## Modules

| Module | Settings |
| --- | --- |
| `displayBrightness` | `step` (10), `swapFallback` (85), `gamma: { min, max, default }` |
| `displayScale` | `setDpiPath` (path to a [SetDPI](https://github.com/imniko/SetDPI) build), `presets`, `debounceMs` |
| `alwaysOnTop` | `indicatorColor` (hex, `""` for none) |
| `theme` | `wallpaper: { light, dark }` (`"bing"`, a path, or `""`), `bing: { cacheDir, maxAgeDays }` |
| `power` | `enabled` (on by default): stay-awake toggles, `monitors.off` and `power.sleep`; see [stay-awake.md](stay-awake.md) |
| `trayIcons` | `enabled`, `intervalSeconds`: keep all notification-area icons visible |
| `taskSwitcher` | `ignore: [{ exe, title, emptyTitle }]` windows skipped by `window.activateLast` |
| `windowCycle` | `continueMs` (0, at most 60000): keep a `window.cycleNext` cycle open this long after its keys are released, so the next press continues it; for relayed modifiers ([relay-keys.md](relay-keys.md#relay-keys-as-a-modifier)) |
| `windowRules` | `pollMs`, `rules: [{ match, alwaysOnTop }]` enforced on matching windows |

## Updates

Hotkit looks for a newer release on GitHub a minute after it starts and then
every few hours. The tray item *Check for Updates* checks right away, and its
window shows the progress and the result, with *Install Now* when there is a
newer release. Once a release is found, the tray item becomes
*Update to vX.Y.Z* and the tray tooltip says so.

```jsonc
"settings": {
  "updates": {
    "check": true,          // look for new releases (default true)
    "apply": "manual",      // "manual" (default) or "auto"
    "intervalHours": 6,     // hours between checks (default 6, at most 720)
    "repository": "mikejhill/hotkit"  // GitHub owner/name to follow
  }
}
```

- `manual`: a toast announces the release once. Click it to open the update
  window, or pick *Update to vX.Y.Z* in the tray to install it right away.
- `auto`: the release is installed once the keyboard and mouse have been idle
  for two minutes, and Hotkit restarts only once you're idle again, so the
  restart doesn't interrupt typing.

Installing needs a git clone and `git` on `PATH`. Hotkit downloads the release
tag and fast-forwards the clone to it, then restarts itself and shows the new
version. It changes nothing and explains why when the clone has
uncommitted changes, is not on a branch, or has commits the release doesn't
have (for example a feature branch or a newer `main`). An automatic install
that fails is not retried for that release; the tray item stays. Without a git
clone, the update window links to the release page instead.

`app.checkForUpdates` and `app.update` do the same from a binding. With
`"check": false` Hotkit never contacts GitHub on its own; the tray item still
checks on request.

## Tray
```jsonc
"tray": {
  "icon": "icons/my-icon.ico",
  "items": [
    { "label": "Toggle &Theme", "action": "theme.toggle" },
    { "separator": true },
    { "label": "Apps", "items": [ { "label": "Notepad", "action": "app.toggle", "args": ["notepad"] } ] }
  ]
}
```

When there are schedules, the tray menu has a *Schedules* item that opens the
[Schedules window](schedules.md#schedules-window). `"schedules": false` under
`tray` hides it; the `schedules.show` action still opens the window.

### Tray Icon

Hotkit shows its own icon (`assets/hotkit.ico`) unless `tray.icon` names
another one:

| Value | Meaning |
| --- | --- |
| *(omitted)*, `""` or `null` | The bundled Hotkit icon |
| `"icons/my-icon.ico"` | A relative path, looked up next to `config.json` |
| `"C:/Icons/work.ico"`, `"%OneDrive%/icons/x.ico"`, `"~/icons/x.ico"` | An absolute path; `%VAR%` and `~` are expanded |
| `"shell32.dll"` | A bare file name not found next to `config.json` is looked up in `System32` |
| `{ "file": "imageres.dll", "index": 77 }` | Icon number `index` (1-based) in a multi-icon `.dll`, `.exe` or `.icl`; a negative number is a resource ID |

If the file is missing, the object form has no `file`, `index` isn't a
non-zero whole number, or Windows can't load the icon, Hotkit uses its default
icon and lists the reason under *Show Config Problems* (and in `hotkit.log`).

While a stay-awake toggle is on, Hotkit draws a muted coral circle with a
near-white "!" and a dark outline in the top-right corner of whichever icon
is in use; see [stay-awake.md](stay-awake.md).
`--check` reports the same problems, except an icon that exists but fails to
load, which is only detected when the app runs.

To regenerate the default icon after changing its design, run
`uv run tools/make_icon.py --preview .tmp/v9-icon-preview.png` (Pillow only).
It writes all eight ICO sizes and a nearest-neighbour preview on light and dark
taskbar backgrounds. With Pillow installed, `python tools/make_icon.py` also works.

To regenerate the README marks and social preview, run
`uv run --with pillow --with fonttools tools/make_brand.py`. It shares the palette
and E6 keycap geometry in `tools/make_icon.py` and writes `assets/brand/` plus
`.tmp/v9-brand-light.png` and `.tmp/v9-brand-dark.png`, without rewriting the icon.
The wordmark uses the bundled `assets/brand/fonts/JetBrainsMono[wght].ttf`,
instanced at Medium (`wght=500`). fontTools converts the glyph outlines to SVG
paths, so the README needs no installed fonts. Pillow renders the PNGs from the
same Medium instance. The font's SIL Open Font License is bundled in
`assets/brand/fonts/OFL.txt`, fetched from the
[JetBrains Mono repository](https://raw.githubusercontent.com/JetBrains/JetBrainsMono/master/OFL.txt).

Upload `assets/brand/social-preview.png`
manually in the GitHub repository's **Settings > General > Social preview**
to use it for shared repository links.
