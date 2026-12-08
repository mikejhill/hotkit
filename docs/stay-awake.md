# Stay Awake, Monitors Off and Sleep

The `power` module adds three independent toggles and a monitors-off action.
Every toggle starts **off**, is shown with a check mark under tray ›
*Actions* › *Stay Awake*, and is named in the tray tooltip while it is on
(for example `Hotkit 1.7.0: Keep Unlocked Until 2:30 AM`). While any toggle is
on, the tray icon also shows a muted coral warning circle with a near-white
"!" and a dark outline in its top-right corner, including on a custom icon.

| Toggle | What it does | Actions |
| --- | --- | --- |
| Keep Awake | The PC doesn't go to sleep. The screen can still turn off. | `power.keepAwake.toggle` / `.on` / `.off` |
| Keep Screen On | The screen stays on, and the PC stays awake. | `power.keepScreenOn.toggle` / `.on` / `.off` |
| Keep Unlocked | Keep Screen On, and your own screen saver is paused, so an idle session doesn't lock. | `power.keepUnlocked.toggle` / `.on` / `.off` |

`power.allOff` turns all three off. `monitors.off` turns every monitor off;
any key press or mouse movement turns them back on.

`power.sleep` puts the PC to sleep (S1–S3, via `SetSuspendState`), and
fails with a message if Windows refuses. On a Modern Standby PC, which has no
such sleep state, it turns the monitors off, which is how those PCs enter
standby, and releases Hotkit's power requests until the next key press or
mouse movement. That is best effort: another program's power request can keep
the PC active with the screen off. The stay-awake toggles don't block it, and
come back on wake.

## Time Limits

Each toggle can run for a set time and then turn itself off, like the
PowerToys Awake timer.

- **Tray:** each toggle has a submenu with *Off*, *On (No Time Limit)*, and
  *For 30 Minutes*, *1 Hour*, *2 Hours*, *4 Hours* or *8 Hours*.
- **Actions:** pass a number of minutes to `.on` or `.toggle`, for example
  `{ "action": "power.keepUnlocked.on", "args": [90] }`. Without it, the toggle
  stays on until you turn it off.
- The tray tooltip and the toast show the end time, and another toast says
  when the toggle turns off. Choosing again replaces the old limit.

## Security

> [!WARNING]
> **Keep Unlocked leaves your signed-in session open to anyone who can reach
> the keyboard, mouse or a remote session.** Use it only on a PC you control,
> in a place you trust, and turn it off when you're done. Hotkit shows a
> warning toast each time you turn it on.

- Use a time limit when you can, so Keep Unlocked can't be left on by
  mistake.
- Turning the monitors off (`monitors.off`) does not lock the PC. Press
  Win+L if you want it locked.
- Hotkit does not get around locks someone else enforces. If Group Policy or
  MDM sets a machine inactivity limit (`InactivityTimeoutSecs`, or the
  DeviceLock `MaxInactivityTimeDeviceLock` policy) or a forced screen saver,
  Keep Unlocked refuses to turn on and says why; Keep Screen On and Keep Awake
  still work. Hotkit never sends simulated key presses or mouse movement.
- Some locks are outside Hotkit's reach and stay in effect: Dynamic Lock
  (locks when your phone leaves), smart-card removal, and sign-in after the
  PC wakes from sleep if something else puts it to sleep.

## How It Works

- Keep Awake and Keep Screen On call `SetThreadExecutionState` with
  `ES_CONTINUOUS | ES_SYSTEM_REQUIRED` (plus `ES_DISPLAY_REQUIRED` for the
  screen), the same documented call PowerToys Awake uses. `powercfg
  /requests` (from an elevated prompt) lists Hotkit while one is on. Windows
  drops the request automatically when Hotkit exits.
- Keep Unlocked also pauses your screen saver with
  `SystemParametersInfo(SPI_SETSCREENSAVEACTIVE)` for the current session only.
  The setting in the registry is not changed, and Hotkit turns the screen saver
  back on when you turn Keep Unlocked off or exit Hotkit. If Hotkit is killed,
  the screen saver stays paused until you sign out.
- `monitors.off` waits about half a second (so releasing the hotkey doesn't
  wake the screens), then sends `WM_SYSCOMMAND` / `SC_MONITORPOWER`. While the
  monitors are off, Hotkit drops its screen-on request and only keeps the PC
  awake; the first input after that brings the screen-on request back. On PCs
  with Modern Standby, Windows may enter standby when the screens go off
  regardless; check with `powercfg /a`.

## Reloads and Restarts

A config reload (saving `config.json`, `app.reload`, or tray › *Reload
Script*) keeps the toggles that were on, with their time limits. Exiting
Hotkit, or starting it fresh, starts with everything off.

## Example Bindings

```jsonc
"bindings": [
  { "keys": "#!u", "action": "power.keepUnlocked.toggle", "description": "Keep Unlocked" },
  { "keys": "#!+u", "action": "power.keepUnlocked.on", "args": [480], "description": "Keep Unlocked for 8 Hours" },
  { "keys": "#!s", "action": "power.keepScreenOn.toggle", "description": "Keep Screen On" },
  { "keys": "#!m", "action": "monitors.off", "description": "Monitors Off" }
]
```

Set `"modules": { "power": { "enabled": false } }` to remove the actions and
the tray menu.
