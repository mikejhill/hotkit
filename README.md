<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/logo-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="assets/brand/logo-light.svg">
    <img src="assets/brand/logo-light.svg" alt="Hotkit" width="369" height="72">
  </picture>
</h1>

**A config-driven hotkey toolkit for Windows, built on AutoHotkey v2.**

[![CI](https://github.com/mikejhill/hotkit/actions/workflows/ci.yml/badge.svg)](https://github.com/mikejhill/hotkit/actions/workflows/ci.yml)
[![AutoHotkey v2](https://img.shields.io/badge/AutoHotkey-v2.0-334455)](https://www.autohotkey.com/)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

My personal Windows desktop automation, published
as a reusable engine. The repository holds **capabilities**: window toggling,
quick windows, display brightness and scale, layers, gestures, a shortcut
overlay. **Which key does what** lives in one JSON file outside the repository.

> This is a personal toolkit, shared because others may find the pieces useful.
> It is maintained for one setup; issues and PRs are welcome but may be declined
> if they don't fit. See [docs/philosophy.md](docs/philosophy.md).

## Features

| | |
| --- | --- |
| **Shortcuts in JSON** | Every hotkey is a line in `config.json`: keys, action, arguments, description. Validated at load, with conflict detection. |
| **Shortcut Overlay** | Searchable list of every active shortcut (tray › *Show Shortcuts*, or bind `osd.toggle`). |
| **Layers, Modifiers, and Gestures** | Switchable layers of bindings (with tray menu, toasts and overlay support), hold-a-key modifiers (e.g. CapsLock), tap / double-tap / hold on one key, press-and-release actions, per-app bindings, runtime-toggleable groups. |
| **Quick Windows** | Summon and dismiss any app as a floating window with one key. Generic; you define the instances. |
| **App Toggles** | Focus, minimize, or launch an app from a hotkey. |
| **Display** | DDC/CI and WMI brightness, gamma dimming, Night Light strength, display scale stepping. |
| **Desktop** | Light/dark theme with wallpaper, media keys, always-on-top with an indicator, last-window switching, window stacking (send back / bring forward without losing focus), lock-key state. |
| **Stay Awake** | Off-by-default toggles to keep the PC awake, keep the screen on, or keep the session unlocked (standard Windows power requests; never overrides an enforced lock), plus monitors off and sleep. See [docs/stay-awake.md](docs/stay-awake.md). |
| **Window Placement** | Put windows on a monitor, at a size and position, in a snap zone or grid cell, maximized or minimized, with one key or on a schedule. Restore whole layouts, opening missing apps, and save the windows you have open as a layout. See [docs/window-placement.md](docs/window-placement.md). |
| **Schedules** | Run any action on a cron schedule, at an interval, or when Hotkit starts or exits, the PC locks, unlocks, sleeps, wakes, goes idle, or changes power source. See [docs/schedules.md](docs/schedules.md). |
| **Plugins** | Drop an `.ahk` file into your config folder to add private actions. |
| **Tray Icon** | Ships with its own icon; point `tray.icon` at any `.ico`, `.dll` or `.exe` to use your own. |
| **Updates** | Checks GitHub for new releases and installs them into your clone from the tray, or automatically once you're idle. See [Updates](docs/configuration.md#updates). |
| **One Config Location** | `%USERPROFILE%\.config\hotkit\`, live-reloaded on save. |

## Quick Start

1. Install [AutoHotkey v2.0](https://www.autohotkey.com/) (v2.0.30 or later).
2. Clone and run:
   ```powershell
   git clone https://github.com/mikejhill/hotkit.git
   cd hotkit
   .\src\Main.ahk
   ```
3. On first run, `config\config.example.json` is copied to
   `%USERPROFILE%\.config\hotkit\config.json`. Edit it from the tray
   (*Edit Config*); the app restarts when you save.
4. Press the overlay hotkey (`RCtrl+RAlt+/` in the example) to see every shortcut.

To start at sign-in, put a shortcut to `src\Main.ahk` in `shell:startup`.

## Configuration in One Example

```jsonc
{
  "modifiers": { "caps": { "key": "CapsLock" } },
  "layers": ["1", "2"],
  "apps": {
    "notepad": { "name": "Notepad", "run": "notepad.exe", "match": "ahk_exe notepad.exe" }
  },
  "bindings": [
    { "modifier": "caps", "keys": "1", "action": "layer.activate", "args": ["1"] },
    { "modifier": "caps", "keys": "2", "action": "layer.activate", "args": ["2"] },
    { "modifier": "caps", "keys": "N", "action": "app.toggle", "args": ["notepad"], "layer": "1" },
    { "keys": ">^>!PgUp", "action": "brightness.increase" },
    { "keys": "F23", "gestures": { "tap": "media.playPause", "hold": "media.next" } }
  ]
}
```

- [Configuration reference](docs/configuration.md)
- [Action reference](docs/actions.md) (generated)
- [Stay awake, monitors off and sleep](docs/stay-awake.md) (read the security notes before using Keep Unlocked)
- [Hotkeys inside remote and virtual sessions](docs/relay-keys.md): relay keys for shortcuts on nested machines
- [Schedules](docs/schedules.md): cron, intervals, and events such as lock and unlock
- [Window placement](docs/window-placement.md): placement rules, layouts, and saving layouts
- [Writing plugins](docs/plugins.md) and [example plugins](examples/plugins/README.md)

Validate a config without starting anything, and see what the running app
logged to `hotkit.log`:

```powershell
AutoHotkey64.exe src\Main.ahk --check
python tools\check.py
```

## Repository Layout

```
src/         Main.ahk, Core/ (config, actions, bindings, plugins, tray), Modules/, Lib/, Ui/
assets/      hotkit.ico (default tray icon), brand/ (README marks, social preview, fonts/)
config/      config.example.json, config.schema.json
examples/    plugins/ (copyable example plugins)
tests/       unit/, integration/, e2e/ (AutoHotkey) + lib/TestRunner.ahk
tools/       test.py, check.py, lint.py, mutate.py, gen_docs.py, make_icon.py, make_brand.py
docs/        philosophy, architecture, configuration, actions, plugins, testing, relay keys
local/       generated, git-ignored
```

## Development

```powershell
python tools\test.py all        # lint, validate, unit, integration, e2e
python tools\test.py mutation   # mutation score of the unit suite
```

Details: [docs/testing.md](docs/testing.md), [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
