# Schedules

A schedule runs an action, or several in order, at set times, at a fixed interval, or when
something happens, such as Hotkit starting or the PC being locked. Any action
works, including `theme.set`, `brightness.set`, `run`, and actions that
plugins register.

```jsonc
"schedules": [
  // Dark theme at 7 PM. If the PC was asleep then, switch when it wakes.
  { "name": "evening", "cron": "0 19 * * *", "action": "theme.set", "args": ["dark"], "catchUp": true },
  { "name": "morning", "cron": "0 7 * * mon-fri", "action": "theme.set", "args": ["light"], "catchUp": true },

  // Set brightness whenever you come back to the PC.
  { "on": ["unlock", "resume"], "delay": "5s", "action": "brightness.set", "args": [70] },

  // A plugin's job every 30 minutes, only on one machine.
  { "every": "30m", "action": "myPlugin.sync", "machines": ["WORKPC"] },

  // Several steps in order, with a pause between them.
  { "name": "night", "cron": "0 22 * * *", "actions": [
    { "action": "theme.set", "args": ["dark"] },
    { "wait": "2s" },
    { "action": "brightness.set", "args": [30] },
    "power.allOff"
  ] }
]
```

A schedule needs `action` or `actions`, and at least one of `cron`, `every`,
or `on`. It runs whenever any of them fires.

| Field | Meaning |
| --- | --- |
| `action`, `args` | Action id and positional arguments ([actions.md](actions.md)) |
| `actions` | Instead of `action`: [steps](#several-actions) run in order |
| `continueOnError` | With `actions`: keep going after a step fails. Default `false`: the remaining steps are skipped |
| `captureOutput` | Keep what [`run.wait` programs print](#program-output) in the run's log. Default `true` |
| `name` | Unique name for `schedule.run` and the status log. Defaults to `schedules[N]` |
| `cron` | A [cron expression](#cron-expressions) in local time, or a list of them |
| `every` | Run at this interval: `"90s"`, `"15m"`, `"2h"`, `"1d"`, `"1h30m"` (at most 24 days). The first run is one interval after Hotkit starts |
| `on` | An [event](#events), or a list of them |
| `delay` | Wait this long after an `on` event before running, such as `"30s"` after `startup` for the network to come up (at most 24 days). Not allowed with `exit` or `sleep` |
| `idleAfter` | For `idle` and `active`: how long without keyboard or mouse input counts as idle. Default `"10m"`, at least `"10s"` |
| `catchUp` | With `cron`: when a time passed unseen, because the PC was asleep or the clock jumped ahead, run once afterwards instead of skipping it. Default `false` |
| `machines` | Only use this schedule on these computers, by name (`hostname` in a terminal). Useful when one config syncs to several PCs |
| `description` | Your own note |
| `enabled` | `false` skips the schedule. It still appears in the Schedules window, as *Disabled* |
| `allow` | What you can do to it [by hand](#schedules-window): `{ "run": false, "pause": false, "cancel": false }`. Each defaults to `true` |

Problems, such as a bad cron field or an unknown action, appear with the
other config problems (tray › *Show Config Problems*, and `--check`). Each run
is written to the status log (`%LOCALAPPDATA%\hotkit\hotkit.log`) and to the
schedule's history in the [Schedules window](#schedules-window).
`schedule.run` runs a schedule by name, so you can bind a key to try one out.

## Schedules Window

Tray › *Schedules* (or the `schedules.show` action) opens a window that lists
every schedule in the config, including disabled ones, ones for other PCs
(`machines`), and ones with problems. For each schedule it shows:

- its status: *Ready*, *Running*, *Waiting* (at a `wait` step), *Paused*, or
  *Problem* (such as an unknown action; *Run Now* is off until it is fixed);
- its triggers, steps, options, what it allows by hand, and its full config;
- the next ten timed runs (`cron` and `every`), and the events it runs on;
- its last 25 runs: when, what triggered it, the result (*OK*, *Failed*,
  *Skipped*, *Cancelled*, or *Interrupted* when Hotkit stopped mid-run), how
  long it took, and a log of each step, with what its
  [programs printed](#program-output). The log names each step's action but
  not its arguments or error messages, which can quote them, so text a step
  types or a command line isn't copied into the history file. Error messages
  are in the status log (*Open Status Log*).

A run in progress updates as it goes: the step it is on, what its program has
printed so far, and how long it has taken. The window moves on to a new run
when one starts, unless you selected an older run.

The buttons act on the selected schedule:

| Button | Does | Action | Turned off by |
| --- | --- | --- | --- |
| *Run Now* | Runs it now, even while paused | `schedule.run` | `"allow": { "run": false }` |
| *Pause* / *Resume* | Skips its `cron`, `every`, and `on` triggers until resumed. Survives reloads | `schedule.pause`, `schedule.resume` | `"allow": { "pause": false }` |
| *Cancel Wait* | Stops a run waiting at a `wait` step; its remaining steps don't run | `schedule.cancel` | `"allow": { "cancel": false }` |

`allow` also applies to those actions from a key or the tray: for example,
`schedule.run` on a schedule with `"allow": { "run": false }` fails with a
message. Another schedule's `schedule.run` step still runs it, and a paused
schedule still runs when another schedule calls it.

```jsonc
// Runs at 2 AM only; nobody can start or pause it by hand.
{ "name": "nightly-backup", "cron": "0 2 * * *", "action": "run.wait", "args": ["backup.cmd"],
  "allow": { "run": false, "pause": false } }
```

History and paused schedules are kept per PC in
`%LOCALAPPDATA%\hotkit\schedules.json`, by schedule name, so give schedules
a `name` to keep their history when you reorder the list. History of a
schedule removed from the config stays in the file and comes back if a
schedule of that name returns. `every` runs count from when
Hotkit started, so a reload starts their upcoming times over.

## Program Output

When a schedule runs a program with `run.wait`, what the program prints
(standard output and errors, in order) goes into the run's log in the
Schedules window, where it shows as it is printed. Many programs hold back
output that doesn't go to a console, so it can arrive in blocks or only at the
end. The last 100 lines are kept, up to
8,000 characters, without colors. Text is read as UTF-8 or UTF-16, or else in
the console's code page.

Once the program ends, the output is saved with the history in
`schedules.json` on this PC. Turn it
off for a program that prints private text, or one whose own console window
you want to read, since captured output doesn't appear there:

```jsonc
{ "name": "vault-sync", "every": "1h", "action": "run.wait", "args": ["vault.exe sync"],
  "captureOutput": false }
```

Turning it off affects new runs; output already saved goes away as newer runs
replace the last 25.

A few things have no output to keep:

- `run`, which doesn't wait for the program;
- a program that writes to its own log file instead of printing;
- what Windows can't start directly, such as a document or a program that asks
  for administrator rights, and any program when the temp folder is on a drive
  without sparse files, such as exFAT. The log then says the output wasn't
  captured.

Only schedules capture output; `run.wait` from a key or the tray doesn't.

## Several Actions

`actions` lists steps that run one after another. Each step is one of:

- an action id: `"power.allOff"`
- an action with arguments: `{ "action": "brightness.set", "args": [30] }`
- a pause: `{ "wait": "2s" }` (at most 24 days)

A step starts when the previous one returns. Actions that launch a program,
such as `run`, return once it has started; use `run.wait` to wait for it to
finish. A `run.wait` command that exits with a code other than 0 counts as a
failed step. When a step fails, its error shows like any failed action and the rest
are skipped, unless `continueOnError` is `true`. While a schedule's steps are
running, another trigger of the same schedule is skipped. A `wait` doesn't
hold up other schedules.

A `schedule.run` step runs that schedule's steps up to its first `wait`, then
continues with its own next step; it counts as failed when one of those steps
failed. `wait` steps are not allowed with the `exit` and `sleep` events,
including in schedules they reach through `schedule.run`, because Hotkit or
Windows won't wait for them.

## Cron Expressions

Five fields, separated by spaces, in the PC's local time:

```text
┌ minute (0-59)
│ ┌ hour (0-23)
│ │ ┌ day of month (1-31)
│ │ │ ┌ month (1-12 or jan-dec)
│ │ │ │ ┌ day of week (0-7 or sun-sat; 0 and 7 are Sunday)
* * * * *
```

| Form | Example | Means |
| --- | --- | --- |
| `*` | `* * * * *` | Every minute |
| Number or name | `30 7 * * *` | 7:30 every day |
| Range | `0 9 * * mon-fri` | 9:00 on weekdays |
| List | `0 8,12,17 * * *` | 8:00, 12:00, and 17:00 |
| Step | `*/15 * * * *` | Every 15 minutes |
| Step over a range | `0 8-18/2 * * *` | Every two hours from 8:00 to 18:00 |
| Shorthand | `@hourly`, `@daily` (`@midnight`), `@weekly`, `@monthly`, `@yearly` (`@annually`) | |

As in classic cron, when both day fields are restricted, a day matches if
either one does: `0 12 1 * fri` runs at noon on the 1st and on every Friday.

Hotkit checks the schedule just after each minute starts. A time that never
happens, such as February 30, is reported as a problem. Times that pass while
the PC is asleep or Hotkit isn't running are skipped unless `catchUp` is set.
`catchUp` runs a missed schedule once, however many of its times passed, and
runs several missed schedules in the order their times fell, so the latest
wins. It covers only gaps while Hotkit is running: a run missed while Hotkit
was closed is not made up at the next start. Add `"on": "startup"`
when you need that.

## Events

| Event | When |
| --- | --- |
| `startup` | Hotkit starts. A reload is not a startup |
| `reload` | Hotkit restarts itself: *Reload Script*, `app.reload`, a config change, or an update |
| `exit` | Hotkit exits: tray › *Exit*, `app.exit`, sign-out, or shutdown. Not on reload, and not when the process is killed. Keep these actions quick |
| `lock` | The session is locked (Win+L, or the screen saver locks it) |
| `unlock` | The session is unlocked |
| `sleep` | The PC is going to sleep or hibernate. Windows waits only briefly, so keep these actions quick |
| `resume` | The PC wakes from sleep or hibernate |
| `idle` | No keyboard or mouse input for `idleAfter` |
| `active` | Input again after `idle` |
| `pluggedIn` | The PC switches from battery to AC power |
| `unplugged` | The PC switches from AC power to battery |
| `remoteConnect` | Someone connects to this session over Remote Desktop |
| `remoteDisconnect` | That Remote Desktop connection ends |

To run something on every start, reloads included, use
`"on": ["startup", "reload"]`. On PCs with Modern Standby, Windows may not
report every short sleep; `unlock` is usually the more reliable signal that
you are back.

## From a Plugin

A plugin can register an action and schedule it from config, or add the
schedule itself during `init`:

```ahk
App.AddPlugin("backup", (settings) => BackupPlugin.Init(settings))

class BackupPlugin {
    static Init(settings) {
        ActionRegistry.Register("backup.run", (*) => BackupPlugin.Run(),
            { module: "plugin:backup", description: "Back up my notes" })
        Schedules.Add(Map("name", "backup", "cron", MapGet(settings, "cron", "0 12 * * *"),
            "action", "backup.run"), "plugin:backup")
        Schedules.On("lock", (event) => BackupPlugin.Run())
    }
}
```

`Schedules.On(event, fn)` calls `fn(event)` for any event in the table above.
For `idle` and `active` it uses the default idle time of 10 minutes.
`Schedules.On(event, fn, true)` calls `fn` before the event's schedules
instead of after them (not for `idle` and `active`). Hotkit uses it on `unlock` and `resume` to forget keys
held when the PC locked or slept, before a slow schedule action runs.
