#Requires AutoHotkey v2.0

#Include %A_LineFile%\..\..\Lib\Cron.ahk
#Include %A_LineFile%\..\..\Lib\JSON.ahk
#Include %A_LineFile%\..\ActionRegistry.ahk
#Include %A_LineFile%\..\Config.ahk

; Runs actions on a schedule: cron expressions, fixed intervals, and events
; such as startup, exit, lock, unlock, sleep, resume, and idle.
;
;   "schedules": [
;     { "name": "evening", "cron": "0 19 * * *", "action": "theme.set", "args": ["dark"], "catchUp": true },
;     { "on": ["unlock", "resume"], "action": "brightness.set", "args": [70] },
;     { "every": "30m", "action": "myPlugin.sync", "machines": ["WORKPC"] },
;     { "on": "resume", "actions": ["theme.toggle", { "wait": "2s" }, { "action": "brightness.set", "args": [60] }] }
;   ]
;
; A schedule needs an action, or a list of actions run in order, and at
; least one of cron, every, or on; it runs whenever any of them fires. Plugins add schedules from code with
; Schedules.Add(map) in their init, and react to events with
; Schedules.On("lock", fn).
class Schedules {
    static Events := ["startup", "reload", "exit", "lock", "unlock", "sleep", "resume", "idle", "active",
        "pluggedIn", "unplugged", "remoteConnect", "remoteDisconnect"]
    static Keys := ["name", "description", "action", "args", "actions", "continueOnError", "cron", "every", "on",
        "delay", "idleAfter", "catchUp", "captureOutput", "machines", "enabled", "allow"]
    ; What a person may do to a schedule by hand (the Schedules window and the
    ; schedule.* actions). Each defaults to true; "allow": { "run": false }
    ; turns one off.
    static AllowKeys := ["run", "pause", "cancel"]
    ; Runs kept per schedule in the history, and log lines kept per run.
    static HistoryLimit := 25
    static LogLimit := 100
    ; At most ~24.8 days: SetTimer periods are 32-bit milliseconds.
    static MaxEveryMs := 24 * 86400000
    static DefaultIdleMs := 600000
    static IdlePollMs := 5000
    static specs := []
    static problems := []
    ; Schedules from config that aren't running here: { name, source, reason, raw }
    ; for disabled ones, ones for other PCs, and ones with problems.
    static inactive := []
    ; name -> [run records], oldest first. A record is { trigger, start, end,
    ; result, reason, count, failures, log }; result is running, waiting, ok,
    ; failed, cancelled, skipped, or interrupted (Hotkit stopped mid-run).
    static runs := Map()
    ; name -> true for schedules paused by hand (their own triggers are skipped).
    static paused := Map()
    ; Machine-local file for history and paused schedules; "" keeps them in
    ; memory only (tests, --check).
    static StatePath := ""
    ; Saved state for names this config doesn't have (removed, renamed, or
    ; from another config file): written back untouched, never lost.
    static _otherPaused := []
    static _otherRuns := Map()
    ; run record -> what its current step is doing, for the Schedules window.
    ; Not part of the record, so it isn't saved.
    static _live := Map()
    ; Called with no arguments when a run starts, starts or logs a step, gets
    ; more program output, or ends, and
    ; when a schedule is paused or resumed (the Schedules window refreshes).
    static OnChange := ""
    ; Test seams: Runner(spec, trigger) replaces running the steps;
    ; Delayer(fn, ms) calls fn after a wait step or an event's delay (a one-shot timer, so a wait
    ; never holds up cron checks or other schedules).
    static Runner := ""
    static Delayer := (fn, ms) => SetTimer(fn, -ms)
    static Machine := A_ComputerName
    ; Set by App.Restart so a reload doesn't count as exit.
    static Restarting := false
    static _handlers := Map()
    ; Handlers registered with first: run before the event's schedules.
    static _firstHandlers := Map()
    static _timers := []
    ; spec -> continuation of a schedule paused at a wait step.
    static _pending := Map()
    ; name -> spec, rebuilt when the list changes.
    static _byName := Map()
    static _lastTick := ""
    static _acLine := ""
    static _started := false
    static _tickFn := (*) => Schedules._TimerTick()
    ; A_TimeIdle (GetLastInputInfo) counts keyboard and mouse whichever hooks
    ; are installed; A_TimeIdlePhysical would ignore the mouse with only the
    ; keyboard hook.
    static _idleFn := (*) => Schedules.PollIdle(A_TimeIdle)

    static Reset(problems := "") {
        Schedules.Stop()
        Schedules.specs := []
        Schedules.inactive := []
        Schedules._byName := Map()
        Schedules.runs := Map()
        Schedules.runs.CaseSense := "Off"
        Schedules.paused := Map()
        Schedules.paused.CaseSense := "Off"
        Schedules._otherPaused := []
        Schedules._otherRuns := Map()
        Schedules.problems := problems is Array ? problems : []
        Schedules._handlers := Map()
        Schedules._handlers.CaseSense := "Off"
        Schedules._firstHandlers := Map()
        Schedules._firstHandlers.CaseSense := "Off"
        Schedules._lastTick := ""
        Schedules._handlerIdle := false
        Schedules._live := Map()
    }

    ; Adds the "schedules" list from config.
    static LoadConfig(cfg) {
        raw := cfg.Get("schedules", [])
        if !(raw is Array) {
            Schedules.problems.Push("schedules: must be a list.")
            return
        }
        for i, item in raw
            Schedules.Add(item, "schedules[" i "]")
    }

    ; Normalizes and validates one schedule. Returns the spec, or "" when it
    ; is disabled, belongs to another machine, or has a problem (reported).
    static Add(raw, source := "plugin") {
        if !(raw is Map) {
            Schedules.problems.Push(source ": schedule must be an object.")
            return Schedules._Inactive(raw, source, "", "Problem: schedule must be an object.")
        }
        label := source
        name := ""
        try {
            name := MapGet(raw, "name", "")
            if !(name is String)
                throw ValueError("'name' must be a string.")
            if (name != "")
                label := source " (" name ")"
            for key in raw {
                if !Schedules._Includes(Schedules.Keys, key)
                    throw ValueError("unknown field '" key "'.")
            }
            if (raw.Has("enabled") && !raw["enabled"])
                return Schedules._Inactive(raw, source, name, "Disabled")
            if (raw.Has("machines") && !Schedules.MachineMatches(raw["machines"], Schedules.Machine))
                return Schedules._Inactive(raw, source, name, "Not used on this PC")
            if (raw.Has("description") && !(raw["description"] is String))
                throw ValueError("'description' must be a string.")
            steps := Schedules.ParseSteps(raw)
            spec := {
                name: name != "" ? name : source,
                source: source,
                raw: raw,
                problems: [],
                allow: Schedules.ParseAllow(raw),
                run: "",
                everyText: "",
                everyStart: "",
                description: MapGet(raw, "description", ""),
                steps: steps,
                continueOnError: Schedules._Bool(raw, "continueOnError"),
                ; On unless turned off: run.wait's program output goes in the run's log.
                captureOutput: !raw.Has("captureOutput") || Schedules._Bool(raw, "captureOutput"),
                running: false,
                crons: [],
                next: [],
                every: 0,
                events: Map(),
                delay: 0,
                idleAfter: Schedules.DefaultIdleMs,
                idle: false,
                catchUp: Schedules._Bool(raw, "catchUp"),
            }
            spec.events.CaseSense := "Off"
            for text in Schedules._List(raw, "cron")
                spec.crons.Push(Cron.Parse(text))
            for expr in spec.crons {
                if (expr.Next(A_Now) = "")
                    throw ValueError("cron '" expr.text "' never matches a real date.")
            }
            if raw.Has("every") {
                spec.every := Schedules.ParseDuration(raw["every"], "every")
                spec.everyText := raw["every"]
                if (spec.every > Schedules.MaxEveryMs)
                    throw ValueError("'every' can be at most 24 days.")
            }
            for event in Schedules._List(raw, "on")
                spec.events[Schedules.EventName(event)] := true
            if (!spec.crons.Length && !spec.every && !spec.events.Count)
                throw ValueError("needs 'cron', 'every', or 'on'.")
            if (spec.catchUp && !spec.crons.Length)
                throw ValueError("'catchUp' needs 'cron'.")
            if raw.Has("delay") {
                spec.delay := Schedules.ParseDuration(raw["delay"], "delay")
                if (spec.delay > Schedules.MaxEveryMs)
                    throw ValueError("'delay' can be at most 24 days.")
                if (!spec.events.Count)
                    throw ValueError("'delay' applies to 'on' events; this schedule has none.")
                for event in ["exit", "sleep"] {
                    if spec.events.Has(event)
                        throw ValueError("'delay' can't be used with '" event "': Hotkit or Windows won't wait.")
                }
            }
            if Schedules._HasWait(spec.steps) {
                for event in ["exit", "sleep"] {
                    if spec.events.Has(event)
                        throw ValueError("'wait' steps can't be used with '" event "': Hotkit or Windows won't wait.")
                }
            }
            if raw.Has("idleAfter") {
                if (!spec.events.Has("idle") && !spec.events.Has("active"))
                    throw ValueError("'idleAfter' needs 'on' to include 'idle' or 'active'.")
                spec.idleAfter := Schedules.ParseDuration(raw["idleAfter"], "idleAfter")
                if (spec.idleAfter < 10000)
                    throw ValueError("'idleAfter' must be at least 10s.")
            }
            for other in Schedules.specs {
                if (other.name = spec.name)
                    throw ValueError("another schedule is already named '" spec.name "'.")
            }
        } catch as e {
            Schedules.problems.Push(label ": " e.Message)
            Schedules._Inactive(raw, source, name is String ? name : "", "Problem: " e.Message)
            return ""
        }
        Schedules.specs.Push(spec)
        return spec
    }

    static _Inactive(raw, source, name, reason) {
        Schedules.inactive.Push({ name: name != "" ? name : source, source: source, reason: reason, raw: raw })
        return ""
    }

    ; "allow": { "run": false, ... } -> { run, pause, cancel }. Throws ValueError.
    static ParseAllow(raw) {
        allow := { run: true, pause: true, cancel: true }
        if !raw.Has("allow")
            return allow
        value := raw["allow"]
        if !(value is Map)
            throw ValueError("'allow' must be an object such as { `"run`": false }.")
        for key in value {
            if !Schedules._Includes(Schedules.AllowKeys, key)
                throw ValueError("'allow' has unknown field '" key "'; use run, pause, or cancel.")
            allow.%StrLower(key)% := Schedules._Bool(value, key, "allow." key)
        }
        return allow
    }

    ; The steps of a schedule: "action"/"args", or "actions", a list of action
    ; references (an id, or { "action", "args" }) and { "wait": "2s" } pauses.
    ; Returns [{ action, args }] and [{ wait: ms }] items. Throws ValueError.
    static ParseSteps(raw) {
        if raw.Has("actions") {
            if (raw.Has("action") || raw.Has("args"))
                throw ValueError("use either 'action' (with 'args') or 'actions', not both.")
            list := raw["actions"]
            if !(list is Array) || !list.Length
                throw ValueError("'actions' must be a non-empty list.")
            steps := []
            for i, item in list {
                where := "actions[" i "]"
                if (item is Map && item.Has("wait")) {
                    if (item.Count != 1)
                        throw ValueError(where ": a wait step takes only 'wait'.")
                    ms := Schedules.ParseDuration(item["wait"], where ".wait")
                    if (ms > Schedules.MaxEveryMs)
                        throw ValueError(where ": 'wait' can be at most 24 days.")
                    steps.Push({ wait: ms })
                    continue
                }
                if (item is Map) {
                    for key in item {
                        if (key != "action" && key != "args")
                            throw ValueError(where ": unknown field '" key "'.")
                    }
                }
                if !(item is String) && !(item is Map && item.Has("action") && item["action"] is String)
                    throw ValueError(where ": use an action id, { `"action`": ..., `"args`": [...] }, or { `"wait`": `"2s`" }.")
                ref := ActionRegistry.ParseRef(item)
                steps.Push({ action: ref.action, args: ref.args })
            }
            if !Schedules._HasAction(steps)
                throw ValueError("'actions' needs at least one action, not only waits.")
            return steps
        }
        if !raw.Has("action")
            throw ValueError("needs 'action' or 'actions'.")
        if !(raw["action"] is String)
            throw ValueError("'action' must be an action id string.")
        ref := ActionRegistry.ParseRef(raw)
        return [{ action: ref.action, args: ref.args }]
    }

    ; true/false field (JSON true and false load as 1 and 0). Throws ValueError.
    static _Bool(raw, key, label := key) {
        value := MapGet(raw, key, false)
        if !(value is Integer) || (value != 0 && value != 1)
            throw ValueError("'" label "' must be true or false.")
        return value
    }

    static _HasWait(steps) {
        for step in steps {
            if step.HasOwnProp("wait")
                return true
        }
        return false
    }

    static _HasAction(steps) {
        for step in steps {
            if step.HasOwnProp("action")
                return true
        }
        return false
    }

    ; "theme.set, wait 2s, brightness.set" for the status log.
    static Describe(steps) {
        out := ""
        for step in steps
            out .= (A_Index = 1 ? "" : ", ") (step.HasOwnProp("wait") ? "wait " (Mod(step.wait, 1000) ? Round(step.wait / 1000, 1) : step.wait // 1000) "s" : step.action)
        return out
    }

    ; Reports schedules whose actions don't exist. Call after plugins load.
    ; Schedules caught in a schedule.run loop are reported and dropped.
    static Validate() {
        keep := []
        for spec in Schedules.specs {
            for step in spec.steps {
                if (step.HasOwnProp("action") && !ActionRegistry.Has(step.action)) {
                    Schedules.problems.Push(spec.source " (" spec.name "): unknown action '" step.action "'.")
                    spec.problems.Push("Unknown action '" step.action "'.")
                }
            }
            chain := Schedules.RunLoop(spec)
            waits := Schedules._WaitingTarget(spec)
            if (chain != "") {
                Schedules.problems.Push(spec.source " (" spec.name "): schedule.run calls loop back: " chain ".")
                Schedules._Inactive(spec.raw, spec.source, spec.name, "Problem: schedule.run calls loop back: " chain ".")
            } else if (waits != "") {
                Schedules.problems.Push(spec.source " (" spec.name "): runs '" waits "', which has 'wait' steps; "
                    "exit and sleep schedules can't wait.")
                Schedules._Inactive(spec.raw, spec.source, spec.name, "Problem: runs '" waits "', which has 'wait' steps.")
            } else {
                keep.Push(spec)
            }
        }
        Schedules.specs := keep
        Schedules._byName := Map()
    }

    ; Follows schedule.run steps from spec. Returns a chain that comes back to
    ; spec ("a -> b -> a"), otherwise "".
    static RunLoop(spec) {
        ; Depth-first with an explicit stack: long chains don't hit
        ; AutoHotkey's recursion limit.
        seen := Map()
        stack := [{ node: spec, chain: spec.name }]
        while stack.Length {
            item := stack.Pop()
            targets := Schedules._RunTargets(item.node)
            i := targets.Length
            while (i >= 1) {
                target := targets[i--]
                if (target = spec)
                    return item.chain " -> " target.name
                if seen.Has(target.name)
                    continue
                seen[target.name] := true
                stack.Push({ node: target, chain: item.chain " -> " target.name })
            }
        }
        return ""
    }

    ; For an exit or sleep schedule: the name of a schedule it reaches through
    ; schedule.run that has wait steps, or "".
    static _WaitingTarget(spec) {
        if (!spec.events.Has("exit") && !spec.events.Has("sleep"))
            return ""
        seen := Map()
        pending := Schedules._RunTargets(spec)
        while pending.Length {
            target := pending.RemoveAt(1)
            if seen.Has(target.name)
                continue
            seen[target.name] := true
            if Schedules._HasWait(target.steps)
                return target.name
            for next in Schedules._RunTargets(target)
                pending.Push(next)
        }
        return ""
    }

    ; Schedules that spec's schedule.run steps call, in order.
    static _RunTargets(spec) {
        out := []
        for step in spec.steps {
            if (!step.HasOwnProp("action") || step.action != "schedule.run" || !step.args.Length
                || IsObject(step.args[1]))
                continue
            target := Schedules._Find(String(step.args[1]))
            if (target != "")
                out.Push(target)
        }
        return out
    }

    static _Find(name) {
        if IsObject(name)
            return ""
        if (Schedules._byName.Count != Schedules.specs.Length) {
            Schedules._byName := Map()
            Schedules._byName.CaseSense := "Off"
            for spec in Schedules.specs
                Schedules._byName[spec.name] := spec
        }
        return Schedules._byName.Has(String(name)) ? Schedules._byName[String(name)] : ""
    }

    ; Plugins: Schedules.On("unlock", (event) => ...). Runs alongside schedules;
    ; with first, before them (for Hotkit's own recovery, such as forgetting
    ; held keys, that a slow schedule action must not hold up). Not for idle
    ; and active, whose schedules each have their own idle time.
    static On(event, fn, first := false) {
        name := Schedules.EventName(event)
        if !HasMethod(fn)
            throw TypeError("Schedules.On: handler for '" name "' is not callable.")
        if (first && (name = "idle" || name = "active"))
            throw ValueError("Schedules.On: '" name "' handlers can't run first.")
        handlers := first ? Schedules._firstHandlers : Schedules._handlers
        if !handlers.Has(name)
            handlers[name] := []
        handlers[name].Push(fn)
    }

    ; ---------------- Parsing                       ------------------------------

    ; "90s", "15m", "2h", "1d", "1h30m" -> milliseconds. Throws ValueError.
    static ParseDuration(value, field := "duration") {
        text := value is String ? StrLower(StrReplace(value, " ")) : ""
        if (text = "" || !RegExMatch(text, "^(?:(\d+)d)?(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$", &m))
            throw ValueError("'" field "' must be a duration such as '90s', '15m', '2h', or '1h30m'.")
        ms := ((m[1] = "" ? 0 : Integer(m[1])) * 86400
            + (m[2] = "" ? 0 : Integer(m[2])) * 3600
            + (m[3] = "" ? 0 : Integer(m[3])) * 60
            + (m[4] = "" ? 0 : Integer(m[4]))) * 1000
        if (ms <= 0)
            throw ValueError("'" field "' must be longer than zero.")
        return ms
    }

    ; Canonical event name, case-insensitive. Throws ValueError.
    static EventName(event) {
        if (event is String) {
            for name in Schedules.Events {
                if (name = event)
                    return name
            }
        }
        list := ""
        for name in Schedules.Events
            list .= (A_Index = 1 ? "" : ", ") name
        throw ValueError("unknown event '" (IsObject(event) ? "{…}" : event) "'; use one of: " list ".")
    }

    static MachineMatches(machines, machine) {
        if (machines is String)
            machines := [machines]
        if !(machines is Array) || !machines.Length
            throw ValueError("'machines' must be a computer name or a list of them.")
        for m in machines {
            if !(m is String)
                throw ValueError("'machines' must be a computer name or a list of them.")
            if (m = machine)
                return true
        }
        return false
    }

    ; WM_WTSSESSION_CHANGE wParam -> event name, or "".
    static SessionEvent(code) {
        switch code {
            case 3: return "remoteConnect"
            case 4: return "remoteDisconnect"
            case 7: return "lock"
            case 8: return "unlock"
        }
        return ""
    }

    ; WM_POWERBROADCAST wParam -> "sleep", "resume", "power" (power source
    ; may have changed), or "". Resume uses PBT_APMRESUMEAUTOMATIC, which
    ; Windows always sends, and ignores PBT_APMRESUMESUSPEND so it runs once.
    static PowerEvent(code) {
        switch code {
            case 0x4: return "sleep"
            case 0x12: return "resume"
            case 0xA: return "power"
        }
        return ""
    }

    ; AC line status before and after (0 battery, 1 AC, 255 unknown).
    static PowerSourceEvent(before, after) {
        if (before = 0 && after = 1)
            return "pluggedIn"
        if (before = 1 && after = 0)
            return "unplugged"
        return ""
    }

    ; ---------------- Running                       ------------------------------

    ; Starts timers and event watchers (run mode). Fire("startup") or
    ; Fire("reload") afterwards runs the startup schedules.
    static Start() {
        Schedules.Stop()
        Schedules._started := true
        now := A_Now
        anyCron := false
        for spec in Schedules.specs {
            spec.next := []
            for expr in spec.crons
                spec.next.Push(expr.Next(now))
            anyCron := anyCron || spec.crons.Length
            if (spec.every) {
                spec.everyStart := now
                fn := Schedules._RunLater.Bind(Schedules, spec, "every", 0)
                SetTimer(fn, spec.every)
                Schedules._timers.Push(fn)
            }
        }
        if (anyCron) {
            Schedules._lastTick := SubStr(now, 1, 12)
            Schedules._ArmTick()
        }
        if Schedules._Uses(["lock", "unlock", "remoteConnect", "remoteDisconnect"]) {
            OnMessage(0x02B1, Schedules._OnSession)
            if !DllCall("wtsapi32\WTSRegisterSessionNotification", "Ptr", A_ScriptHwnd, "UInt", 0)
                Schedules.problems.Push("schedules: couldn't watch for lock and unlock (error " A_LastError ").")
        }
        if Schedules._Uses(["sleep", "resume", "pluggedIn", "unplugged"]) || anyCron {
            Schedules._acLine := Schedules.ReadAcLine()
            OnMessage(0x0218, Schedules._OnPower)
        }
        if Schedules._Uses(["idle", "active"])
            SetTimer(Schedules._idleFn, Schedules.IdlePollMs)
        if Schedules._Uses(["exit"])
            OnExit(Schedules._OnExit)
    }

    static Stop() {
        for fn in Schedules._timers
            try SetTimer(fn, 0)
        Schedules._timers := []
        for spec, fn in Schedules._pending {
            try SetTimer(fn, 0)
            spec.running := false
            Schedules._Log(spec, "Stopped: Hotkit reloaded or exited.")
            Schedules._EndRun(spec, "cancelled")
        }
        Schedules._pending := Map()
        try SetTimer(Schedules._tickFn, 0)
        try SetTimer(Schedules._idleFn, 0)
        if (Schedules._started) {
            OnMessage(0x02B1, Schedules._OnSession, 0)
            OnMessage(0x0218, Schedules._OnPower, 0)
            OnExit(Schedules._OnExit, 0)
            try DllCall("wtsapi32\WTSUnRegisterSessionNotification", "Ptr", A_ScriptHwnd)
            Schedules._started := false
        }
    }

    ; Runs every schedule and handler for an event.
    static Fire(event) {
        Schedules._CallHandlers(Schedules._firstHandlers, event)
        for spec in Schedules.specs {
            if spec.events.Has(event)
                Schedules._RunLater(spec, event, spec.delay)
        }
        Schedules._CallHandlers(Schedules._handlers, event)
    }

    static _CallHandlers(handlers, event) {
        if !handlers.Has(event)
            return
        for fn in handlers[event] {
            try {
                fn.Call(event)
            } catch as e {
                StatusLog.Warn("schedules: " event " handler failed: " e.Message)
            }
        }
    }

    ; Runs the schedules whose cron times have come. `now` is YYYYMMDDHHMISS.
    ; Times that passed unseen (the PC slept, or the clock jumped ahead) run
    ; once if the schedule sets catchUp and are skipped otherwise. Runs go in
    ; the order their times fell, catch-up runs first, so the latest one wins.
    static Tick(now := A_Now) {
        minute := SubStr(now, 1, 12)
        if (minute = Schedules._lastTick)
            return
        clockBack := Schedules._lastTick != "" && minute < Schedules._lastTick
        Schedules._lastTick := minute
        before := DateAdd(minute "00", -1, "Minutes")
        queue := []
        for spec in Schedules.specs {
            due := false, missedAt := ""
            for i, expr in spec.crons {
                if (clockBack) {
                    ; The clock moved back: start over from the new time.
                    spec.next[i] := expr.Next(now)
                    continue
                }
                at := spec.next[i]
                if (at = "" || SubStr(at, 1, 12) > minute)
                    continue
                if (SubStr(at, 1, 12) = minute || SubStr(expr.Next(before), 1, 12) = minute)
                    due := true
                if (SubStr(at, 1, 12) < minute) {
                    last := Schedules.LastBefore(expr, at, minute)
                    if (missedAt = "" || last > missedAt)
                        missedAt := last
                }
                spec.next[i] := expr.Next(now)
            }
            if Schedules.IsPaused(spec) {
                ; Times that come while paused are dropped here, so a schedule
                ; resumed by an earlier run in this tick doesn't run them.
                if (due || missedAt != "")
                    StatusLog.Info("schedule " spec.name ": cron skipped, paused")
                continue
            }
            if (due)
                queue.Push({ spec: spec, at: minute "00", trigger: "cron" })
            else if (missedAt != "") {
                if (spec.catchUp)
                    queue.Push({ spec: spec, at: missedAt, trigger: "cron (catch-up for " missedAt ")" })
                else {
                    StatusLog.Info("schedule " spec.name ": skipped " missedAt ", missed while the PC was asleep or busy")
                    Schedules._Skip(spec, "cron", "Missed " FormatTime(missedAt, "yyyy-MM-dd HH:mm")
                        " while the PC was asleep or busy.")
                }
            }
        }
        for item in Schedules.SortByTime(queue)
            Schedules.Run(item.spec, item.trigger)
    }

    ; The latest match of expr before `minute` (YYYYMMDDHHMI), and no earlier
    ; than `first`, a match known to have passed.
    static LastBefore(expr, first, minute) {
        last := expr.Previous(minute "00")
        return (last = "" || last < first) ? first : last
    }

    ; Stable insertion sort by .at.
    static SortByTime(items) {
        out := []
        for item in items {
            i := out.Length
            while (i >= 1 && out[i].at > item.at)
                i--
            out.InsertAt(i + 1, item)
        }
        return out
    }

    ; Fires idle and active for each schedule's own idleAfter. idleMs is how
    ; long the keyboard and mouse have been untouched.
    static PollIdle(idleMs) {
        for spec in Schedules.specs {
            if (!spec.events.Has("idle") && !spec.events.Has("active"))
                continue
            isIdle := idleMs >= spec.idleAfter
            if (isIdle = spec.idle)
                continue
            spec.idle := isIdle
            event := isIdle ? "idle" : "active"
            if spec.events.Has(event)
                Schedules._RunLater(spec, event, spec.delay)
        }
        Schedules._HandlersFor(idleMs)
    }

    ; Plugin handlers for idle/active use the default idle time.
    static _handlerIdle := false
    static _HandlersFor(idleMs) {
        isIdle := idleMs >= Schedules.DefaultIdleMs
        if (isIdle = Schedules._handlerIdle)
            return
        Schedules._handlerIdle := isIdle
        event := isIdle ? "idle" : "active"
        if Schedules._handlers.Has(event) {
            for fn in Schedules._handlers[event]
                try fn.Call(event)
        }
    }

    ; Runs a schedule's action now (the schedule.run action).
    ; Throws the first step error from before the schedule's first wait, so
    ; a schedule that calls this one stops too (unless continueOnError).
    ; Run by hand (a key, the tray, the Schedules window), it needs
    ; allow.run. As a step of another schedule (caller, passed by RunSteps),
    ; it doesn't. Either way it runs while the schedule is paused.
    static RunNow(name, caller := "") {
        spec := Schedules._Find(name)
        if (spec = "")
            throw ValueError("No schedule named '" name "'.")
        if (!IsObject(caller) && !spec.allow.run)
            throw Error("The " spec.name " schedule can't be run by hand.")
        failed := Schedules.Run(spec, IsObject(caller) ? "schedule.run from " caller.name : "manual", false)
        if (IsInteger(failed) && failed > 0 && spec.HasOwnProp("lastError")) {
            ; Already reported by RunSteps: a calling schedule won't report
            ; it again, and a hotkey's report shows the original message.
            err := spec.lastError
            err.scheduleReported := true
            throw err
        }
        return failed
    }

    ; Runs a schedule for a trigger. Automatic triggers (cron, every, events)
    ; are skipped while the schedule is paused.
    static Run(spec, trigger, automatic := true) {
        if (automatic && Schedules.IsPaused(spec)) {
            StatusLog.Info("schedule " spec.name ": " trigger " skipped, paused")
            return
        }
        if (spec.running) {
            StatusLog.Warn("schedule " spec.name ": " trigger " skipped, it is still running")
            Schedules._Skip(spec, trigger, "Skipped: the previous run hadn't finished.")
            return
        }
        StatusLog.Info("schedule " spec.name ": " trigger " -> " Schedules.Describe(spec.steps))
        spec.running := true
        Schedules._BeginRun(spec, trigger)
        if HasMethod(Schedules.Runner) {
            failed := 0
            try {
                failed := Schedules.Runner.Call(spec, trigger)
                return failed
            } catch as e {
                failed := 1
                StatusLog.Warn("schedule " spec.name ": " e.Message)
                Schedules._Log(spec, "Failed (" Type(e) "; details in the status log).")
                throw e
            } finally {
                spec.running := false
                Schedules._EndRun(spec, IsInteger(failed) && failed > 0 ? "failed" : "ok")
            }
        }
        try {
            return Schedules.RunSteps(spec)
        } catch as e {
            spec.running := false
            StatusLog.Warn("schedule " spec.name ": " e.Message)
            Schedules._Log(spec, "Failed (" Type(e) "; details in the status log).")
            Schedules._EndRun(spec, "failed")
            throw e
        }
    }

    ; Runs the steps in order from `start`. A wait hands the rest to a timer
    ; and returns. A failed action is reported like a hotkey's and stops the
    ; rest unless continueOnError is set. Clears spec.running when the last
    ; step is done. Returns the number of actions that failed before the
    ; first wait (or the end).
    static RunSteps(spec, start := 1) {
        failed := 0
        if spec.HasOwnProp("lastError")
            spec.DeleteProp("lastError")
        i := start
        while (i <= spec.steps.Length) {
            step := spec.steps[i]
            if step.HasOwnProp("wait") {
                ; A token per wait: a cancelled wait's timer can't resume a
                ; later run of the same schedule.
                token := {}
                spec.waitToken := token
                fn := Schedules._Resume.Bind(Schedules, spec, i + 1, token)
                Schedules._pending[spec] := fn
                Schedules._Log(spec, "Waiting " Schedules.DurationText(step.wait) ".", "waiting")
                ; Saved here too, so a reload during the wait keeps the steps so far.
                Schedules.SaveState()
                Schedules.Delayer.Call(fn, step.wait)
                return failed
            }
            Schedules._SetLive(spec, "Running: " step.action)
            try {
                ; schedule.run steps call RunNow directly, so it knows the
                ; caller (a key pressed during a long step runs on another
                ; thread and must still count as by hand).
                if (step.action = "schedule.run" && step.args.Length = 1)
                    result := Schedules.RunNow(step.args[1], spec)
                else if (spec.captureOutput && ActionRegistry.Get(step.action).HasOwnProp("capture"))
                    result := Schedules._RunCaptured(spec, step)
                else
                    result := ActionRegistry.Invoke(step.action, step.args)
                ; run.wait returns the program's exit code instead of throwing.
                if (step.action = "run.wait" && IsInteger(result) && result != 0)
                    throw Error("the command exited with code " result ".")
                Schedules._Log(spec, "OK: " step.action Schedules.ResultText(step, result), "running")
            } catch as e {
                failed++
                if IsObject(spec.run)
                    spec.run.failures++
                ; The message can quote arguments, so history gets only the
                ; action; the status log keeps the message.
                StatusLog.Warn("schedule " spec.name ": " step.action " failed: " e.Message)
                Schedules._Log(spec, "Failed: " step.action " (" Type(e) "; details in the status log).")
                if (failed = 1)
                    spec.lastError := e
                if !e.HasOwnProp("scheduleReported") {
                    if HasMethod(ActionRegistry.OnError)
                        ActionRegistry.OnError.Call(step.action, e)
                    else
                        ActionRegistry._DefaultOnError(step.action, e)
                }
                if (!spec.continueOnError) {
                    if (i < spec.steps.Length) {
                        StatusLog.Warn("schedule " spec.name ": " step.action " failed (" e.Message "), skipped the rest")
                        Schedules._Log(spec, "Skipped the remaining steps.")
                    }
                    break
                }
                StatusLog.Warn("schedule " spec.name ": " step.action " failed (" e.Message "), continuing")
            }
            i++
        }
        spec.running := false
        Schedules._EndRun(spec, "ok")
        return failed
    }

    ; Runs a step that can hand over its program's output, logs the output,
    ; and returns the exit code.
    static _RunCaptured(spec, step) {
        started := FormatTime(, "HH:mm:ss")
        onOutput := (r) => Schedules._SetLive(spec, Schedules.LiveOutputText(step, r), started)
        r := ActionRegistry.Get(step.action).capture.Call(onOutput, step.args*)
        Schedules._Log(spec, Schedules.OutputText(r))
        return r.exitCode
    }

    ; Pure: the log entry for a program's output, its lines indented under it.
    static OutputText(r) {
        if !r.captured
            return "Output not captured: Windows couldn't start this directly, or the temp folder's drive can't hold it."
        if (r.output = "")
            return "No output."
        return (r.cut ? "Output (only the end is kept):" : "Output:") "`n    " StrReplace(r.output, "`n", "`n    ")
    }

    ; Pure: what a program still running has printed so far.
    static LiveOutputText(step, r) {
        text := (r.ended ? "Ended: " step.action ". This run goes on when a newer one is done." : "Running: " step.action)
        if (r.output = "")
            return text
        return text "`n" Schedules.OutputText({ output: r.output, captured: true, cut: r.cut })
    }

    static _Resume(spec, start, token := "", *) {
        if !Schedules._pending.Has(spec)
            return ; cancelled by Stop or Reset
        if (IsObject(token) && (!spec.HasOwnProp("waitToken") || spec.waitToken != token))
            return ; a cancelled wait; the pending one belongs to a later run
        Schedules._pending.Delete(spec)
        if IsObject(spec.run) {
            spec.run.result := "running"
            Schedules._Changed()
        }
        try {
            Schedules.RunSteps(spec, start)
        } catch as e {
            spec.running := false
            StatusLog.Warn("schedule " spec.name ": " e.Message)
            Schedules._Log(spec, "Failed (" Type(e) "; details in the status log).")
            Schedules._EndRun(spec, "failed")
        }
    }

    static _RunLater(spec, trigger, delayMs, *) {
        ; A repeating timer counts its next interval from this firing.
        if (trigger = "every")
            spec.everyStart := A_Now
        ; A paused schedule doesn't queue a delayed run, which could fire
        ; after it's resumed. Run checks again when the delay ends.
        if (Schedules.IsPaused(spec)) {
            StatusLog.Info("schedule " spec.name ": " trigger " skipped, paused")
            return
        }
        if (delayMs > 0)
            Schedules.Delayer.Call((*) => Schedules.Run(spec, trigger), delayMs)
        else
            Schedules.Run(spec, trigger)
    }

    ; ---------------- By hand, status, and history  ------------------------------

    static IsPaused(spec) => Schedules.paused.Has(spec.name)
    static IsWaiting(spec) => Schedules._pending.Has(spec)

    ; Pauses or resumes a schedule's own triggers (cron, every, on); it can
    ; still be run by hand. Throws when there is no such schedule or it
    ; doesn't allow pausing.
    static SetPaused(name, on := true) {
        spec := Schedules._Need(name)
        if !spec.allow.pause
            throw Error("The " spec.name " schedule can't be paused.")
        on := !!on
        if (on = Schedules.IsPaused(spec))
            return
        if (on) {
            Schedules.paused[spec.name] := true
        } else {
            Schedules.paused.Delete(spec.name)
            ; Cron times that passed while paused aren't caught up.
            if (spec.next.Length = spec.crons.Length) {
                for i, expr in spec.crons
                    spec.next[i] := expr.Next(A_Now)
            }
        }
        StatusLog.Info("schedule " spec.name ": " (on ? "paused" : "resumed"))
        Schedules.SaveState()
        Schedules._Changed()
    }

    static TogglePaused(name) {
        spec := Schedules._Need(name)
        Schedules.SetPaused(spec.name, !Schedules.IsPaused(spec))
    }

    ; Cancels a run that is waiting at a wait step: its remaining steps don't
    ; run. Throws when it isn't waiting or doesn't allow cancelling.
    static Cancel(name) {
        spec := Schedules._Need(name)
        if !spec.allow.cancel
            throw Error("The " spec.name " schedule's runs can't be cancelled.")
        if !Schedules._pending.Has(spec)
            throw Error("The " spec.name " schedule isn't waiting, so there is nothing to cancel.")
        ; Uninterrupted: a trigger landing mid-cancel mustn't start a run
        ; whose record this then ends.
        wasCritical := A_IsCritical
        Critical("On")
        try {
            try SetTimer(Schedules._pending[spec], 0)
            Schedules._pending.Delete(spec)
            StatusLog.Info("schedule " spec.name ": cancelled")
            Schedules._Log(spec, "Cancelled by hand.")
            Schedules._EndRun(spec, "cancelled")
            spec.running := false
        } finally {
            Critical(wasCritical ? wasCritical : "Off")
        }
    }

    static _Need(name) {
        spec := Schedules._Find(name)
        if (spec = "")
            throw ValueError("No schedule named '" (IsObject(name) ? "{…}" : name) "'.")
        return spec
    }

    ; "Ready", "Running", "Waiting", "Paused", or "Problem" ("Waiting, Paused"
    ; while a paused schedule's run by hand is still going).
    static StatusText(spec) {
        busy := !spec.running ? "" : Schedules._pending.Has(spec) ? "Waiting" : "Running"
        if (busy = "" && spec.problems.Length)
            return "Problem"
        if Schedules.IsPaused(spec)
            return busy = "" ? "Paused" : busy ", Paused"
        return busy = "" ? "Ready" : busy
    }

    ; "cron 0 19 * * *; every 30m; on lock, unlock (after 5s)".
    static TriggerText(spec) {
        parts := []
        for expr in spec.crons
            parts.Push("cron " expr.text)
        if (spec.every)
            parts.Push("every " spec.everyText)
        if (spec.events.Count) {
            names := ""
            for event in Schedules.Events {
                if spec.events.Has(event)
                    names .= (names = "" ? "" : ", ") event
            }
            parts.Push("on " names (spec.delay ? " (after " Schedules.DurationText(spec.delay) ")" : ""))
        }
        return Schedules._Join(parts, "; ")
    }

    ; 1500 -> "1.5s", 90000 -> "1m 30s", 5400000 -> "1h 30m", 86405000 -> "1d 5s".
    static DurationText(ms) {
        if (ms < 60000)
            return (Mod(ms, 1000) ? Round(ms / 1000, 1) : ms // 1000) "s"
        sec := ms // 1000
        parts := []
        for unit in [[sec // 86400, "d"], [Mod(sec, 86400) // 3600, "h"], [Mod(sec, 3600) // 60, "m"], [Mod(sec, 60), "s"]] {
            if (unit[1])
                parts.Push(unit[1] unit[2])
        }
        return Schedules._Join(parts, " ")
    }

    ; One step for logs: "theme.set ["dark"]" or "wait 2s".
    static StepText(step) {
        if step.HasOwnProp("wait")
            return "wait " Schedules.DurationText(step.wait)
        return step.action (step.args.Length ? " " JSON.Stringify(step.args) : "")
    }

    ; What a step returned, worth logging: run.wait's exit code (what the
    ; program printed is logged separately; see captureOutput). Other results
    ; aren't kept, since they may be private.
    static ResultText(step, result) {
        if (step.action = "run.wait" && result is Integer)
            return " (exit code " result ")"
        return ""
    }

    ; The next `count` timed runs after `now`, soonest first: [{ at, trigger }]
    ; with at as YYYYMMDDHHMISS. Events aren't timed, so they aren't listed;
    ; every times count from its last firing (or from when schedules started).
    static Upcoming(spec, now := A_Now, count := 10) {
        items := []
        for expr in spec.crons {
            t := now
            loop count {
                t := expr.Next(t)
                if (t = "")
                    break
                items.Push({ at: t, trigger: "cron " expr.text })
            }
        }
        if (spec.every && spec.everyStart != "") {
            step := spec.every // 1000
            k := Max(0, DateDiff(now, spec.everyStart, "Seconds")) // step + 1
            loop count
                items.Push({ at: DateAdd(spec.everyStart, (k + A_Index - 1) * step, "Seconds"), trigger: "every " spec.everyText })
        }
        out := []
        for item in Schedules.SortByTime(items) {
            if (out.Length && out[out.Length].at = item.at) {
                out[out.Length] := { at: item.at, trigger: out[out.Length].trigger ", " item.trigger }
                continue
            }
            if (out.Length = count)
                break
            out.Push(item)
        }
        return out
    }

    ; A schedule's config as indented JSON, true and false shown as such.
    static ConfigText(raw, newline := "`n") => JSON.Stringify(Schedules._ForJson(raw, ""), { pretty: true, newline: newline })

    static BoolKeys := ["continueOnError", "catchUp", "captureOutput", "enabled", "allow.run", "allow.pause", "allow.cancel"]

    static _ForJson(value, path) {
        if (value is Map) {
            out := Map()
            for key, item in value
                out[key] := Schedules._ForJson(item, path = "" ? key : path "." key)
            return out
        }
        if (value is Array) {
            out := []
            for item in value
                out.Push(Schedules._ForJson(item, path "[]"))
            return out
        }
        if (value is Integer && (value = 0 || value = 1) && Schedules._Includes(Schedules.BoolKeys, path))
            return value ? JSON.True : JSON.False
        return value
    }

    ; A schedule's past runs, oldest first.
    static History(name) => Schedules.runs.Has(name) ? Schedules.runs[name] : []

    static _BeginRun(spec, trigger) {
        rec := { trigger: trigger, start: A_Now, end: "", result: "running", reason: "", count: 1, failures: 0, log: [] }
        spec.run := rec
        Schedules._Push(spec.name, rec)
        Schedules._Log(spec, "Started: " trigger ".")
        Schedules.SaveState()
    }

    ; What rec's current step is doing, with the time it started, or "".
    static LiveText(rec) => Schedules._live.Get(rec, "")

    ; Shows text for spec's current run until its next log line.
    static _SetLive(spec, text, time := "") {
        rec := spec.HasOwnProp("run") ? spec.run : ""
        if !IsObject(rec)
            return
        Schedules._live[rec] := (time = "" ? FormatTime(, "HH:mm:ss") : time) "  " text
        Schedules._Changed()
    }

    static _ClearLive(rec) {
        if Schedules._live.Has(rec)
            Schedules._live.Delete(rec)
    }

    ; Adds a line to the log of spec's current run; state, when given,
    ; becomes the run's result so far (running or waiting).
    static _Log(spec, text, state := "") {
        rec := spec.HasOwnProp("run") ? spec.run : ""
        if !IsObject(rec)
            return
        if (state != "")
            rec.result := state
        Schedules._ClearLive(rec)
        rec.log.Push(FormatTime(, "HH:mm:ss") "  " text)
        ; Keep the first line, which says what started the run.
        if (rec.log.Length > Schedules.LogLimit)
            rec.log.RemoveAt(2)
        Schedules._Changed()
    }

    ; Ends spec's current run: ok (becomes failed when a step failed), failed,
    ; or cancelled.
    static _EndRun(spec, result) {
        rec := spec.HasOwnProp("run") ? spec.run : ""
        if !IsObject(rec)
            return
        spec.run := ""
        Schedules._ClearLive(rec)
        if (result = "ok" && rec.failures)
            result := "failed"
        if (result = "failed")
            rec.failures := Max(rec.failures, 1)
        rec.result := result
        rec.end := A_Now
        if (result = "ok")
            rec.log.Push(FormatTime(, "HH:mm:ss") "  Finished.")
        else if (result = "failed")
            rec.log.Push(FormatTime(, "HH:mm:ss") "  Finished with " rec.failures " failed step" (rec.failures = 1 ? "" : "s") ".")
        Schedules.SaveState()
        Schedules._Changed()
    }

    ; Records a trigger that didn't run. Repeats of the same trigger and
    ; reason in a row share one record with a count, so a busy schedule
    ; doesn't flood the history.
    static _Skip(spec, trigger, why) {
        list := Schedules.History(spec.name)
        last := list.Length ? list[list.Length] : ""
        if (IsObject(last) && last.result = "skipped" && last.reason = why && last.trigger = trigger) {
            last.count++
            last.end := A_Now
        } else {
            Schedules._Push(spec.name, { trigger: trigger, start: A_Now, end: A_Now, result: "skipped", reason: why,
                count: 1, failures: 0, log: [FormatTime(, "HH:mm:ss") "  " why] })
        }
        Schedules.SaveState()
        Schedules._Changed()
    }

    static _Push(name, rec) {
        if !Schedules.runs.Has(name)
            Schedules.runs[name] := []
        list := Schedules.runs[name]
        list.Push(rec)
        ; Drop the oldest records, but never one still running or waiting.
        i := 1
        while (list.Length > Schedules.HistoryLimit && i <= list.Length) {
            if (list[i].result = "running" || list[i].result = "waiting")
                i++
            else
                list.RemoveAt(i)
        }
    }

    static _Changed() {
        if HasMethod(Schedules.OnChange)
            try Schedules.OnChange.Call()
    }

    ; Names of every configured schedule, running here or not.
    static _KnownNames() {
        names := Map()
        names.CaseSense := "Off"
        for spec in Schedules.specs
            names[spec.name] := true
        for item in Schedules.inactive
            names[item.name] := true
        return names
    }

    ; Writes history and paused schedules to StatePath, keeping what was
    ; saved for schedules this config doesn't have.
    static SaveState() {
        path := Schedules.StatePath
        if (path = "")
            return
        ; One save at a time: a timer or key interrupting a save mustn't
        ; interleave its own (same .tmp file, older snapshot written last).
        wasCritical := A_IsCritical
        Critical("On")
        known := Schedules._KnownNames()
        hist := Map()
        for name, list in Schedules.runs {
            if known.Has(name)
                hist[name] := list
        }
        paused := []
        for name in Schedules.paused {
            if known.Has(name)
                paused.Push(name)
        }
        for name in Schedules._otherPaused {
            if !known.Has(name)
                paused.Push(name)
        }
        for name, list in Schedules._otherRuns {
            if !known.Has(name)
                hist[name] := list
        }
        try {
            SplitPath(path, , &dir)
            if (dir != "" && !DirExist(dir))
                DirCreate(dir)
            f := FileOpen(path ".tmp", "w", "UTF-8-RAW")
            f.Write(JSON.Stringify(Map("paused", paused, "history", hist)))
            f.Close()
            FileMove(path ".tmp", path, true)
        } catch as e {
            StatusLog.Warn("schedules: couldn't save history: " e.Message)
        } finally {
            Critical(wasCritical ? wasCritical : "Off")
        }
    }

    ; Reads StatePath after the config is loaded. Runs that were still going
    ; when Hotkit stopped become "interrupted".
    static LoadState() {
        path := Schedules.StatePath
        if (path = "" || !FileExist(path))
            return
        ; A file another program holds for a moment (sync, antivirus) is
        ; retried; if it still can't be read, nothing is saved this run, so
        ; the good file isn't replaced with empty history.
        text := ""
        loop 3 {
            try {
                text := FileRead(path, "UTF-8")
                break
            } catch as e {
                if (A_Index = 3) {
                    StatusLog.Warn("schedules: couldn't read " path " (" e.Message "); history and pauses won't be saved until Hotkit reloads")
                    Schedules.StatePath := ""
                    return
                }
                Sleep(200)
            }
        }
        ; A file that isn't Hotkit's schedule state is left alone: nothing
        ; is saved this run.
        try {
            data := JSON.Parse(text)
        } catch {
            data := ""
        }
        if !(data is Map && data.Has("paused") && data.Has("history")) {
            StatusLog.Warn("schedules: " path " isn't Hotkit's schedule history; it is left alone and history won't be saved until it's moved")
            Schedules.StatePath := ""
            return
        }
        known := Schedules._KnownNames()
        paused := MapGet(data, "paused", [])
        if (paused is Array) {
            for name in paused {
                if IsObject(name)
                    continue
                if !known.Has(name) {
                    Schedules._otherPaused.Push(name)
                    continue
                }
                ; A schedule that is disabled or for another PC for now keeps
                ; its pause, so it doesn't run on its own when it comes back.
                spec := Schedules._Find(name)
                if (spec != "" ? spec.allow.pause : Schedules._InactiveAllowsPause(name))
                    Schedules.paused[spec != "" ? spec.name : name] := true
            }
        }
        hist := MapGet(data, "history", "")
        for name, list in (hist is Map ? hist : Map()) {
            if !(list is Array)
                continue
            if !known.Has(name) {
                Schedules._otherRuns[name] := list
                continue
            }
            records := []
            for item in list {
                rec := Schedules.RecordFrom(item)
                if IsObject(rec)
                    records.Push(rec)
            }
            while (records.Length > Schedules.HistoryLimit)
                records.RemoveAt(1)
            Schedules.runs[name] := records
        }
    }

    static _InactiveAllowsPause(name) {
        ; Any of them (several can share a name, each for its own PCs).
        for item in Schedules.inactive {
            if (item.name = name && item.raw is Map) {
                try {
                    if Schedules.ParseAllow(item.raw).pause
                        return true
                }
            }
        }
        return false
    }

    ; A saved run record (a Map), checked; "" when unusable.
    static RecordFrom(item) {
        if !(item is Map)
            return ""
        rec := { trigger: Schedules._Text(item, "trigger"), start: Schedules._Text(item, "start"),
            end: Schedules._Text(item, "end"), result: Schedules._Text(item, "result"),
            reason: Schedules._Text(item, "reason"), count: 1, failures: 0, log: [] }
        if !(RegExMatch(rec.start, "^\d{14}$") && IsTime(rec.start))
            return ""
        if !(rec.end = "" || RegExMatch(rec.end, "^\d{14}$") && IsTime(rec.end))
            rec.end := ""
        for key in ["count", "failures"] {
            value := MapGet(item, key, "")
            if (value is Integer && value >= 0)
                rec.%key% := value
        }
        lines := MapGet(item, "log", [])
        if (lines is Array) {
            for line in lines {
                if !IsObject(line)
                    rec.log.Push(String(line))
            }
        }
        if (rec.result = "running" || rec.result = "waiting") {
            rec.result := "interrupted"
            rec.log.Push("Hotkit stopped before this run finished.")
        }
        return rec
    }

    static _Text(item, key) {
        value := MapGet(item, key, "")
        return IsObject(value) ? "" : String(value)
    }

    static _Join(parts, sep) {
        out := ""
        for part in parts
            out .= (A_Index = 1 ? "" : sep) part
        return out
    }

    ; ---------------- Windows events                ------------------------------

    ; Session events are queued so a slow action can't make AutoHotkey drop
    ; the next message (one thread per message). Power broadcasts reach every
    ; Hotkit window; only the main one handles them.
    static _OnSession := (wParam, lParam, msg, hwnd) => (SetTimer(Schedules._Session.Bind(Schedules, wParam), -1), "")
    static _OnPower := (wParam, lParam, msg, hwnd) => hwnd = A_ScriptHwnd ? Schedules._Power(wParam) : ""
    ; Non-zero would cancel the exit.
    static _OnExit := (reason, code) => (Schedules._Exit(), 0)

    static _Session(code) {
        event := Schedules.SessionEvent(code)
        if (event != "")
            Schedules.Fire(event)
    }

    static _Power(code) {
        event := Schedules.PowerEvent(code)
        if (event = "power") {
            line := Schedules.ReadAcLine()
            event := Schedules.PowerSourceEvent(Schedules._acLine, line)
            Schedules._acLine := line
        }
        if (event = "")
            return
        if (event = "sleep") {
            ; Windows waits only briefly: run before returning.
            Schedules.Fire(event)
            return
        }
        SetTimer(Schedules._AfterPower.Bind(Schedules, event), -1)
    }

    static _AfterPower(event) {
        Schedules.Fire(event)
        if (event = "resume" && Schedules._lastTick != "")
            Schedules._TimerTick()
    }

    static _Exit() {
        if (!Schedules.Restarting)
            Schedules.Fire("exit")
    }

    ; 0 on battery, 1 on AC, 255 unknown.
    static ReadAcLine() {
        status := Buffer(12, 0)
        if !DllCall("GetSystemPowerStatus", "Ptr", status)
            return 255
        return NumGet(status, 0, "UChar")
    }

    static _TimerTick() {
        Schedules.Tick(A_Now)
        Schedules._ArmTick()
    }

    ; One-shot timer for just after the next minute starts.
    static _ArmTick() {
        ms := (60 - A_Sec) * 1000 - A_MSec + 100
        SetTimer(Schedules._tickFn, -Max(200, Min(ms, 60100)))
    }

    static _Uses(events) {
        for event in events {
            if Schedules._handlers.Has(event) || Schedules._firstHandlers.Has(event)
                return true
            for spec in Schedules.specs {
                if spec.events.Has(event)
                    return true
            }
        }
        return false
    }

    static _List(raw, key) {
        if !raw.Has(key)
            return []
        value := raw[key]
        if (value is Array) {
            if !value.Length
                throw ValueError("'" key "' is an empty list.")
            return value
        }
        return [value]
    }

    static _Includes(list, value) {
        for item in list {
            if (item = value)
                return true
        }
        return false
    }
}
