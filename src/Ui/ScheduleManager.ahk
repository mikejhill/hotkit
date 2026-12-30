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
    ; While a schedule is running, so its duration counts up.
    static BusyRefreshMs := 1000
    static _entries := []
    static _runs := []
    static _selected := ""
    static _shownRun := ""
    ; The newest run (not a skip) when the runs were last drawn, and the run
    ; whose log is in the log pane.
    static _newestRun := ""
    static _loggedRun := ""
    static _pending := false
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

    ; "4s", "1m 30s". For a run that hasn't ended, the time so far when now is
    ; given, otherwise "".
    static RunDuration(rec, now := "") {
        end := ScheduleManager.IsActive(rec) ? now : rec.end
        if (end = "" || rec.result = "skipped")
            return ""
        return Schedules.DurationText(Max(0, DateDiff(end, rec.start, "Seconds")) * 1000)
    }

    static IsActive(rec) => rec.result = "running" || rec.result = "waiting"

    ; The newest run that isn't a skip, or "". runs is newest first.
    static NewestRun(runs) {
        for rec in runs {
            if (rec.result != "skipped")
                return rec
        }
        return ""
    }

    ; Which run to show (its row in runs, newest first; 0 for none). A new run
    ; takes over from the one before it, but not from an older run someone
    ; picked, and a skip never takes over. shown is the run shown now, and
    ; newest is what NewestRun gave last time.
    static RunRow(runs, shown, newest) {
        shownRow := 0, newestRow := 0, latestRow := 0
        latest := ScheduleManager.NewestRun(runs)
        for row, rec in runs {
            if (rec = shown)
                shownRow := row
            if (rec = newest)
                newestRow := row
            if (rec = latest)
                latestRow := row
        }
        if !shownRow
            return latestRow && ScheduleManager.IsActive(latest) ? latestRow : runs.Length ? 1 : 0
        if (latest != newest && latestRow && latestRow < shownRow && (!newestRow || shownRow <= newestRow))
            return latestRow
        return shownRow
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

    ; Run log for the log pane: what it was, then its lines, then what its
    ; current step is doing (live).
    static RunText(rec, live := "") {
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
        if (live != "")
            lines.Push(StrReplace(live, "`n", "`r`n"))
        return ScheduleManager._Lines(lines)
    }

    ; Where the part of old at offset from (0-based) is in text: the same words
    ; nearest to where they'd be if only the header, up to the first blank
    ; line, changed length. -1 when they're gone.
    static MovedTo(old, text, from, length) {
        part := SubStr(old, from + 1, length)
        blank := "`r`n`r`n"
        header := InStr(old, blank)
        expected := from + (header && from >= header ? InStr(text, blank) - header : 0)
        expected := Max(0, expected)
        after := InStr(text, part, true, expected + 1)
        before := InStr(SubStr(text, 1, expected + length), part, true, -1)
        if (!after || !before)
            return Max(after, before) - 1
        return (after - 1 - expected < expected - before + 1 ? after : before) - 1
    }

    ; count lines of text from line first (0-based): { from, text }, with from
    ; the 0-based offset where they start.
    static LinesAt(text, first, count) {
        start := first ? InStr(text, "`r`n", , , first) + 2 : 1
        if (first && start = 2)
            return { from: 0, text: "" }
        end := InStr(text, "`r`n", , start, count)
        return { from: start - 1, text: SubStr(text, start, (end ? end : StrLen(text) + 1) - start) }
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
        ScheduleManager._Uninterrupted(() => ScheduleManager._FillList())
        if !wasOpen
            ScheduleManager.Gui.Show("w1040 h700 Center")
        else
            WinActivate(ScheduleManager.Gui.Hwnd)
        ScheduleManager._ArmTimer()
        ScheduleManager.Gui["List"].Focus()
    }

    static Close() {
        SetTimer(ScheduleManager._timerFn, 0)
        if IsObject(ScheduleManager.Gui)
            ScheduleManager.Gui.Hide()
    }

    ; Schedules.OnChange: a run started, started or logged a step, printed
    ; something, or ended. Coalesced, so a run of quick steps redraws once per
    ; 100 ms; a change never puts off a redraw that is already due.
    static OnSchedulesChanged() {
        if (ScheduleManager._pending || !ScheduleManager.IsOpen())
            return
        ScheduleManager._pending := true
        SetTimer(ScheduleManager._pendingFn, -100)
    }

    static Refresh() {
        ScheduleManager._Uninterrupted(() => ScheduleManager._Refresh())
    }

    static _Refresh() {
        ScheduleManager._pending := false
        if !ScheduleManager.IsOpen()
            return SetTimer(ScheduleManager._timerFn, 0)
        ScheduleManager._UpdateRows()
        ScheduleManager._ShowSelected()
        ScheduleManager._ArmTimer()
    }

    static _ArmTimer() {
        for spec in Schedules.specs {
            if (spec.running)
                return SetTimer(ScheduleManager._timerFn, ScheduleManager.BusyRefreshMs)
        }
        SetTimer(ScheduleManager._timerFn, ScheduleManager.RefreshMs)
    }

    ; Without this, a schedule could start on top of a half-done redraw, which
    ; then stays half done, its timer unable to fire, until that run ends.
    static _Uninterrupted(fn) {
        wasCritical := A_IsCritical
        Critical("On")
        try {
            fn.Call()
        } finally {
            Critical(wasCritical ? wasCritical : "Off")
        }
    }

    static _Build() {
        g := Gui("+Resize +MinSize760x480", ScheduleManager.Title)
        g.SetFont("s10", "Segoe UI")
        g.MarginX := 12
        g.MarginY := 12
        g.Add("ListView", "vList xm ym w1016 h220 -Multi Grid NoSortHdr", ["Name", "Status", "When", "Next Run", "Last Run"])
        g["List"].OnEvent("ItemSelect", (ctl, item, selected) => selected
            ? ScheduleManager._Uninterrupted(() => ScheduleManager._Select(item))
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
        g["Runs"].OnEvent("ItemSelect", (ctl, item, selected) => selected
            ? ScheduleManager._Uninterrupted(() => ScheduleManager._SelectRun(item)) : 0)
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
            entry.row := ScheduleManager._RowText(entry, now)
            lv.Add("", entry.row*)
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
            ScheduleManager._SetRow(lv, i, entry, ScheduleManager._RowText(entry, now))
        ScheduleManager._SetStatus()
    }

    ; Changes a row's text only when it differs from what holder.row says is
    ; there, so the list doesn't flicker. Returns whether it did.
    static _SetRow(lv, row, holder, cells) {
        for i, cell in cells {
            if (cell !== holder.row[i]) {
                holder.row := cells
                lv.Modify(row, "", cells*)
                return true
            }
        }
        return false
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

    ; Newest first. Rows are redrawn in place unless runs came or went, so the
    ; list keeps its scroll position.
    static _FillRuns(runs, now) {
        lv := ScheduleManager.Gui["Runs"]
        ordered := []
        i := runs.Length
        while (i >= 1)
            ordered.Push(runs[i--])
        old := ScheduleManager._runs
        same := old.Length = ordered.Length
        for row, rec in ordered
            same := same && old[row].rec = rec
        changed := !same
        if (same) {
            for row, rec in ordered
                changed := ScheduleManager._SetRow(lv, row, old[row], ScheduleManager._RunCells(rec, now)) || changed
        } else {
            lv.Opt("-Redraw")
            lv.Delete()
            ScheduleManager._runs := []
            for rec in ordered {
                cells := ScheduleManager._RunCells(rec, now)
                ScheduleManager._runs.Push({ rec: rec, row: cells })
                lv.Add("", cells*)
            }
        }
        if (changed) {
            loop 4
                lv.ModifyCol(A_Index, "AutoHdr")
        }
        if !same
            lv.Opt("+Redraw")
        row := ScheduleManager.RunRow(ordered, ScheduleManager._shownRun, ScheduleManager._newestRun)
        ScheduleManager._newestRun := ScheduleManager.NewestRun(ordered)
        if (row && (!same || ordered[row] != ScheduleManager._shownRun))
            lv.Modify(row, "Select Vis")
        ScheduleManager._shownRun := row ? ordered[row] : ""
        ScheduleManager._ShowLog()
    }

    static _RunCells(rec, now) => [ScheduleManager.WhenText(rec.start, now, true), rec.trigger,
        ScheduleManager.ResultLabel(rec), ScheduleManager.RunDuration(rec, now)]

    ; The shown run's log. Another run's starts at its top, or at the end
    ; while it's running.
    static _ShowLog() {
        rec := ScheduleManager._shownRun
        ctl := ScheduleManager.Gui["RunLog"]
        text := IsObject(rec) ? ScheduleManager.RunText(rec, Schedules.LiveText(rec)) : "No runs yet."
        if (rec = ScheduleManager._loggedRun)
            return ScheduleManager._SetText(ctl, text, "follow")
        ScheduleManager._loggedRun := rec
        ScheduleManager._SetText(ctl, text, IsObject(rec) && ScheduleManager.IsActive(rec) ? "end" : "top")
    }

    static _SelectRun(row) {
        if (row < 1 || row > ScheduleManager._runs.Length)
            return
        ScheduleManager._shownRun := ScheduleManager._runs[row].rec
        ScheduleManager._ShowLog()
    }

    ; Sets a read-only box's text only when it changed. scroll: "keep" the
    ; position, "follow" the end if it was in view (else keep), or go to the
    ; "top" or "end". Selected text stays selected while
    ; it is still there.
    static _SetText(ctl, text, scroll := "keep") {
        ; ctl.Value has `n line ends where text has `r`n, so it can't be compared.
        old := ctl.HasOwnProp("shownText") ? ctl.shownText : ""
        if (text == old) {
            if (scroll = "top" || scroll = "end")
                SendMessage(0xB6, 0, scroll = "end" ? 0x7FFFFFFF : -0x7FFFFFFF, ctl) ; EM_LINESCROLL
            return
        }
        across := scroll = "top" || scroll = "end" ? 0 : ScheduleManager._ScrollInfo(ctl, 0).pos
        if (scroll = "follow")
            scroll := ScheduleManager._AtEnd(ctl) ? "end" : "keep"
        first := SendMessage(0xCE, 0, 0, ctl) ; EM_GETFIRSTVISIBLELINE (0-based)
        from := Buffer(4, 0), to := Buffer(4, 0)
        SendMessage(0xB0, from.Ptr, to.Ptr, ctl) ; EM_GETSEL
        selFrom := NumGet(from, "uint"), selTo := NumGet(to, "uint")
        ctl.Opt("-Redraw")
        ctl.Value := text
        ctl.shownText := text
        if (scroll != "top" && selTo > selFrom) {
            pos := ScheduleManager.MovedTo(old, text, selFrom, selTo - selFrom)
            if (pos >= 0)
                SendMessage(0xB1, pos, pos + selTo - selFrom, ctl) ; EM_SETSEL
        }
        if (scroll = "end")
            SendMessage(0xB6, 0, 0x7FFFFFFF, ctl)
        else if (scroll = "keep" && first)
            SendMessage(0xB6, 0, ScheduleManager._LineNow(ctl, old, text, first), ctl)
        if across
            SendMessage(0x114, 4 | across << 16, 0, ctl) ; WM_HSCROLL, SB_THUMBPOSITION
        ctl.Opt("+Redraw")
    }

    ; The line (0-based) in text of what was line first of old: a long output
    ; loses its oldest lines as it grows. The same number when it's gone.
    static _LineNow(ctl, old, text, first) {
        for count in [3, 1] {
            chunk := ScheduleManager.LinesAt(old, first, count)
            pos := chunk.text = "" ? -1 : ScheduleManager.MovedTo(old, text, chunk.from, StrLen(chunk.text))
            if (pos >= 0)
                return SendMessage(0xC9, pos, 0, ctl) ; EM_LINEFROMCHAR
        }
        return first
    }

    ; Whether the box's last line is in view.
    static _AtEnd(ctl) {
        info := ScheduleManager._ScrollInfo(ctl, 1)
        return info.pos + info.page > info.max
    }

    ; bar: 0 across, 1 down.
    static _ScrollInfo(ctl, bar) {
        info := Buffer(28, 0) ; SCROLLINFO
        NumPut("uint", info.Size, "uint", 0x17, info) ; SIF_ALL
        if !DllCall("GetScrollInfo", "ptr", ctl.Hwnd, "int", bar, "ptr", info)
            return { pos: 0, page: 1, max: 0 }
        return { pos: NumGet(info, 20, "int"), page: NumGet(info, 16, "uint"), max: NumGet(info, 12, "int") }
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
