#Requires AutoHotkey v2.0

; Run history, pausing, cancelling, and "allow" (Schedules), and the text of
; the Schedules window (ScheduleManager).
class ScheduleHistory_Tests {
    static Calls := []
    static Errors := []
    static SavedOnError := ""

    static Setup() {
        StatusLog.Path := A_Temp "\hotkit-schedule-history-" A_TickCount ".log"
        Schedules.Reset([])
        Schedules.Machine := "TESTPC"
        Schedules.Runner := ""
        Schedules.StatePath := ""
        ScheduleHistory_Tests.Calls := []
        ScheduleHistory_Tests.Errors := []
        ScheduleHistory_Tests.SavedOnError := ActionRegistry.OnError
        ActionRegistry.OnError := (id, e) => ScheduleHistory_Tests.Errors.Push(id ": " e.Message)
        ActionRegistry.Register("test.one", (*) => ScheduleHistory_Tests.Calls.Push("one"))
        ActionRegistry.Register("test.boom", (*) => ScheduleHistory_Tests.Boom())
        ActionRegistry.Register("schedule.run", (name) => Schedules.RunNow(name))
    }

    static Teardown() {
        Schedules.Reset([])
        Schedules.Runner := ""
        Schedules.Delayer := (fn, ms) => SetTimer(fn, -ms)
        Schedules.Machine := A_ComputerName
        Schedules.StatePath := ""
        Schedules.HistoryLimit := 25
        ActionRegistry.OnError := ScheduleHistory_Tests.SavedOnError
        for id in ["test.one", "test.boom", "schedule.run"]
            ActionRegistry.Unregister(id)
        try FileDelete(StatusLog.Path)
        StatusLog.Path := ""
    }

    static Boom() {
        ScheduleHistory_Tests.Calls.Push("boom")
        throw Error("nope")
    }

    static Add(text, source := "test") => Schedules.Add(Config.FromText(text).data, source)

    static Last(name) {
        list := Schedules.History(name)
        return list.Length ? list[list.Length] : ""
    }

    static Test_AllowDefaultsToEverything() {
        s := ScheduleHistory_Tests.Add('{ "name": "a", "on": "lock", "action": "test.one" }')
        Assert.True(s.allow.run && s.allow.pause && s.allow.cancel)
        s := ScheduleHistory_Tests.Add('{ "name": "b", "on": "lock", "action": "test.one", "allow": { "Run": false } }')
        Assert.False(s.allow.run)
        Assert.True(s.allow.pause)
        Assert.True(s.allow.cancel)
    }

    static Test_AllowProblems() {
        ScheduleHistory_Tests.Add('{ "name": "a", "on": "lock", "action": "test.one", "allow": { "stop": false } }')
        ScheduleHistory_Tests.Add('{ "name": "b", "on": "lock", "action": "test.one", "allow": { "run": "no" } }')
        ScheduleHistory_Tests.Add('{ "name": "c", "on": "lock", "action": "test.one", "allow": false }')
        Assert.Equal(0, Schedules.specs.Length)
        Assert.Contains(Schedules.problems[1], "'allow' has unknown field 'stop'")
        Assert.Contains(Schedules.problems[2], "'allow.run' must be true or false")
        Assert.Contains(Schedules.problems[3], "'allow' must be an object")
    }

    static Test_RunNowNeedsAllowRunExceptFromASchedule() {
        ScheduleHistory_Tests.Add('{ "name": "locked", "on": "lock", "action": "test.one", "allow": { "run": false } }')
        ScheduleHistory_Tests.Add('{ "name": "parent", "on": "unlock", "action": "schedule.run", "args": ["locked"] }')
        Assert.Throws(() => Schedules.RunNow("locked"), "can't be run by hand")
        Assert.Equal([], ScheduleHistory_Tests.Calls)
        Schedules.RunNow("parent")
        Assert.Equal(["one"], ScheduleHistory_Tests.Calls, "a schedule.run step still runs it")
        Assert.Equal("schedule.run from parent", ScheduleHistory_Tests.Last("locked").trigger)
        Assert.Equal("manual", ScheduleHistory_Tests.Last("parent").trigger)
    }

    static Test_PausedSkipsOnlyAutomaticTriggers() {
        ScheduleHistory_Tests.Add('{ "name": "p", "on": "lock", "action": "test.one" }')
        Schedules.SetPaused("P", true)
        Assert.True(Schedules.paused.Has("p"))
        Schedules.Fire("lock")
        Assert.Equal([], ScheduleHistory_Tests.Calls, "paused: the event is skipped")
        Assert.Equal(0, Schedules.History("p").Length, "a paused skip isn't recorded")
        Schedules.RunNow("p")
        Assert.Equal(["one"], ScheduleHistory_Tests.Calls, "run by hand while paused")
        Schedules.SetPaused("p", false)
        Schedules.Fire("lock")
        Assert.Equal(["one", "one"], ScheduleHistory_Tests.Calls)
    }

    static Test_PauseNeedsAllowPause() {
        ScheduleHistory_Tests.Add('{ "name": "p", "on": "lock", "action": "test.one", "allow": { "pause": false } }')
        Assert.Throws(() => Schedules.SetPaused("p"), "can't be paused")
        Assert.Throws(() => Schedules.SetPaused("missing"), "No schedule named 'missing'")
        Assert.Equal(0, Schedules.paused.Count)
    }

    static Test_PausedDoesNotQueueDelayedRuns() {
        queued := []
        Schedules.Delayer := (fn, ms) => queued.Push(fn)
        ScheduleHistory_Tests.Add('{ "name": "d", "on": "unlock", "delay": "1m", "action": "test.one" }')
        Schedules.SetPaused("d")
        Schedules.Fire("unlock")
        Assert.Equal(0, queued.Length, "nothing queued while paused")
        Schedules.SetPaused("d", false)
        Schedules.Fire("unlock")
        Assert.Equal(1, queued.Length)
        Schedules.SetPaused("d")
        queued[1].Call()
        Assert.Equal([], ScheduleHistory_Tests.Calls, "paused before the delay ended")
    }

    static Test_ByHandRunDuringAStepStillNeedsAllowRun() {
        ; A key pressed while another schedule's step is running runs on a
        ; new thread; it must not count as that schedule's step.
        ScheduleHistory_Tests.Add('{ "name": "locked", "on": "lock", "action": "test.one", "allow": { "run": false } }')
        ActionRegistry.Register("test.press", (*) => ScheduleHistory_Tests.Calls.Push(
            Schedules_TryRun("locked")))
        ScheduleHistory_Tests.Add('{ "name": "outer", "on": "unlock", "action": "test.press" }')
        Schedules.Fire("unlock")
        ActionRegistry.Unregister("test.press")
        Assert.Equal(["refused"], ScheduleHistory_Tests.Calls)
    }

    static Test_UnknownActionShowsAsProblem() {
        s := ScheduleHistory_Tests.Add('{ "name": "x", "on": "lock", "action": "no.such" }')
        Schedules.Validate()
        Assert.Equal(1, Schedules.specs.Length)
        Assert.Equal("Problem", Schedules.StatusText(s))
        Assert.Contains(ScheduleManager.DetailsText(s, "20261214153000"), "Problem:          Unknown action 'no.such'.")
    }

    static Test_ResumeSkipsCronTimesMissedWhilePaused() {
        s := ScheduleHistory_Tests.Add('{ "name": "c", "cron": "0 7 * * *", "catchUp": true, "action": "test.one" }')
        s.next := [s.crons[1].Next("20261127060000")]
        Schedules.SetPaused("c")
        Schedules.SetPaused("c", false)
        Assert.True(s.next[1] > "20261127070000", "cursor moved past the paused time")
    }

    static Test_TogglePaused() {
        s := ScheduleHistory_Tests.Add('{ "name": "p", "every": "1h", "action": "test.one" }')
        Schedules.TogglePaused("p")
        Assert.True(Schedules.IsPaused(s))
        Assert.Equal("Paused", Schedules.StatusText(s))
        Schedules.TogglePaused("p")
        Assert.False(Schedules.IsPaused(s))
        Assert.Equal("Ready", Schedules.StatusText(s))
    }

    static Test_HistoryRecordsStepsAndResult() {
        ScheduleHistory_Tests.Add('{ "name": "h", "on": "lock", "continueOnError": true, "actions": ["test.one", "test.boom", { "action": "test.one" }] }')
        Schedules.Fire("lock")
        rec := ScheduleHistory_Tests.Last("h")
        Assert.Equal("lock", rec.trigger)
        Assert.Equal("failed", rec.result)
        Assert.Equal(1, rec.failures)
        Assert.True(RegExMatch(rec.end, "^\d{14}$"), "ended")
        text := ScheduleManager._Lines(rec.log)
        Assert.Contains(text, "Started: lock.")
        Assert.Contains(text, "OK: test.one")
        Assert.Contains(text, "Failed: test.boom (Error; details in the status log).")
        Assert.False(InStr(text, "nope"), "the message can quote arguments")
        Assert.Contains(text, "Finished with 1 failed step.")
        Assert.Equal(["test.boom: nope"], ScheduleHistory_Tests.Errors, "still reported like a hotkey's")
    }

    static Test_HistoryRecordsSuccessAndStoppedSteps() {
        ScheduleHistory_Tests.Add('{ "name": "ok", "on": "lock", "action": "test.one" }')
        ScheduleHistory_Tests.Add('{ "name": "stop", "on": "lock", "actions": ["test.boom", "test.one"] }')
        Schedules.Fire("lock")
        Assert.Equal("ok", ScheduleHistory_Tests.Last("ok").result)
        Assert.Contains(ScheduleManager._Lines(ScheduleHistory_Tests.Last("ok").log), "Finished.")
        stopped := ScheduleHistory_Tests.Last("stop")
        Assert.Equal("failed", stopped.result)
        Assert.Contains(ScheduleManager._Lines(stopped.log), "Skipped the remaining steps.")
    }

    static Test_WaitingRunAndRepeatedSkips() {
        pending := []
        Schedules.Delayer := (fn, ms) => pending.Push(fn)
        s := ScheduleHistory_Tests.Add('{ "name": "w", "on": "lock", "actions": ["test.one", { "wait": "2m" }, "test.one"] }')
        Schedules.Fire("lock")
        Assert.Equal("waiting", ScheduleHistory_Tests.Last("w").result)
        Assert.Equal("Waiting", Schedules.StatusText(s))
        Assert.True(Schedules.IsWaiting(s))
        Schedules.Fire("lock")
        Schedules.Fire("lock")
        list := Schedules.History("w")
        Assert.Equal(2, list.Length, "repeated skips share one record")
        Assert.Equal("skipped", list[2].result)
        Assert.Equal(2, list[2].count)
        Schedules.Fire("unlock")
        Assert.Equal(2, list.Length, "unlock isn't one of its triggers")
        Schedules.RunNow("w")
        Assert.Equal(3, list.Length, "a different trigger gets its own record")
        Assert.Equal("manual", list[3].trigger)
        pending[1].Call()
        Assert.Equal("ok", list[1].result)
        Assert.Contains(ScheduleManager._Lines(list[1].log), "Waiting 2m.")
        Assert.Equal("Ready", Schedules.StatusText(s))
    }

    static Test_CancelStopsAWaitingRun() {
        pending := []
        Schedules.Delayer := (fn, ms) => pending.Push(fn)
        s := ScheduleHistory_Tests.Add('{ "name": "w", "on": "lock", "actions": ["test.one", { "wait": "2m" }, "test.one"] }')
        Assert.Throws(() => Schedules.Cancel("w"), "isn't waiting")
        Schedules.Fire("lock")
        Schedules.Cancel("w")
        Assert.False(s.running)
        Assert.Equal("cancelled", ScheduleHistory_Tests.Last("w").result)
        pending[1].Call()
        Assert.Equal(["one"], ScheduleHistory_Tests.Calls, "the rest doesn't run")
    }

    static Test_CancelledWaitDoesNotResumeALaterRun() {
        pending := []
        Schedules.Delayer := (fn, ms) => pending.Push(fn)
        ScheduleHistory_Tests.Add('{ "name": "w", "on": "lock", "actions": [{ "wait": "2m" }, "test.one"] }')
        Schedules.Fire("lock")
        Schedules.Cancel("w")
        Schedules.Fire("lock")
        pending[1].Call()
        Assert.Equal([], ScheduleHistory_Tests.Calls, "the old wait's timer does nothing")
        Assert.Equal("waiting", ScheduleHistory_Tests.Last("w").result)
        pending[2].Call()
        Assert.Equal(["one"], ScheduleHistory_Tests.Calls)
    }

    static Test_CancelNeedsAllowCancel() {
        Schedules.Delayer := (fn, ms) => 0
        s := ScheduleHistory_Tests.Add('{ "name": "w", "on": "lock", "actions": [{ "wait": "1m" }, "test.one"], "allow": { "cancel": false } }')
        Schedules.Fire("lock")
        Assert.Throws(() => Schedules.Cancel("w"), "can't be cancelled")
        Assert.True(s.running)
    }

    static Test_StopEndsWaitingRunsAsCancelled() {
        Schedules.Delayer := (fn, ms) => 0
        ScheduleHistory_Tests.Add('{ "name": "w", "on": "lock", "actions": ["test.one", { "wait": "1m" }, "test.one"] }')
        Schedules.Fire("lock")
        Schedules.Stop()
        rec := ScheduleHistory_Tests.Last("w")
        Assert.Equal("cancelled", rec.result)
        Assert.Contains(ScheduleManager._Lines(rec.log), "Hotkit reloaded or exited")
    }

    static Test_HistoryKeepsARunningRecord() {
        Schedules.HistoryLimit := 3
        Schedules.Delayer := (fn, ms) => 0
        s := ScheduleHistory_Tests.Add('{ "name": "w", "on": ["lock", "unlock", "idle"], "actions": [{ "wait": "1m" }, "test.one"] }')
        Schedules.Fire("lock")
        rec := s.run
        for trigger in ["unlock", "lock", "unlock", "lock"]
            Schedules.Fire(trigger)
        list := Schedules.History("w")
        Assert.Equal(3, list.Length)
        Assert.True(list[1] = rec, "the waiting run stays")
    }

    static Test_DescriptionMustBeAString() {
        ScheduleHistory_Tests.Add('{ "name": "d", "on": "lock", "action": "test.one", "description": ["x"] }')
        Assert.Equal(0, Schedules.specs.Length)
        Assert.Contains(Schedules.problems[1], "'description' must be a string")
    }

    static Test_PauseKeptWhileInactive() {
        path := A_Temp "\hotkit-schedules-state-" A_TickCount ".json"
        try {
            Schedules.StatePath := path
            ScheduleHistory_Tests.Add('{ "name": "p", "on": "lock", "action": "test.one" }')
            Schedules.SetPaused("p")
            ; Disabled for a while: the pause is kept through a load and save.
            Schedules.Reset([])
            ScheduleHistory_Tests.Add('{ "name": "p", "on": "lock", "action": "test.one", "enabled": false }')
            Schedules.LoadState()
            Schedules.SaveState()
            Schedules.Reset([])
            s := ScheduleHistory_Tests.Add('{ "name": "p", "on": "lock", "action": "test.one" }')
            Schedules.LoadState()
            Assert.True(Schedules.IsPaused(s))
        } finally {
            Schedules.StatePath := ""
            try FileDelete(path)
        }
    }

    static Test_HistoryKeepsTheNewestRuns() {
        Schedules.HistoryLimit := 3
        ScheduleHistory_Tests.Add('{ "name": "n", "on": "lock", "action": "test.one" }')
        loop 5
            Schedules.Fire("lock")
        Assert.Equal(3, Schedules.History("n").Length)
    }

    static Test_MissedCronTimeIsRecorded() {
        s := ScheduleHistory_Tests.Add('{ "name": "m", "cron": "0 7 * * *", "action": "test.one" }')
        s.next := [s.crons[1].Next("20261127060000")]
        Schedules.Tick("20261127060000")
        Schedules.Tick("20261127200000")
        rec := ScheduleHistory_Tests.Last("m")
        Assert.Equal("skipped", rec.result)
        Assert.Contains(rec.reason, "Missed 2026-11-27 07:00")
    }

    static Test_RunnerRunsAreRecorded() {
        Schedules.Runner := (spec, trigger) => 2
        ScheduleHistory_Tests.Add('{ "name": "r", "on": "lock", "action": "test.one" }')
        Schedules.Fire("lock")
        Assert.Equal("failed", ScheduleHistory_Tests.Last("r").result)
        Schedules.Runner := (spec, trigger) => 0
        Schedules.Fire("lock")
        Assert.Equal("ok", ScheduleHistory_Tests.Last("r").result)
    }

    static Test_HistoryLeavesOutArguments() {
        ScheduleHistory_Tests.Add('{ "name": "a", "on": "lock", "action": "test.one", "args": ["secret text"] }')
        Schedules.Fire("lock")
        text := ScheduleManager._Lines(ScheduleHistory_Tests.Last("a").log)
        Assert.Contains(text, "OK: test.one")
        Assert.False(InStr(text, "secret"), "arguments aren't logged")
    }

    static Test_PausedCronTimeIsDroppedInTheTick() {
        ActionRegistry.Register("test.resume", (*) => Schedules.SetPaused("b", false))
        a := ScheduleHistory_Tests.Add('{ "name": "a", "cron": "0 7 * * *", "action": "test.resume" }')
        b := ScheduleHistory_Tests.Add('{ "name": "b", "cron": "0 7 * * *", "action": "test.one" }')
        for spec in [a, b]
            spec.next := [spec.crons[1].Next("20261127065900")]
        Schedules.SetPaused("b")
        Schedules.Tick("20261127070000")
        ActionRegistry.Unregister("test.resume")
        Assert.False(Schedules.IsPaused(b), "resumed by a")
        Assert.Equal([], ScheduleHistory_Tests.Calls, "b's 07:00 came while it was paused")
    }

    static Test_NonObjectEntryIsListed() {
        Schedules.Add("invalid", "schedules[1]")
        Assert.Equal(1, Schedules.inactive.Length)
        Assert.Equal("schedules[1]", Schedules.inactive[1].name)
        Assert.Contains(ScheduleManager.InactiveDetailsText(Schedules.inactive[1]), '"invalid"')
    }

    static Test_InactiveSchedulesAreListed() {
        ScheduleHistory_Tests.Add('{ "name": "off", "on": "lock", "action": "test.one", "enabled": false }')
        ScheduleHistory_Tests.Add('{ "name": "elsewhere", "on": "lock", "action": "test.one", "machines": ["OTHERPC"] }')
        ScheduleHistory_Tests.Add('{ "name": "bad", "on": "boot", "action": "test.one" }')
        ScheduleHistory_Tests.Add('{ "on": "lock", "action": "test.one", "enabled": false }', "schedules[4]")
        Assert.Equal(4, Schedules.inactive.Length)
        Assert.Equal("Disabled", Schedules.inactive[1].reason)
        Assert.Equal("Not used on this PC", Schedules.inactive[2].reason)
        Assert.Contains(Schedules.inactive[3].reason, "Problem: unknown event 'boot'")
        Assert.Equal("schedules[4]", Schedules.inactive[4].name)
    }

    static Test_ValidateListsDroppedSchedules() {
        ScheduleHistory_Tests.Add('{ "name": "a", "on": "lock", "action": "schedule.run", "args": ["b"] }')
        ScheduleHistory_Tests.Add('{ "name": "b", "on": "lock", "action": "schedule.run", "args": ["a"] }')
        Schedules.Validate()
        Assert.Equal(2, Schedules.inactive.Length)
        Assert.Contains(Schedules.inactive[1].reason, "loop back")
    }

    static Test_SavesAndLoadsHistoryAndPaused() {
        path := A_Temp "\hotkit-schedules-state-" A_TickCount ".json"
        try {
            Schedules.StatePath := path
            Schedules.Delayer := (fn, ms) => 0
            ScheduleHistory_Tests.Add('{ "name": "a", "on": "lock", "action": "test.one" }')
            ScheduleHistory_Tests.Add('{ "name": "w", "on": "unlock", "actions": [{ "wait": "1m" }, "test.one"] }')
            ScheduleHistory_Tests.Add('{ "name": "gone", "on": "lock", "action": "test.one" }')
            Schedules.Fire("lock")
            Schedules.Fire("unlock")
            Schedules.SetPaused("a")
            Assert.True(FileExist(path) != "", "saved")
            ; As if Hotkit restarted with "gone" removed from the config.
            Schedules._pending := Map()
            Schedules.Reset([])
            ScheduleHistory_Tests.Add('{ "name": "a", "on": "lock", "action": "test.one" }')
            ScheduleHistory_Tests.Add('{ "name": "w", "on": "unlock", "actions": [{ "wait": "1m" }, "test.one"] }')
            Schedules.LoadState()
            Assert.True(Schedules.paused.Has("a"))
            Assert.Equal("ok", ScheduleHistory_Tests.Last("a").result)
            Assert.Equal("interrupted", ScheduleHistory_Tests.Last("w").result)
            restored := ScheduleManager._Lines(ScheduleHistory_Tests.Last("w").log)
            Assert.Contains(restored, "Waiting 1m.")
            Assert.Contains(restored, "Hotkit stopped")
            Assert.False(Schedules.runs.Has("gone"), "not shown")
            Schedules.SaveState()
            Assert.True(InStr(FileRead(path, "UTF-8"), '"gone"'), "kept on disk for when it comes back")
        } finally {
            Schedules.StatePath := ""
            try FileDelete(path)
        }
    }

    static Test_LoadIgnoresPauseWhenNoLongerAllowed() {
        path := A_Temp "\hotkit-schedules-state-" A_TickCount ".json"
        try {
            FileAppend('{"paused": ["a", 5], "history": {"a": [{"start": "bad"}, 7]}}', path, "UTF-8")
            Schedules.StatePath := path
            ScheduleHistory_Tests.Add('{ "name": "a", "on": "lock", "action": "test.one", "allow": { "pause": false } }')
            Schedules.LoadState()
            Assert.Equal(0, Schedules.paused.Count)
            Assert.Equal(0, Schedules.History("a").Length, "unusable records are dropped")
        } finally {
            Schedules.StatePath := ""
            try FileDelete(path)
        }
    }

    static Test_ForeignFileIsLeftAlone() {
        path := A_Temp "\hotkit-schedules-state-" A_TickCount ".json"
        try {
            FileAppend('{"something": "else"}', path, "UTF-8")
            Schedules.StatePath := path
            ScheduleHistory_Tests.Add('{ "name": "a", "on": "lock", "action": "test.one" }')
            Schedules.LoadState()
            Assert.Equal("", Schedules.StatePath, "saving turned off")
            Schedules.Fire("lock")
            Assert.Contains(FileRead(path, "UTF-8"), '"something"')
        } finally {
            Schedules.StatePath := ""
            try FileDelete(path)
        }
    }

    static Test_RecordFromChecksFields() {
        Assert.Equal("", Schedules.RecordFrom("x"))
        Assert.Equal("", Schedules.RecordFrom(Map("start", "2026")))
        Assert.Equal("", Schedules.RecordFrom(Map("start", "20261340000000")), "not a real date")
        Assert.Equal("", Schedules.RecordFrom(Map("start", "20261214070000", "end", "20261299000000")).end)
        rec := Schedules.RecordFrom(Map("start", "20261214070000", "end", "nope", "result", "ok", "count", -1,
            "failures", 2, "log", ["a", Map()]))
        Assert.Equal("", rec.end)
        Assert.Equal(1, rec.count)
        Assert.Equal(2, rec.failures)
        Assert.Equal(["a"], rec.log)
    }

    static Test_UpcomingMergesCronAndEvery() {
        s := ScheduleHistory_Tests.Add('{ "name": "u", "cron": "0 7 * * *", "every": "30m", "action": "test.one" }')
        s.everyStart := "20261214060000"
        items := Schedules.Upcoming(s, "20261214064500", 3)
        Assert.Equal(3, items.Length)
        Assert.Equal("20261214070000", items[1].at)
        Assert.Equal("cron 0 7 * * *, every 30m", items[1].trigger)
        Assert.Equal("20261214073000", items[2].at)
        Assert.Equal("20261214080000", items[3].at)
    }

    static Test_EveryCountsFromItsLastFiring() {
        s := ScheduleHistory_Tests.Add('{ "name": "e", "every": "10m", "action": "test.one" }')
        s.everyStart := "20261214060000"
        Schedules._RunLater(s, "every", 0)
        Assert.True(s.everyStart > "20261214060000", "moved to this firing")
        Assert.Equal(["one"], ScheduleHistory_Tests.Calls)
    }

    static Test_UpcomingCronOnlyAndEventsOnly() {
        s := ScheduleHistory_Tests.Add('{ "name": "c", "cron": "30 7 * * mon-fri", "action": "test.one" }')
        items := Schedules.Upcoming(s, "20261218080000", 2)
        Assert.Equal(["20261221073000", "20261222073000"], [items[1].at, items[2].at])
        e := ScheduleHistory_Tests.Add('{ "name": "e", "on": "lock", "action": "test.one" }')
        Assert.Equal(0, Schedules.Upcoming(e, "20261218080000").Length)
        ev := ScheduleHistory_Tests.Add('{ "name": "ev", "every": "1h", "action": "test.one" }')
        Assert.Equal(0, Schedules.Upcoming(ev, "20261218080000").Length, "not started yet")
    }

    static Test_TriggerAndDurationText() {
        s := ScheduleHistory_Tests.Add('{ "name": "t", "cron": ["0 7 * * *", "@hourly"], "every": "1h30m", "on": ["unlock", "lock"], "delay": "5s", "action": "test.one" }')
        Assert.Equal("cron 0 7 * * *; cron @hourly; every 1h30m; on lock, unlock (after 5s)", Schedules.TriggerText(s))
        Assert.Equal("1.5s", Schedules.DurationText(1500))
        Assert.Equal("59s", Schedules.DurationText(59000))
        Assert.Equal("1m 30s", Schedules.DurationText(90000))
        Assert.Equal("1h 30m", Schedules.DurationText(5400000))
        Assert.Equal("1d 5s", Schedules.DurationText(86405000))
    }

    static Test_StepAndResultText() {
        Assert.Equal('theme.set ["dark"]', Schedules.StepText({ action: "theme.set", args: ["dark"] }))
        Assert.Equal("app.exit", Schedules.StepText({ action: "app.exit", args: [] }))
        Assert.Equal("wait 2s", Schedules.StepText({ wait: 2000 }))
        Assert.Equal(" (exit code 0)", Schedules.ResultText({ action: "run.wait" }, 0))
        Assert.Equal("", Schedules.ResultText({ action: "x" }, 1))
        Assert.Equal("", Schedules.ResultText({ action: "x" }, "private output"), "other results aren't kept")
    }

    ; Registers a fake run.wait whose capture returns r, and runs one step of
    ; it. printed, when given, is reported as output so far first; the live
    ; text then goes in calls.
    static RunCaptured(r, extra := "", printed := "") {
        calls := []
        info := ActionRegistry.Register("run.wait", (args*) => (calls.Push("plain"), 0))
        info.capture := Capture
        s := ScheduleHistory_Tests.Add('{ "name": "p", "on": "lock", "action": "run.wait", "args": ["tool"]' extra ' }')
        Schedules.Run(s, "manual", false)
        ActionRegistry.Unregister("run.wait")
        return calls

        Capture(onOutput, command) {
            calls.Push("capture " command)
            if IsObject(printed) {
                calls.Push(SubStr(Schedules.LiveText(s.run), 11))
                onOutput(printed)
                calls.Push(SubStr(Schedules.LiveText(s.run), 11))
            }
            return r
        }
    }

    static LogText(name) {
        out := ""
        for line in ScheduleHistory_Tests.Last(name).log
            out .= SubStr(line, 11) "`n"
        return out
    }

    static Test_ProgramOutputIsLogged() {
        calls := ScheduleHistory_Tests.RunCaptured({ exitCode: 0, output: "one`ntwo", captured: true, cut: false })
        Assert.Equal(["capture tool"], calls)
        Assert.Equal("Started: manual.`nOutput:`n    one`n    two`nOK: run.wait (exit code 0)`nFinished.`n",
            ScheduleHistory_Tests.LogText("p"))
    }

    static Test_OutputOfAFailedProgramIsLogged() {
        ScheduleHistory_Tests.RunCaptured({ exitCode: 2, output: "bad", captured: true, cut: false })
        Assert.Contains(ScheduleHistory_Tests.LogText("p"), "Output:`n    bad`nFailed: run.wait")
        Assert.Equal("failed", ScheduleHistory_Tests.Last("p").result)
        Assert.Equal(["run.wait: the command exited with code 2."], ScheduleHistory_Tests.Errors)
    }

    static Test_LiveTextShowsOutputSoFar() {
        changes := []
        Schedules.OnChange := () => changes.Push(1)
        calls := ScheduleHistory_Tests.RunCaptured({ exitCode: 0, output: "one`ntwo", captured: true, cut: false }, "",
            { output: "one", cut: false, ended: false })
        Schedules.OnChange := ""
        Assert.Equal(["capture tool", "Running: run.wait", "Running: run.wait`nOutput:`n    one"], calls)
        Assert.True(changes.Length >= 6, "each change is announced")
        Assert.Equal("", Schedules.LiveText(ScheduleHistory_Tests.Last("p")), "nothing is left once the run ends")
        Assert.Equal(0, Schedules._live.Count)
        Assert.False(InStr(ScheduleHistory_Tests.LogText("p"), "Running"), "live text isn't kept in the log")
    }

    static Test_LiveOutputText() {
        step := { action: "run.wait" }
        Assert.Equal("Running: run.wait", Schedules.LiveOutputText(step, { output: "", cut: false, ended: false }))
        Assert.Equal("Running: run.wait`nOutput (only the end is kept):`n    x",
            Schedules.LiveOutputText(step, { output: "x", cut: true, ended: false }))
        Assert.Contains(Schedules.LiveOutputText(step, { output: "", cut: false, ended: true }), "Ended: run.wait.")
    }

    static Test_CaptureOutputCanBeTurnedOff() {
        calls := ScheduleHistory_Tests.RunCaptured({ exitCode: 0, output: "secret", captured: true, cut: false },
            ', "captureOutput": false')
        Assert.Equal(["plain"], calls)
        Assert.Equal("Started: manual.`nOK: run.wait (exit code 0)`nFinished.`n", ScheduleHistory_Tests.LogText("p"))
        ScheduleHistory_Tests.Add('{ "name": "q", "on": "lock", "action": "test.one", "captureOutput": "no" }')
        Assert.Contains(Schedules.problems[1], "'captureOutput' must be true or false")
    }

    static Test_OutputText() {
        Assert.Equal("No output.", Schedules.OutputText({ output: "", captured: true, cut: false }))
        Assert.Contains(Schedules.OutputText({ output: "", captured: false, cut: false }), "not captured")
        Assert.Equal("Output (only the end is kept):`n    x", Schedules.OutputText({ output: "x", captured: true, cut: true }))
    }

    static Test_ProgramOutputSurvivesAReload() {
        Schedules.StatePath := A_Temp "\hotkit-output-state-" A_TickCount ".json"
        ScheduleHistory_Tests.RunCaptured({ exitCode: 0, output: 'C:\a "b"`tc', captured: true, cut: false })
        before := ScheduleHistory_Tests.LogText("p")
        Schedules.runs.Clear()
        Schedules.LoadState()
        FileDelete(Schedules.StatePath)
        Assert.Contains(before, 'C:\a "b"`tc')
        Assert.Equal(before, ScheduleHistory_Tests.LogText("p"))
    }

    static Test_ConfigTextShowsBooleans() {
        s := ScheduleHistory_Tests.Add('{ "name": "b", "cron": "0 7 * * *", "catchUp": true, "action": "test.one", "allow": { "run": false } }')
        text := Schedules.ConfigText(s.raw)
        Assert.Contains(text, '"catchUp": true')
        Assert.Contains(text, '"run": false')
        Assert.Contains(text, '"cron": "0 7 * * *"')
    }
}

class ScheduleManager_Tests {
    static Setup() {
        ScheduleHistory_Tests.Setup()
    }

    static Teardown() {
        ScheduleHistory_Tests.Teardown()
    }

    static Test_WhenText() {
        now := "20261214153000"
        Assert.Equal("Today 19:00", ScheduleManager.WhenText("20261214190000", now))
        Assert.Equal("Tomorrow 07:00", ScheduleManager.WhenText("20261215070000", now))
        Assert.Equal("Yesterday 22:15", ScheduleManager.WhenText("20261213221500", now))
        Assert.Equal("Fri, Dec 18 07:00", ScheduleManager.WhenText("20261218070000", now))
        Assert.Equal("Fri, Jan 1 2027 07:00", ScheduleManager.WhenText("20270101070000", now))
        Assert.Equal("", ScheduleManager.WhenText("", now))
        Assert.Equal("Today 19:00:05", ScheduleManager.WhenText("20261214190005", now))
        Assert.Equal("Today 19:00:00", ScheduleManager.WhenText("20261214190000", now, true))
    }

    static Test_InText() {
        now := "20261214153000"
        Assert.Equal("now", ScheduleManager.InText("20261214153030", now))
        Assert.Equal("in 5m", ScheduleManager.InText("20261214153500", now))
        Assert.Equal("in 1h", ScheduleManager.InText("20261214163000", now))
        Assert.Equal("in 3h 30m", ScheduleManager.InText("20261214190000", now))
        Assert.Equal("in 2d 1h", ScheduleManager.InText("20261216163000", now))
    }

    static Test_ResultLabelAndDuration() {
        rec := { result: "skipped", count: 3, start: "20261214070000", end: "20261214070500" }
        Assert.Equal("Skipped (3×)", ScheduleManager.ResultLabel(rec))
        Assert.Equal("", ScheduleManager.RunDuration(rec), "skips have no duration")
        rec := { result: "ok", count: 1, start: "20261214070000", end: "20261214070130" }
        Assert.Equal("OK", ScheduleManager.ResultLabel(rec))
        Assert.Equal("1m 30s", ScheduleManager.RunDuration(rec))
        Assert.Equal("Interrupted", ScheduleManager.ResultLabel({ result: "interrupted", count: 1 }))
        running := { result: "running", start: "20261214070000", end: "" }
        Assert.Equal("", ScheduleManager.RunDuration(running))
        Assert.Equal("12s", ScheduleManager.RunDuration(running, "20261214070012"), "a running one counts up")
        Assert.Equal("1m 30s", ScheduleManager.RunDuration(rec, "20261214080000"), "an ended one doesn't")
        Assert.Equal("", ScheduleManager.RunDuration({ result: "interrupted", start: "20261214070000", end: "" }, "20261214080000"))
    }

    static Test_RunRowFollowsNewRuns() {
        a := { result: "ok" }, b := { result: "ok" }, c := { result: "running" }, skip := { result: "skipped" }
        Assert.Equal(0, ScheduleManager.RunRow([], "", ""))
        Assert.Equal(1, ScheduleManager.RunRow([b, a], "", ""), "the newest one at first")
        Assert.Equal(2, ScheduleManager.RunRow([skip, c, a], "", ""), "or the one that is running")
        Assert.Equal(1, ScheduleManager.RunRow([c, b, a], b, b), "a new run takes over from the newest")
        Assert.Equal(3, ScheduleManager.RunRow([c, b, a], a, b), "but not from an older one that was picked")
        Assert.Equal(2, ScheduleManager.RunRow([skip, c, b], c, c), "a skip doesn't take over")
        Assert.Equal(1, ScheduleManager.RunRow([c, skip, b], skip, b), "a new run takes over from a skip")
        Assert.Equal(1, ScheduleManager.RunRow([skip, b], skip, b), "a skip that was picked stays")
        Assert.Equal(1, ScheduleManager.RunRow([c, skip], skip, ""), "the first run takes over from a skip")
        Assert.Equal(1, ScheduleManager.RunRow([c, b], a, a), "a run that is gone gives way to the newest")
        Assert.True(ScheduleManager.NewestRun([skip, b, a]) = b)
        Assert.Equal("", ScheduleManager.NewestRun([skip]))
    }

    static Test_LastRunAndAllowText() {
        now := "20261214153000"
        Assert.Equal("", ScheduleManager.LastRunText([], now))
        Assert.Equal("Today 07:00 · Failed", ScheduleManager.LastRunText(
            [{ result: "ok", count: 1, start: "20261213070000" }, { result: "failed", count: 1, start: "20261214070000" }], now))
        Assert.Equal("Run, Pause, Cancel", ScheduleManager.AllowText({ run: true, pause: true, cancel: true }))
        Assert.Equal("Pause", ScheduleManager.AllowText({ run: false, pause: true, cancel: false }))
        Assert.Equal("View Only", ScheduleManager.AllowText({ run: false, pause: false, cancel: false }))
    }

    static Test_EntriesListRunningThenInactive() {
        ScheduleHistory_Tests.Add('{ "name": "off", "on": "lock", "action": "test.one", "enabled": false }')
        ScheduleHistory_Tests.Add('{ "name": "on", "on": "lock", "action": "test.one" }')
        ScheduleHistory_Tests.Add('{ "name": "on", "on": "lock", "action": "test.one", "machines": "OTHERPC" }', "schedules[3]")
        entries := ScheduleManager.Entries(Schedules.specs, Schedules.inactive)
        Assert.Equal(["on", "off", "on"], [entries[1].name, entries[2].name, entries[3].name])
        Assert.NotEqual(entries[1].key, entries[3].key, "a same-named inactive row is told apart")
        Assert.True(entries[2].runs)
        Assert.False(entries[3].runs, "its history belongs to the running schedule")
        Assert.Equal("Disabled", ScheduleManager.InactiveStatus(entries[2].inactive))
        Assert.Equal("Other PC", ScheduleManager.InactiveStatus({ reason: "Not used on this PC" }))
        Assert.Equal("Problem", ScheduleManager.InactiveStatus({ reason: "Problem: x" }))
    }

    static Test_DetailsText() {
        s := ScheduleHistory_Tests.Add('{ "name": "evening", "description": "Dark at night", "cron": "0 19 * * *", "on": "unlock", "actions": ["test.one", { "wait": "2s" }], "allow": { "cancel": false } }')
        Schedules.SetPaused("evening")
        text := ScheduleManager.DetailsText(s, "20261214153000")
        for part in ["Name:             evening", "Description:      Dark at night", "Status:           Paused",
                "When:             cron 0 19 * * *; on unlock", "By Hand:          Run, Pause", "  1. test.one", "  2. wait 2s",
                "Today 19:00", "in 3h 30m", "Also on: unlock", "Paused: these are skipped", "Configuration", '"description": "Dark at night"']
            Assert.Contains(text, part)
    }

    static Test_DetailsTextForEventsOnly() {
        s := ScheduleHistory_Tests.Add('{ "name": "e", "on": ["lock", "unlock"], "action": "test.one" }')
        Assert.Contains(ScheduleManager.DetailsText(s, "20261214153000"), "  On: lock, unlock")
    }

    static Test_InactiveDetailsText() {
        ScheduleHistory_Tests.Add('{ "name": "elsewhere", "description": "Work PC only", "on": "lock", "action": "test.one", "machines": "OTHERPC" }')
        text := ScheduleManager.InactiveDetailsText(Schedules.inactive[1])
        Assert.Contains(text, "Not used on this PC (see 'machines')")
        Assert.Contains(text, "Work PC only")
        Assert.Contains(text, '"machines": "OTHERPC"')
    }

    static Test_RunText() {
        rec := { trigger: "cron", start: "20261214070000", end: "20261214070004", result: "ok", count: 1,
            failures: 0, log: ["07:00:00  Started: cron.", "07:00:04  Finished."] }
        text := ScheduleManager.RunText(rec)
        Assert.Contains(text, "Started:  2026-12-14 07:00:00")
        Assert.Contains(text, "Trigger:  cron")
        Assert.Contains(text, "Result:   OK")
        Assert.Contains(text, "(4s)")
        Assert.Contains(text, "07:00:04  Finished.")
    }

    static Test_MovedToFindsTheSelectionAgain() {
        nl := "`r`n"
        old := "Result: Running" nl nl "aa" nl "bb" nl "aa"
        Assert.Equal(19, ScheduleManager.MovedTo(old, old nl "cc", 19, 2), "text added after it")
        Assert.Equal(27, ScheduleManager.MovedTo(old, old, 27, 2), "the second of two alike")
        ended := "Result: OK" nl "Ended: 1" nl nl "aa" nl "bb" nl "aa"
        Assert.Equal(24, ScheduleManager.MovedTo(old, ended, 19, 2), "a longer header")
        Assert.Equal(28, ScheduleManager.MovedTo(old, ended, 23, 2))
        Assert.Equal(32, ScheduleManager.MovedTo(old, ended, 27, 2))
        Assert.Equal(0, ScheduleManager.MovedTo(old, ended, 0, 7), "in the header")
        Assert.Equal(-1, ScheduleManager.MovedTo(old, "x" nl nl "y", 23, 2), "gone")
        Assert.Equal(2, ScheduleManager.MovedTo("ab", "xxab", 0, 2), "moved later")
        Assert.Equal(0, ScheduleManager.MovedTo("xxab", "ab", 2, 2), "moved earlier")
    }

    static Test_LinesAt() {
        text := "a`r`nbb`r`nc"
        at := (first, count) => (r := ScheduleManager.LinesAt(text, first, count), r.from ":" r.text)
        Assert.Equal("0:a", at(0, 1))
        Assert.Equal("3:bb", at(1, 1))
        Assert.Equal("3:bb`r`nc", at(1, 3))
        Assert.Equal("7:c", at(2, 1))
        Assert.Equal("0:", at(3, 1))
    }

    static Test_RunTextSplitsProgramOutput() {
        rec := { trigger: "cron", start: "20261214070000", end: "20261214070004", result: "ok", count: 1,
            failures: 0, log: ["07:00:04  Output:`n    one`n    two"] }
        Assert.Contains(ScheduleManager.RunText(rec), "Output:`r`n    one`r`n    two")
        Assert.Contains(ScheduleManager.RunText(rec, "07:00:05  Running: x`nOutput:"), "two`r`n07:00:05  Running: x`r`nOutput:")
    }

    static Test_DetailsShowCaptureOutputForPrograms() {
        ActionRegistry.Register("run.wait", (*) => 0)
        on := ScheduleHistory_Tests.Add('{ "name": "on", "on": "lock", "actions": [{ "wait": "1s" }, "run.wait"] }')
        off := ScheduleHistory_Tests.Add('{ "name": "off", "on": "lock", "action": "run.wait", "captureOutput": false }')
        other := ScheduleHistory_Tests.Add('{ "name": "other", "on": "lock", "action": "test.one" }')
        ActionRegistry.Unregister("run.wait")
        Assert.True(RegExMatch(ScheduleManager.DetailsText(on, A_Now), "Capture Output: +Yes") > 0)
        off := ScheduleManager.DetailsText(off, A_Now)
        Assert.True(RegExMatch(off, "Capture Output: +No") > 0)
        Assert.Contains(off, '"captureOutput": false')
        Assert.False(InStr(ScheduleManager.DetailsText(other, A_Now), "Capture Output"))
    }

    static Test_TrayShowsSchedulesItem() {
        Assert.True(Tray.ShowsSchedules(Config.FromText("{}"), 2))
        Assert.False(Tray.ShowsSchedules(Config.FromText("{}"), 0))
        Assert.False(Tray.ShowsSchedules(Config.FromText('{ "tray": { "schedules": false } }'), 2))
    }
}

; RunNow from an action, as a key or the tray would call it: "ran" or "refused".
Schedules_TryRun(name) {
    try {
        Schedules.RunNow(name)
        return "ran"
    } catch {
        return "refused"
    }
}

TestRunner.Add(ScheduleHistory_Tests)
TestRunner.Add(ScheduleManager_Tests)
