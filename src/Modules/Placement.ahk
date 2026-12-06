#Requires AutoHotkey v2.0

#Include %A_LineFile%\..\..\Lib\WindowPlacement.ahk
#Include %A_LineFile%\..\..\Lib\WindowMatcher.ahk
#Include %A_LineFile%\..\..\Lib\WindowUtil.ahk
#Include %A_LineFile%\..\..\Lib\Toast.ahk
#Include %A_LineFile%\..\..\Lib\EditKeys.ahk
#Include %A_LineFile%\..\..\Ui\LayoutEditor.ahk

; Window placement rules and layouts (see docs/window-placement.md).
;
;   "placements": {
;     "edgeMain": {
;       "match": { "exe": "msedge.exe" },     // WindowMatcher spec, or a WinTitle string
;       "app": "edge",                         // optional: match and launch from apps.edge
;       "launch": "msedge.exe --new-window",
;       "launchIfMissing": true,
;       "placement": { "monitor": 1, "state": "maximized" }
;     }
;   },
;   "layouts": {
;     "desk": { "windows": [ { "rule": "edgeMain" }, { "match": { "exe": "Code.exe" }, "placement": { "snap": "right" } } ] }
;   }
;
; Layouts saved with layout.save go to layouts.json next to config.json, so a
; save never rewrites config.json or restarts Hotkit.
class PlacementModule {
    static Name := "windowPlacement"
    static RuleKeys := ["description", "match", "app", "launch", "launchIfMissing", "launchTimeoutSeconds", "windows", "placement"]
    static LayoutKeys := ["description", "windows", "activate", "savedAt"]
    static Rules := Map()
    static Layouts := Map()
    static Saved := Map()
    static Apps := Map()
    static SavedPath := ""
    static LayoutMenu := ""
    ; How long to wait before checking a launched window again: apps such as
    ; browsers restore their own saved bounds just after the window appears.
    static SettleMs := 1000

    static Register(cfg) {
        PlacementModule.Rules := cfg.Section("placements")
        PlacementModule.Layouts := cfg.Section("layouts")
        PlacementModule.Apps := cfg.Section("apps")
        dir := ""
        if (cfg.path != "")
            SplitPath(cfg.path, , &dir)
        PlacementModule.SavedPath := PlacementModule.SavedPathFor(cfg.path, dir != "" ? dir : Paths.ConfigDir())
        reg := (id, fn, desc, params) => ActionRegistry.Register(id, fn,
            { module: PlacementModule.Name, description: desc, params: params })
        reg("placement.apply", (ref) => PlacementModule.ApplyRule(ref),
            "Place a rule's windows, launching them if the rule allows", "rule id or rule object")
        reg("window.place", (ref) => PlacementModule.PlaceActive(ref),
            "Place the active window", "placement object or rule id")
        reg("layout.restore", (id) => PlacementModule.Restore(id),
            "Restore a window layout", "layout id")
        reg("layout.save", (id) => PlacementModule.Save(id),
            "Save the open windows as a layout", "layout id")
        reg("layout.edit", (*) => LayoutEditor.Show(),
            "Open the window layout editor", "")
        for problem in PlacementModule.Problems()
            Bindings.problems.Push(problem)
    }

    ; Pure: where saved layouts go; never the config file itself.
    static SavedPathFor(configPath, dir) {
        path := dir "\layouts.json"
        return (configPath != "" && configPath = path) ? dir "\layouts.saved.json" : path
    }

    ; Config problems in rules, layouts, and layouts.json, one line each.
    static Problems() {
        problems := []
        for id, rule in PlacementModule.Rules {
            try PlacementModule.Resolve(rule, "placements." id)
            catch as e
                problems.Push(e.Message)
        }
        try PlacementModule.LoadSaved()
        catch as e
            problems.Push(e.Message)
        for id, layout in PlacementModule.Layouts {
            try PlacementModule.LayoutEntries(id)
            catch as e
                problems.Push(e.Message)
        }
        return problems
    }

    static LoadSaved() {
        PlacementModule.Saved := Map()
        path := PlacementModule.SavedPath
        if (path = "" || !FileExist(path))
            return
        try {
            data := Config.Parse(FileRead(path, "UTF-8"))
        } catch as e {
            throw ValueError("layouts.json: " e.Message)
        }
        if (data is Map && data.Has("$schema") && !(data["$schema"] is Map))
            data.Delete("$schema")
        PlacementModule.Saved := data
        for id in data {
            try PlacementModule.LayoutEntries(id)
            catch as e
                throw ValueError("layouts.json: " e.Message)
        }
    }

    static TrayMenus(cfg) {
        PlacementModule.LayoutMenu := Menu()
        PlacementModule.FillLayoutMenu()
        return [{ label: "Window &Layouts", menu: PlacementModule.LayoutMenu }]
    }

    static FillLayoutMenu() {
        m := PlacementModule.LayoutMenu
        if !IsObject(m)
            return
        m.Delete()
        ids := PlacementModule.LayoutIds()
        ; Each layout name restores it; the name alone reads better than a verb.
        for id in ids
            m.Add(PlacementModule.MenuText(id), ActionRegistry.Callback(Map("action", "layout.restore", "args", [id])))
        if ids.Length
            m.Add()
        m.Add("&Save Current Layout…", (*) => LayoutEditor.ShowSave())
        m.Add("&Edit Layouts…", (*) => LayoutEditor.Show())
    }

    static MenuText(id) => StrReplace(id, "&", "&&")

    ; Layout ids from config, then saved ones, without duplicates.
    static LayoutIds() {
        ids := []
        seen := Map()
        seen.CaseSense := "Off"
        for source in [PlacementModule.Layouts, PlacementModule.Saved] {
            for id in source {
                if !seen.Has(id) {
                    seen[id] := true
                    ids.Push(id)
                }
            }
        }
        return ids
    }

    ; ---------------- Rules (pure)                  ------------------------------

    ; A rule as used at run time: references resolved, defaults filled, and
    ; validated. where names the rule in error messages.
    static Resolve(rule, where, rules := PlacementModule.Rules, apps := PlacementModule.Apps) {
        if !(rule is Map)
            throw ValueError(where ": must be an object.")
        base := Map()
        if rule.Has("rule") {
            ref := rule["rule"]
            if !(ref is String) || !rules.Has(ref)
                throw ValueError(where ": unknown rule '" ref "'. Define it under `"placements`".")
            base := rules[ref]
            if base.Has("rule")
                throw ValueError("placements." ref ": a rule can't refer to another rule.")
        }
        for key in rule {
            if (key != "rule" && !WindowPlacement._In(PlacementModule.RuleKeys, key))
                throw ValueError(where ": unknown field '" key "'.")
        }
        get := (k, d := "") => rule.Has(k) ? rule[k] : MapGet(base, k, d)
        out := Map()
        out.CaseSense := "Off"
        app := get("app")
        appDef := Map()
        if (app != "") {
            if !apps.Has(app) || !(apps[app] is Map)
                throw ValueError(where ": unknown app '" app "'. Define it under `"apps`".")
            appDef := apps[app]
        }
        out["match"] := get("match", MapGet(appDef, "match", ""))
        if (out["match"] is Map) {
            try WindowMatcher.Validate(out["match"])
            catch as e
                throw ValueError(where ": " e.Message)
            if out["match"].Has("title") {
                try RegExMatch("", out["match"]["title"])
                catch as e
                    throw ValueError(where ": match title is not a valid regular expression: " e.Message)
            }
        } else if !(out["match"] is String) || out["match"] = "" {
            throw ValueError(where ": needs `"match`" (or `"app`" with a match).")
        }
        out["launch"] := get("launch", MapGet(appDef, "run", ""))
        out["launchIfMissing"] := get("launchIfMissing", false)
        if !WindowPlacement._IsBool(out["launchIfMissing"])
            throw ValueError(where ": launchIfMissing must be true or false.")
        if (out["launchIfMissing"] && out["launch"] = "")
            throw ValueError(where ": launchIfMissing needs `"launch`" (or `"app`").")
        out["launchTimeoutSeconds"] := get("launchTimeoutSeconds", 15)
        if !IsNumber(out["launchTimeoutSeconds"]) || out["launchTimeoutSeconds"] <= 0
            throw ValueError(where ": launchTimeoutSeconds must be a number above 0.")
        out["windows"] := get("windows", "first")
        if !(out["windows"] = "first" || out["windows"] = "all")
            throw ValueError(where ": windows must be first or all.")
        out["description"] := get("description", "")
        placement := WindowPlacement.Merge(MapGet(base, "placement", Map()), MapGet(rule, "placement", Map()))
        if (rule.Has("placement") && !(rule["placement"] is Map)) || (base.Has("placement") && !(base["placement"] is Map))
            throw ValueError(where ": placement must be an object.")
        try WindowPlacement.Validate(placement)
        catch as e
            throw ValueError(where ": " e.Message)
        out["placement"] := placement
        return out
    }

    ; A layout's entries as resolved rules. Config layouts win over saved ones.
    static LayoutEntries(id) {
        source := PlacementModule.Layouts.Has(id) ? "layouts" : PlacementModule.Saved.Has(id) ? "saved" : ""
        if (source = "")
            throw ValueError("Unknown layout '" id "'. Define it under `"layouts`" or save one with layout.save.")
        layout := source = "layouts" ? PlacementModule.Layouts[id] : PlacementModule.Saved[id]
        where := (source = "layouts" ? "layouts." : "saved layout ") id
        if !(layout is Map)
            throw ValueError(where ": must be an object.")
        for key in layout {
            if !WindowPlacement._In(PlacementModule.LayoutKeys, key)
                throw ValueError(where ": unknown field '" key "'.")
        }
        windows := MapGet(layout, "windows", "")
        if !(windows is Array) || !windows.Length
            throw ValueError(where ": needs a non-empty `"windows`" list.")
        entries := []
        for i, entry in windows
            entries.Push(PlacementModule.Resolve(entry, where ".windows[" i "]"))
        activate := MapGet(layout, "activate", true)
        if !WindowPlacement._IsBool(activate)
            throw ValueError(where ": activate must be true or false.")
        return { entries: entries, activate: activate }
    }

    ; Pure: pairs each entry with one of its candidates (front to back) that
    ; no other entry took. candidates[i] lists entry i's matches; preferred[i]
    ; (optional) those whose title matches the saved one. Preferred windows
    ; are handed out first, so one window's changed title can't make an
    ; earlier entry take a later entry's exact match.
    static Assign(candidates, preferred := "") {
        taken := Map()
        out := []
        for list in candidates
            out.Push(0)
        pass(lists) {
            for i, list in lists {
                if out[i]
                    continue
                for hwnd in list {
                    if !taken.Has(hwnd) {
                        out[i] := hwnd
                        taken[hwnd] := true
                        break
                    }
                }
            }
        }
        if (preferred is Array)
            pass(preferred)
        pass(candidates)
        ; Never place fewer windows than plain front-to-back order would.
        if (preferred is Array) {
            plain := PlacementModule.Assign(candidates)
            if (PlacementModule._Count(plain) > PlacementModule._Count(out))
                return plain
        }
        return out
    }

    static _Count(list) {
        n := 0
        for v in list
            n += !!v
        return n
    }

    ; Pure: the windows of list whose title matches hint, in order. titles[i]
    ; is list[i]'s title. A hint that ends in "…" (a title cut short when
    ; saved) matches titles that start with it.
    static TitleMatches(list, titles, hint) {
        out := []
        if (hint = "")
            return out
        cut := SubStr(hint, -1) = "…"
        stem := cut ? SubStr(hint, 1, -1) : hint
        for i, hwnd in list {
            t := titles[i]
            if (cut ? SubStr(t, 1, StrLen(stem)) == stem : t == hint)
                out.Push(hwnd)
        }
        return out
    }

    ; Pure: the entry a restore focuses: the first whose placement says
    ; activate, else the first. 0 when the layout focuses nothing.
    static FocusIndex(entries, activate) {
        if !activate
            return 0
        for i, rule in entries {
            if MapGet(rule["placement"], "activate", false)
                return i
        }
        return entries.Length ? 1 : 0
    }

    ; Pure: launch command for a saved window. A packaged or PWA window starts
    ; through its app id; anything else through its executable.
    static LaunchFor(aumid, path) {
        if (aumid != "")
            return "explorer.exe shell:AppsFolder\" aumid
        return path = "" ? "" : '"' path '"'
    }

    ; Pure: a short label for a rule in messages.
    static Label(rule) {
        if (rule["description"] != "")
            return rule["description"]
        m := rule["match"]
        if (m is Map)
            return MapGet(m, "exe", "") != "" ? m["exe"] : MapGet(m, "class", "") != "" ? m["class"] : MapGet(m, "title", "window")
        return m
    }

    ; ---------------- Actions                       ------------------------------
    ; mutate: off (finds, launches, and moves live windows)

    static ApplyRule(ref) {
        if (ref is Map)
            rule := PlacementModule.Resolve(ref, "placement")
        else if PlacementModule.Rules.Has(ref)
            rule := PlacementModule.Resolve(PlacementModule.Rules[ref], "placements." ref)
        else
            throw ValueError("Unknown placement rule '" ref "'. Define it under `"placements`".")
        windows := PlacementModule.Find(rule, Map())
        launched := Map()
        if (!windows.Length && rule["launchIfMissing"]) {
            hwnd := PlacementModule.LaunchAndWait([rule])[1]
            windows := hwnd ? [hwnd] : []
            if hwnd
                launched[hwnd] := true
        }
        if !windows.Length
            return Toast.ShowToast({ color: "FF6060", fadeDelay: 5000 }, "Window Not Found:", PlacementModule.Label(rule))
        if (rule["windows"] = "first")
            windows := [windows[1]]
        spec := rule["placement"]
        results := PlacementModule.PlaceAll(windows, spec, launched)
        if results.failures.Length
            return Toast.ShowToast({ color: "FF6060", fadeDelay: 5000 }, "Window Not Placed:", PlacementModule.Join(results.failures, "`n"))
        if MapGet(spec, "activate", true) && results.placed.Length
            PlacementModule.Focus(results.placed[1])
    }

    static PlaceActive(ref) {
        if (ref is Map)
            spec := WindowPlacement.Validate(ref)
        else if PlacementModule.Rules.Has(ref)
            spec := PlacementModule.Resolve(PlacementModule.Rules[ref], "placements." ref)["placement"]
        else
            throw ValueError("Unknown placement rule '" ref "'. Define it under `"placements`".")
        hwnd := WinExist("A")
        if (!hwnd || PlacementModule.IsShell(hwnd))
            return
        if IsObject(WindowPlacement.Apply(hwnd, spec)) && MapGet(spec, "activate", true)
            PlacementModule.Focus(hwnd)
    }

    ; Activates a placed window unless it ended minimized or closed.
    ; Returns whether it did.
    static Focus(hwnd) {
        if (!WinExist("ahk_id " hwnd) || WindowPlacement.State(hwnd) = "minimized")
            return false
        try {
            WinActivate("ahk_id " hwnd)
            return true
        }
        return false
    }

    static Restore(id) {
        layout := PlacementModule.LayoutEntries(id)
        entries := layout.entries
        candidates := []
        preferred := []
        for rule in entries {
            list := PlacementModule.Find(rule, Map())
            titles := []
            for hwnd in list {
                t := ""
                try t := WinGetTitle("ahk_id " hwnd)
                titles.Push(t)
            }
            candidates.Push(list)
            ; Several windows of one app: the one with the saved title first.
            preferred.Push(PlacementModule.TitleMatches(list, titles, rule["description"]))
        }
        targets := PlacementModule.Assign(candidates, preferred)
        missing := []
        missingIndex := []
        for i, rule in entries {
            if (!targets[i] && rule["launchIfMissing"]) {
                missing.Push(rule)
                missingIndex.Push(i)
            }
        }
        launched := Map()
        if missing.Length {
            taken := Map()
            for hwnd in targets {
                if hwnd
                    taken[hwnd] := true
            }
            found := PlacementModule.LaunchAndWait(missing, taken)
            for j, hwnd in found {
                targets[missingIndex[j]] := hwnd
                if hwnd
                    launched[hwnd] := true
            }
        }
        problems := []
        skipped := []
        placed := []
        stack := []
        results := Map()
        ; Back to front, each raised on top, so the first entry ends in front.
        i := entries.Length
        while (i >= 1) {
            if targets[i] {
                spec := WindowPlacement.Merge(Map("zOrder", "top"), entries[i]["placement"], Map("activate", false))
                try {
                    t := WindowPlacement.Apply(targets[i], spec)
                    if IsObject(t) {
                        results[targets[i]] := t
                        placed.InsertAt(1, targets[i])
                        if (MapGet(entries[i]["placement"], "zOrder", "top") = "top")
                            stack.InsertAt(1, targets[i])
                    }
                } catch as e {
                    problems.Push(PlacementModule.Label(entries[i]) ": " e.Message)
                }
            } else {
                ; A closed window is skipped unless the layout was to open it.
                ; A match an earlier entry took is a conflict, not a closed window.
                if candidates[i].Length
                    problems.Push(PlacementModule.Label(entries[i]) ": its window was used by an earlier entry")
                else if entries[i]["launchIfMissing"]
                    problems.Push(PlacementModule.Label(entries[i]) ": no window appeared after launching it")
                else
                    skipped.Push(PlacementModule.Label(entries[i]))
            }
            i--
        }
        PlacementModule.Settle(launched, results)
        ; Maximizing hands focus back to the window that had it, which raises
        ; that window, and launched apps raise themselves: stack again at the end.
        PlacementModule.Restack(stack)
        focus := PlacementModule.FocusIndex(entries, layout.activate)
        ; The chosen window, else (missing, minimized, or closed) the frontmost placed one.
        if (focus && !(targets[focus] && results.Has(targets[focus]) && PlacementModule.Focus(targets[focus]))) {
            for hwnd in placed {
                if PlacementModule.Focus(hwnd)
                    break
            }
        }
        Toast.ShowToast(PlacementModule.RestoreToast(id, problems, skipped)*)
    }

    ; Pure: ShowToast arguments for a finished restore. Failures are red;
    ; windows skipped because they aren't open are only listed.
    static RestoreToast(id, problems, skipped) {
        text := id
        if skipped.Length
            text .= "`nSkipped (not open): " PlacementModule.Join(skipped, ", ")
        if problems.Length
            return [{ color: "FF6060", fadeDelay: 6000 }, "Layout Restored with Problems:", PlacementModule.Join(problems, "`n") (skipped.Length ? "`nSkipped (not open): " PlacementModule.Join(skipped, ", ") : "")]
        return [skipped.Length ? { fadeDelay: 5000 } : {}, "Layout Restored:", text]
    }

    ; Stacks windows in list order (front to back) without focusing them.
    ; Always-on-top windows stack among themselves; minimized ones are left.
    static Restack(hwnds) {
        for band in [true, false] {
            prev := 0 ; HWND_TOP
            for hwnd in hwnds {
                try {
                    if (!WinExist("ahk_id " hwnd) || WindowPlacement.State(hwnd) = "minimized")
                        continue
                    if (!!(WinGetExStyle("ahk_id " hwnd) & 0x8) != band)
                        continue
                    WindowUtil._SetZOrder(hwnd, prev)
                    prev := hwnd
                }
            }
        }
    }

    ; Places windows; returns { placed, failures }. Skipped windows (missing
    ; monitor with fallback "skip") are in neither.
    static PlaceAll(windows, spec, launched) {
        placed := [], failures := [], results := Map()
        noFocus := WindowPlacement.Merge(spec, Map("activate", false))
        for hwnd in windows {
            try {
                t := WindowPlacement.Apply(hwnd, noFocus)
                if IsObject(t) {
                    placed.Push(hwnd)
                    results[hwnd] := t
                }
            } catch as e {
                failures.Push(e.Message)
            }
        }
        PlacementModule.Settle(launched, results)
        return { placed: placed, failures: failures }
    }

    ; Waits once, then moves launched windows back to where they were placed:
    ; apps such as browsers restore their own saved bounds just after opening.
    static Settle(launched, results) {
        hasLaunched := false
        for hwnd in launched {
            if results.Has(hwnd)
                hasLaunched := true
        }
        if !hasLaunched
            return
        Sleep(PlacementModule.SettleMs)
        for hwnd in launched {
            if results.Has(hwnd)
                try WindowPlacement.Reapply(hwnd, results[hwnd])
        }
    }

    ; Runs each rule's launch command, then waits for a new window per rule,
    ; each until its own launchTimeoutSeconds. Returns one hwnd (or 0) per rule.
    static LaunchAndWait(rules, taken := "") {
        taken := IsObject(taken) ? taken : Map()
        before := []
        found := []
        deadlines := []
        for rule in rules {
            seen := Map()
            for hwnd in PlacementModule.Find(rule, Map())
                seen[hwnd] := true
            before.Push(seen)
            found.Push(0)
            deadlines.Push(0)
            try {
                Run(Paths.Expand(rule["launch"]))
                deadlines[deadlines.Length] := A_TickCount + rule["launchTimeoutSeconds"] * 1000
            } catch as e {
                Toast.ShowToast({ color: "FF6060", fadeDelay: 5000 }, "Failed to Launch:", PlacementModule.Label(rule) "`n" e.Message)
            }
        }
        loop {
            pending := false
            for i, rule in rules {
                if (found[i] || A_TickCount >= deadlines[i])
                    continue
                pending := true
            }
            if !pending
                break
            if (A_Index > 1)
                Sleep(250)
            for i, rule in rules {
                if (found[i] || A_TickCount >= deadlines[i])
                    continue
                for hwnd in PlacementModule.Find(rule, taken) {
                    if !before[i].Has(hwnd) {
                        found[i] := hwnd
                        taken[hwnd] := true
                        break
                    }
                }
            }
        }
        return found
    }

    ; Windows matching a rule, front to back, skipping those in exclude. Only
    ; visible, unowned windows count unless the match says otherwise, and never
    ; Hotkit's own or ones an app cloaked (suspended); windows on other virtual
    ; desktops do count.
    static Find(rule, exclude) {
        match := rule["match"]
        if (match is Map) {
            spec := Map()
            spec.CaseSense := "Off"
            spec["visible"] := true
            spec["topLevel"] := true
            for k, v in match
                spec[k] := v
            pred := WindowMatcher.Predicate(spec)
            list := WinGetList()
        } else {
            pred := ""
            prevMode := A_TitleMatchMode
            SetTitleMatchMode("RegEx")
            try list := WinGetList(match)
            finally SetTitleMatchMode(prevMode)
        }
        own := DllCall("GetCurrentProcessId")
        out := []
        ; Hidden windows only for a match that asks for them ("visible": false).
        prevHidden := A_DetectHiddenWindows
        DetectHiddenWindows(pred != "" && !spec["visible"])
        try {
            if (pred != "")
                list := WinGetList()
            for hwnd in list {
                if exclude.Has(hwnd)
                    continue
                try {
                    if (WinGetPID("ahk_id " hwnd) = own || PlacementModule.AppCloaked(hwnd))
                        continue
                    if (pred = "" ? DllCall("IsWindowVisible", "ptr", hwnd) && !DllCall("GetWindow", "ptr", hwnd, "uint", 4, "ptr") : pred(hwnd))
                        out.Push(hwnd)
                }
            }
        } finally {
            DetectHiddenWindows(prevHidden)
        }
        return out
    }

    ; Cloaked by its app (a suspended UWP frame) rather than by the shell for
    ; another virtual desktop.
    static AppCloaked(hwnd) {
        cloaked := 0
        if DllCall("dwmapi\DwmGetWindowAttribute", "ptr", hwnd, "uint", 14, "uint*", &cloaked, "uint", 4, "int") != 0
            return false
        return cloaked && !(cloaked & 2)
    }

    static IsShell(hwnd) {
        cls := ""
        try cls := WinGetClass("ahk_id " hwnd)
        return cls = "Progman" || cls = "WorkerW" || cls = "Shell_TrayWnd" || cls = "Shell_SecondaryTrayWnd"
    }

    ; Saves the open app windows on this virtual desktop, front to back.
    static Save(id) {
        if (!(id is String) || Trim(id) = "")
            throw ValueError("layout.save needs a layout name.")
        if PlacementModule.Layouts.Has(id)
            throw ValueError("Layout '" id "' is defined in config.json; save under another name.")
        if (id = "$schema")
            throw ValueError("$schema is reserved in layouts.json; save under another name.")
        windows := []
        old := WindowPlacement.EnterPerMonitorDpi()
        try {
            mons := WindowPlacement.Monitors()
            own := DllCall("GetCurrentProcessId")
            active := WinExist("A")
            focusEntry := ""
            for hwnd in WinGetList() {
                try {
                    entry := PlacementModule.Describe(hwnd, mons, own)
                    if IsObject(entry) {
                        windows.Push(entry)
                        if (hwnd = active)
                            focusEntry := entry
                    }
                }
            }
        } finally {
            WindowPlacement.LeaveDpi(old)
        }
        if !windows.Length
            throw ValueError("No windows to save.")
        ; The window that was active is focused on restore; saving from the
        ; tray or the editor leaves none of them active, so the frontmost.
        focusEntry := IsObject(focusEntry) ? focusEntry : windows[1]
        focusEntry["placement"]["activate"] := JSON.True
        saved := PlacementModule.ReadSaved()
        for key in saved.Clone() {
            if (key = id)
                saved.Delete(key)
        }
        saved[id] := Map("savedAt", FormatTime(, "yyyy-MM-dd HH:mm"), "windows", windows)
        PlacementModule.WriteSaved(saved)
        Toast.ShowToast(, "Layout Saved:", id " (" windows.Length " windows)")
    }

    ; layouts.json as written (booleans as JSON.True/False), without $schema.
    static ReadSaved() {
        saved := Map()
        if FileExist(PlacementModule.SavedPath) {
            try saved := JSON.Parse(FileRead(PlacementModule.SavedPath, "UTF-8"))
            catch as e
                throw ValueError("layouts.json can't be read, so it was left alone: " e.Message)
        }
        if !(saved is Map)
            throw ValueError("layouts.json must hold an object, so it was left alone.")
        if (saved.Has("$schema") && !(saved["$schema"] is Map))
            saved.Delete("$schema")
        return saved
    }

    ; Replaces layouts.json in one step, then reloads it and the tray menu.
    static WriteSaved(saved) {
        ; A layout named $schema (allowed before 2.4) is kept, not replaced.
        out := Map("$schema", "./layouts.schema.json")
        for k, v in saved
            out[k] := v
        text := JSON.Stringify(out, { pretty: true }) "`n"
        tmp := PlacementModule.SavedPath "." A_TickCount ".tmp"
        FileOpen(tmp, "w", "UTF-8-RAW").Write(text)
        FileMove(tmp, PlacementModule.SavedPath, true)
        PlacementModule.LoadSaved()
        PlacementModule.FillLayoutMenu()
    }

    ; A saved-layout entry for hwnd, or "" for windows a layout leaves out:
    ; Hotkit's own, tool, owned, cloaked, and hidden quick windows.
    static Describe(hwnd, mons, own) {
        if !DllCall("IsWindowVisible", "ptr", hwnd) || WinGetPID("ahk_id " hwnd) = own
            return ""
        ex := WinGetExStyle("ahk_id " hwnd)
        if (ex & 0x80) || DllCall("GetWindow", "ptr", hwnd, "uint", 4, "ptr")
            return ""
        alpha := WinGetTransparent("ahk_id " hwnd)
        if ((ex & 0x20) && alpha != "" && alpha = 0)
            return ""
        try {
            if WindowUtil.IsCloaked(hwnd)
                return ""
        }
        if PlacementModule.IsShell(hwnd) || WinGetTitle("ahk_id " hwnd) = ""
            return ""
        r := WindowPlacement.VisibleRect(hwnd)
        state := WindowPlacement.State(hwnd)
        win := { left: r.x, top: r.y, width: r.width, height: r.height, state: state }
        mon := WindowPlacement.MonitorByIndex(mons, WindowPlacement.MonitorOfWindow(hwnd, mons))
        if !IsObject(mon)
            return ""
        placement := WindowPlacement.Describe(win, mon)
        if placement.Has("fitToArea")
            placement["fitToArea"] := JSON.False
        placement["alwaysOnTop"] := (ex & 0x8) ? JSON.True : JSON.False
        match := Map("exe", WinGetProcessName("ahk_id " hwnd), "class", WinGetClass("ahk_id " hwnd))
        aumid := WindowMatcher.AppUserModelId(hwnd)
        if (aumid != "")
            match["appUserModelId"] := aumid
        path := ""
        try path := WinGetProcessPath("ahk_id " hwnd)
        entry := Map("match", match, "placement", placement, "launchIfMissing", JSON.False)
        launch := PlacementModule.LaunchFor(aumid, path)
        if (launch != "")
            entry["launch"] := launch
        title := WinGetTitle("ahk_id " hwnd)
        entry["description"] := StrLen(title) > 80 ? SubStr(title, 1, 79) "…" : title
        return entry
    }
    ; mutate: on

    static Join(list, sep) {
        s := ""
        for i, v in list
            s .= (i = 1 ? "" : sep) v
        return s
    }
}
