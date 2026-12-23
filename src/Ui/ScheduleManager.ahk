#Requires AutoHotkey v2.0

; The Schedules window (tray › Schedules, or the schedules.show action).
;
; Lists every configured schedule, including disabled ones, ones for other
; PCs, and ones with problems. For the selected schedule it shows its
; triggers, steps, upcoming runs, permissions and full config, and its past
; runs with their results and logs. Run Now, Pause/Resume and Cancel Wait act
; on it, as its "allow" settings permit.
;
; The text it shows comes from pure static methods (unit tested); the GUI
; only lays them out.
class ScheduleManager {
    static Gui := ""
    static Title := "Hotkit Schedules"
    static RefreshMs := 5000
    static _entries := []
    static _runs := []
    static _selected := ""
    static _shownRun := ""
    static _message := ""
    static _messageUntil := 0
    static _timerFn := (*) => ScheduleManager.Refresh()
    static _pendingFn := (*) => ScheduleManager.Refresh()
    static _keepFn := (*) => ScheduleManager._KeepSelection()

    ; ---------------- Text (pure)                   ------------------------------

    ; Every schedule for the list: running ones, then the others.
    ; [{ key, name, spec, inactive, runs }]: spec for a running schedule,
    ; inactive ({ name, source, reason, raw }) otherwise. key tells rows apart
    ; even when an inactive schedule shares a running one's name; runs is
    ; false for such a row, whose history is the running one's.
    static Entries(specs, inactive) {
        out := []
        names := Map()
        names.CaseSense := "Off"
        for spec in specs {
            out.Push({ key: "run:" spec.name, name: spec.name, spec: spec, inactive: "", runs: true })
            names[spec.name] := true
        }
        for i, item in inactive
            out.Push({ key: "off:" i ":" item.source, name: item.name, spec: "", inactive: item, runs: !names.Has(item.name) })
        return out
    }

    ; "Today 19:00", "Tomorrow 07:00", "Yesterday 22:15", or "Mon, Dec 15 07:00"
    ; (with the year when it differs from now's). Seconds show when asked for
    ; or when not zero (short every intervals).
    static WhenText(stamp, now, seconds := false) {
        if (stamp = "")
            return ""
        day := SubStr(stamp, 1, 8), today := SubStr(now, 1, 8)
        clock := FormatTime(stamp, seconds || SubStr(stamp, 13, 2) != "00" ? "HH:mm:ss" : "HH:mm")
        if (day = today)
            return "Today " clock
        if (day = SubStr(DateAdd(now, 1, "Days"), 1, 8))
            return "Tomorrow " clock
        if (day = SubStr(DateAdd(now, -1, "Days"), 1, 8))
            return "Yesterday " clock
        return FormatTime(stamp, SubStr(stamp, 1, 4) = SubStr(now, 1, 4) ? "ddd, MMM d " : "ddd, MMM d yyyy ") clock
    }

    ; "in 5m", "in 1h 30m", "in 2d 3h" (to the minute), or "now".
    static InText(stamp, now) {
        minutes := DateDiff(stamp, now, "Minutes")
        if (minutes < 1)
            return "now"
        days := minutes // 1440, hours := Mod(minutes, 1440) // 60, mins := Mod(minutes, 60)
        if (days)
            return "in " days "d" (hours ? " " hours "h" : "")
        if (hours)
            return "in " hours "h" (mins ? " " mins "m" : "")
        return "in " mins "m"
    }

    static ResultLabel(rec) {
        switch rec.result {
            case "ok": return "OK"
            case "failed": return "Failed"
            case "running": return "Running"
            case "waiting": return "Waiting"
            case "cancelled": return "Cancelled"
            case "interrupted": return "Interrupted"
            case "skipped": return rec.count > 1 ? "Skipped (" rec.count "×)" : "Skipped"
        }
        return rec.result
    }

    ; "4s", "1m 30s"; "" while the run hasn't ended.
    static RunDuration(rec) {
        if (rec.end = "" || rec.result = "skipped")
            return ""
        return Schedules.DurationText(Max(0, DateDiff(rec.end, rec.start, "Seconds")) * 1000)
    }

    ; "Today 19:00 · OK" for the newest run, or "".
    static LastRunText(history, now) {
        if !history.Length
            return ""
        rec := history[history.Length]
        return ScheduleManager.WhenText(rec.start, now) " · " ScheduleManager.ResultLabel(rec)
    }

    ; Short status for a schedule that isn't running here.
    static InactiveStatus(item) {
        if (item.reason = "Disabled")
            return "Disabled"
        if (item.reason = "Not used on this PC")
            return "Other PC"
        return "Problem"
    }

    ; "Run, Pause, Cancel", "View Only", or the allowed subset.
    static AllowText(allow) {
        parts := []
        for key in Schedules.AllowKeys {
            if allow.%key%
                parts.Push(StrTitle(key))
        }
        return parts.Length ? Schedules._Join(parts, ", ") : "View Only"
    }

    static YesNo(value) => value ? "Yes" : "No"

    ; The details pane for a running schedule.
    static DetailsText(spec, now) {
        lines := []
        add := (label, value) => lines.Push(Format("{:-18}", label ":") value)
        add("Name", spec.name)
        if (spec.description != "")
            add("Description", spec.description)
        add("Source", spec.source)
        add("Status", Schedules.StatusText(spec))
        add("When", Schedules.TriggerText(spec))
        if (spec.crons.Length)
            add("Catch Up", ScheduleManager.YesNo(spec.catchUp))
        if (spec.events.Has("idle") || spec.events.Has("active"))
            add("Idle After", Schedules.DurationText(spec.idleAfter))
        if (spec.steps.Length > 1)
            add("Continue on Error", ScheduleManager.YesNo(spec.continueOnError))
        for step in spec.steps {
            if (step.HasOwnProp("action") && step.action = "run.wait") {
                add("Capture Output", ScheduleManager.YesNo(spec.captureOutput))
                break
            }
        }
        add("By Hand", ScheduleManager.AllowText(spec.allow))
        for problem in spec.problems
            add("Problem", problem)
        lines.Push("")
        lines.Push("Steps")
        for i, step in spec.steps
            lines.Push("  " i ". " Schedules.StepText(step))
        lines.Push("")
        lines.Push("Upcoming")
        upcoming := Schedules.Upcoming(spec, now, 10)
        for item in upcoming
            lines.Push("  " Format("{:-24}", ScheduleManager.WhenText(item.at, now)) Format("{:-10}", ScheduleManager.InText(item.at, now)) item.trigger)
        if (spec.events.Count) {
            names := ""
            for event in Schedules.Events {
                if spec.events.Has(event)
                    names .= (names = "" ? "" : ", ") event
            }
            lines.Push("  " (upcoming.Length ? "Also on: " : "On: ") names)
        } else if (!upcoming.Length) {
            lines.Push("  None")
        }
        if (Schedules.IsPaused(spec))
            lines.Push("  Paused: these are skipped until it's resumed.")
        lines.Push("")
        lines.Push("Configuration")
        lines.Push(Schedules.ConfigText(spec.raw, "`r`n"))
        return ScheduleManager._Lines(lines)
    }

    ; The details pane for a schedule that isn't running here.
    static InactiveDetailsText(item) {
        lines := []
        add := (label, value) => lines.Push(Format("{:-18}", label ":") value)
        add("Name", item.name)
        description := item.raw is Map ? MapGet(item.raw, "description", "") : ""
        if (description is String && description != "")
            add("Description", description)
        add("Source", item.source)
        add("Status", item.reason = "Not used on this PC" ? "Not used on this PC (see 'machines')" : item.reason)
        lines.Push("")
        lines.Push("Configuration")
        lines.Push(item.raw is Map ? Schedules.ConfigText(item.raw, "`r`n") : IsObject(item.raw) ? "" : JSON.Stringify(item.raw))
        return ScheduleManager._Lines(lines)
    }

    ; Run log for the log pane: what it was, then its lines.
    static RunText(rec) {
        lines := [ "Started:  " FormatTime(rec.start, "yyyy-MM-dd HH:mm:ss"),
            "Trigger:  " rec.trigger,
            "Result:   " ScheduleManager.ResultLabel(rec) ]
        if (rec.end != "" && rec.result != "skipped")
            lines.Push("Ended:    " FormatTime(rec.end, "yyyy-MM-dd HH:mm:ss") " (" ScheduleManager.RunDuration(rec) ")")
        if (rec.result = "skipped" && rec.count > 1)
            lines.Push("Last:     " FormatTime(rec.end, "yyyy-MM-dd HH:mm:ss"))
        lines.Push("")
        ; An entry with a program's output has several lines.
        for entry in rec.log
            lines.Push(StrReplace(entry, "`n", "`r`n"))
        return ScheduleManager._Lines(lines)
    }

    static _Lines(lines) {
        out := ""
        for line in lines
            out .= (A_Index = 1 ? "" : "`r`n") line
        return out
    }

    ; ---------------- Window                        ------------------------------
    ; mutate: off (GUI; covered by e2e)

    static Toggle() {
        if ScheduleManager.IsOpen()
            return ScheduleManager.Close()
        ScheduleManager.Show()
    }

    static IsOpen() {
        if !IsObject(ScheduleManager.Gui)
            return false
        try return DllCall("IsWindowVisible", "ptr", ScheduleManager.Gui.Hwnd)
        return false
    }

    static Show() {
        if !IsObject(ScheduleManager.Gui)
            ScheduleManager._Build()
        wasOpen := ScheduleManager.IsOpen()
        ScheduleManager._FillList()
        if !wasOpen
            ScheduleManager.Gui.Show("w1040 h700 Center")
        else
            WinActivate(ScheduleManager.Gui.Hwnd)
        SetTimer(ScheduleManager._timerFn, ScheduleManager.RefreshMs)
        ScheduleManager.Gui["List"].Focus()
    }

    static Close() {
        SetTimer(ScheduleManager._timerFn, 0)
        if IsObject(ScheduleManager.Gui)
            ScheduleManager.Gui.Hide()
    }

    ; Schedules.OnChange: a run started, logged a step, or ended. Coalesced,
    ; so a run of quick steps redraws once.
    static OnSchedulesChanged() {
        if ScheduleManager.IsOpen()
            SetTimer(ScheduleManager._pendingFn, -100)
    }

    static Refresh() {
        if !ScheduleManager.IsOpen()
            return SetTimer(ScheduleManager._timerFn, 0)
        ScheduleManager._UpdateRows()
        ScheduleManager._ShowSelected()
    }

    static _Build() {
        g := Gui("+Resize +MinSize760x480", ScheduleManager.Title)
        g.SetFont("s10", "Segoe UI")
        g.MarginX := 12
        g.MarginY := 12
        g.Add("ListView", "vList xm ym w1016 h220 -Multi Grid NoSortHdr", ["Name", "Status", "When", "Next Run", "Last Run"])
        g["List"].OnEvent("ItemSelect", (ctl, item, selected) => selected ? ScheduleManager._Select(item)
            : SetTimer(ScheduleManager._keepFn, -1))
        g.Add("Button", "vRun xm y+8 w110", "&Run Now").OnEvent("Click", (*) => ScheduleManager._Do("run"))
        g.Add("Button", "vPause x+8 yp w110", "&Pause").OnEvent("Click", (*) => ScheduleManager._Do("pause"))
        g.Add("Button", "vCancel x+8 yp w110", "&Cancel Wait").OnEvent("Click", (*) => ScheduleManager._Do("cancel"))
        g.Add("Button", "vLog x+8 yp w140", "Open Status &Log").OnEvent("Click", (*) => ScheduleManager._OpenLog())
        g.Add("Button", "vEdit x+8 yp w110", "&Edit Config").OnEvent("Click", (*) => ActionRegistry.SafeInvoke("app.editConfig"))
        g.Add("Text", "vDetailsLabel xm y+12 w500", "Details")
        g.Add("Text", "vRunsLabel x524 yp w500", "Runs")
        g.SetFont("s9", "Consolas")
        g.Add("Edit", "vDetails xm y+4 w500 h330 ReadOnly Multi -Wrap HScroll VScroll")
        g.SetFont("s10", "Segoe UI")
        g.Add("ListView", "vRuns x524 yp w504 h140 -Multi Grid NoSortHdr", ["Started", "Trigger", "Result", "Duration"])
        g["Runs"].OnEvent("ItemSelect", (ctl, item, selected) => selected ? ScheduleManager._SelectRun(item) : 0)
        g.SetFont("s9", "Consolas")
        g.Add("Edit", "vRunLog x524 y+6 w504 h184 ReadOnly Multi -Wrap HScroll VScroll")
        g.SetFont("s10", "Segoe UI")
        g.Add("Text", "vStatus xm w1016", "")
        g.OnEvent("Escape", (*) => ScheduleManager.Close())
        g.OnEvent("Close", (*) => ScheduleManager.Close())
        g.OnEvent("Size", (gg, mm, w, h) => ScheduleManager._OnSize(gg, mm, w, h))
        ScheduleManager.Gui := g
    }

    static _OnSize(g, minMax, w, h) {
        if (minMax = -1)
            return
        m := 12
        inner := w - 2 * m
        listH := Max(120, Round((h - 2 * m) * 0.32))
        g["List"].Move(m, m, inner, listH)
        y := m + listH + 8
        x := m
        for name in ["Run", "Pause", "Cancel", "Log", "Edit"] {
            g[name].GetPos(, , &bw, &bh)
            g[name].Move(x, y)
            x += bw + 8
        }
        y += bh + 12
        leftW := Round((inner - 12) * 0.48)
        rightX := m + leftW + 12
        rightW := inner - leftW - 12
        g["DetailsLabel"].Move(m, y, leftW)
        g["RunsLabel"].Move(rightX, y, rightW)
        y += 22
        bottom := h - 30
        paneH := Max(80, bottom - y - 8)
        g["Details"].Move(m, y, leftW, paneH)
        runsH := Max(60, Round(paneH * 0.4))
        g["Runs"].Move(rightX, y, rightW, runsH)
        g["RunLog"].Move(rightX, y + runsH + 6, rightW, Max(40, paneH - runsH - 6))
        g["Status"].Move(m, h - 26, inner)
    }

    ; Rebuilds the schedule list, keeping the selection.
    static _FillList() {
        lv := ScheduleManager.Gui["List"]
        ScheduleManager._entries := ScheduleManager.Entries(Schedules.specs, Schedules.inactive)
        lv.Opt("-Redraw")
        lv.Delete()
        now := A_Now
        row := 0
        for i, entry in ScheduleManager._entries {
            lv.Add("", ScheduleManager._RowText(entry, now)*)
            if (entry.key == ScheduleManager._selected)
                row := i
        }
        loop 5
            lv.ModifyCol(A_Index, "AutoHdr")
        lv.Opt("+Redraw")
        if (!row && ScheduleManager._entries.Length)
            row := 1
        if (row) {
            lv.Modify(row, "Select Focus Vis")
            ScheduleManager._Select(row)
        } else {
            ScheduleManager._selected := ""
            ScheduleManager._ShowSelected()
        }
        ScheduleManager._SetStatus()
    }

    static _RowText(entry, now) {
        if (entry.spec = "")
            return [entry.name, ScheduleManager.InactiveStatus(entry.inactive), "", "", ""]
        spec := entry.spec
        next := Schedules.Upcoming(spec, now, 1)
        return [spec.name, Schedules.StatusText(spec), Schedules.TriggerText(spec),
            next.Length ? ScheduleManager.WhenText(next[1].at, now) : "",
            ScheduleManager.LastRunText(Schedules.History(spec.name), now)]
    }

    static _UpdateRows() {
        lv := ScheduleManager.Gui["List"]
        now := A_Now
        for i, entry in ScheduleManager._entries
            lv.Modify(i, "", ScheduleManager._RowText(entry, now)*)
        ScheduleManager._SetStatus()
    }

    ; A click on empty space clears the list's selection; select the
    ; schedule the buttons act on again, so what's shown is what they do.
    static _KeepSelection() {
        lv := ScheduleManager.Gui["List"]
        if lv.GetNext()
            return
        for i, entry in ScheduleManager._entries {
            if (entry.key == ScheduleManager._selected)
                return lv.Modify(i, "Select Focus Vis")
        }
    }

    static _Entry() {
        for entry in ScheduleManager._entries {
            if (entry.key == ScheduleManager._selected)
                return entry
        }
        return ""
    }

    static _Select(row) {
        if (row < 1 || row > ScheduleManager._entries.Length)
            return
        key := ScheduleManager._entries[row].key
        if (key !== ScheduleManager._selected) {
            ScheduleManager._selected := key
            ScheduleManager._shownRun := ""
        }
        ScheduleManager._ShowSelected()
    }

    ; Fills the details, runs, and log panes for the selected schedule, and
    ; sets which buttons work.
    static _ShowSelected() {
        g := ScheduleManager.Gui
        entry := ScheduleManager._Entry()
        now := A_Now
        spec := IsObject(entry) ? entry.spec : ""
        text := !IsObject(entry) ? "No schedules are configured. Add them under `"schedules`" in config.json."
            : spec = "" ? ScheduleManager.InactiveDetailsText(entry.inactive) : ScheduleManager.DetailsText(spec, now)
        ScheduleManager._SetText(g["Details"], text)
        runs := IsObject(entry) && entry.runs ? Schedules.History(entry.name) : []
        ScheduleManager._FillRuns(runs, now)
        g["Run"].Enabled := spec != "" && spec.allow.run && !spec.running && !spec.problems.Length
        g["Pause"].Enabled := spec != "" && spec.allow.pause
        g["Pause"].Text := spec != "" && Schedules.IsPaused(spec) ? "Resu&me" : "&Pause"
        g["Cancel"].Enabled := spec != "" && spec.allow.cancel && Schedules.IsWaiting(spec)
    }

    ; Newest first; keeps the selected run selected.
    static _FillRuns(runs, now) {
        lv := ScheduleManager.Gui["Runs"]
        ordered := []
        i := runs.Length
        while (i >= 1)
            ordered.Push(runs[i--])
        lv.Opt("-Redraw")
        lv.Delete()
        selectRow := 0
        for row, rec in ordered {
            lv.Add("", ScheduleManager.WhenText(rec.start, now, true), rec.trigger,
                ScheduleManager.ResultLabel(rec), ScheduleManager.RunDuration(rec))
            if (rec = ScheduleManager._shownRun)
                selectRow := row
        }
        loop 4
            lv.ModifyCol(A_Index, "AutoHdr")
        lv.Opt("+Redraw")
        ScheduleManager._runs := ordered
        if (!selectRow && ordered.Length)
            selectRow := 1
        if (selectRow) {
            lv.Modify(selectRow, "Select")
            ScheduleManager._shownRun := ordered[selectRow]
            ScheduleManager._SetText(ScheduleManager.Gui["RunLog"], ScheduleManager.RunText(ordered[selectRow]), true)
        } else {
            ScheduleManager._shownRun := ""
            ScheduleManager._SetText(ScheduleManager.Gui["RunLog"], "No runs yet.")
        }
    }

    static _SelectRun(row) {
        if (row < 1 || row > ScheduleManager._runs.Length)
            return
        rec := ScheduleManager._runs[row]
        ScheduleManager._shownRun := rec
        ScheduleManager._SetText(ScheduleManager.Gui["RunLog"], ScheduleManager.RunText(rec), true)
    }

    ; Sets a read-only box's text only when it changed, keeping its scroll
    ; position (or scrolling to the end for a log that grew, with toEnd).
    static _SetText(ctl, text, toEnd := false) {
        if (ctl.Value = text)
            return
        grew := toEnd && ctl.Value != "" && SubStr(text, 1, StrLen(ctl.Value)) = ctl.Value
        first := SendMessage(0xCE, 0, 0, ctl) ; EM_GETFIRSTVISIBLELINE
        ctl.Value := text
        if (grew)
            SendMessage(0xB6, 0, 0x7FFFFFFF, ctl) ; EM_LINESCROLL to the end
        else if (first)
            SendMessage(0xB6, 0, first, ctl)
    }

    static _Do(what) {
        entry := ScheduleManager._Entry()
        if (!IsObject(entry) || entry.spec = "")
            return
        name := entry.spec.name
        try {
            switch what {
                case "run": SetTimer(() => ScheduleManager._RunNow(name), -1)
                case "pause": Schedules.TogglePaused(name)
                case "cancel": Schedules.Cancel(name)
            }
        } catch as e {
            ScheduleManager._SetStatus(e.Message)
        }
        ScheduleManager.Refresh()
    }

    ; On its own thread, so a long step doesn't hold up the button. Step
    ; failures are reported like a hotkey's and shown in the run's log.
    static _RunNow(name) {
        try {
            Schedules.RunNow(name)
        } catch as e {
            if !e.HasOwnProp("scheduleReported")
                ScheduleManager._SetStatus(e.Message)
        }
        ScheduleManager.Refresh()
    }

    static _OpenLog() {
        path := Paths.LogFile()
        if FileExist(path)
            Run('"' path '"')
        else
            ScheduleManager._SetStatus("There is no status log yet: " path)
    }

    ; A message stays for a few seconds, over the usual summary.
    static _SetStatus(message := "") {
        if !IsObject(ScheduleManager.Gui)
            return
        if (message != "") {
            ScheduleManager._message := message
            ScheduleManager._messageUntil := A_TickCount + 8000
        } else if (A_TickCount < ScheduleManager._messageUntil) {
            message := ScheduleManager._message
        } else {
            active := Schedules.specs.Length
            message := active " schedule" (active = 1 ? "" : "s") " running here"
            if (Schedules.paused.Count)
                message .= " · " Schedules.paused.Count " paused"
            if (Schedules.inactive.Length)
                message .= " · " Schedules.inactive.Length " not running here"
        }
        ScheduleManager.Gui["Status"].Value := message
    }
    ; mutate: on
}
