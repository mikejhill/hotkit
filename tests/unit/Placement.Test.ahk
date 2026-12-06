#Requires AutoHotkey v2.0

class Placement_Tests {
    static Rules() => Config.FromText('{ "placements": { "edge": { "match": { "exe": "msedge.exe" }, "launch": "msedge.exe", "launchIfMissing": true, "placement": { "monitor": 1, "state": "maximized" } }, "notes": { "app": "notes", "placement": { "snap": "left" } } }, "apps": { "notes": { "run": "notepad.exe", "match": "ahk_exe notepad.exe" } } }')

    static Resolve(json) {
        cfg := Placement_Tests.Rules()
        return PlacementModule.Resolve(Config.FromText(json).data, "test", cfg.Section("placements"), cfg.Section("apps"))
    }

    static Test_RuleDefaults() {
        r := Placement_Tests.Resolve('{ "match": "ahk_exe x.exe" }')
        Assert.False(r["launchIfMissing"])
        Assert.Equal("", r["launch"])
        Assert.Equal(15, r["launchTimeoutSeconds"])
        Assert.Equal("first", r["windows"])
        Assert.Equal(0, r["placement"].Count)
    }

    static Test_RuleReferenceMergesPlacement() {
        r := Placement_Tests.Resolve('{ "rule": "edge", "launchIfMissing": false, "placement": { "monitor": 2, "snap": "left" } }')
        Assert.Equal("msedge.exe", r["match"]["exe"])
        Assert.False(r["launchIfMissing"])
        Assert.Equal(2, r["placement"]["monitor"])
        Assert.Equal("maximized", r["placement"]["state"])
        Assert.Equal("left", r["placement"]["snap"])
    }

    static Test_AppSuppliesMatchAndLaunch() {
        r := Placement_Tests.Resolve('{ "rule": "notes", "launchIfMissing": true }')
        Assert.Equal("ahk_exe notepad.exe", r["match"])
        Assert.Equal("notepad.exe", r["launch"])
        r := Placement_Tests.Resolve('{ "app": "notes", "match": { "class": "Notepad" } }')
        Assert.Equal("Notepad", r["match"]["class"])
    }

    static Test_RuleProblems() {
        bad := (json, fragment) => Assert.Throws(() => Placement_Tests.Resolve(json), fragment)
        bad('{ "rule": "missing" }', "unknown rule 'missing'")
        bad('{ "app": "missing", "placement": {} }', "unknown app 'missing'")
        bad('{ "placement": {} }', "needs `"match`"")
        bad('{ "match": { "colour": 1 } }', "Unknown window match field")
        bad('{ "match": "x", "launchIfMissing": true }', "launchIfMissing needs")
        bad('{ "match": "x", "launchTimeoutSeconds": 0 }', "launchTimeoutSeconds")
        bad('{ "match": "x", "windows": "some" }', "windows must be")
        bad('{ "match": "x", "where": 1 }', "unknown field 'where'")
        bad('{ "match": "x", "placement": { "snap": "middle" } }', "test: placement snap")
        bad('{ "match": "x", "placement": "left" }', "placement must be an object")
        bad('{ "match": "x", "launch": "x", "launchIfMissing": "false" }', "launchIfMissing must be true or false")
        bad('{ "match": { "title": "(" } }', "not a valid regular expression")
        Assert.Throws(() => PlacementModule.Resolve("x", "test", Map(), Map()), "must be an object")
    }

    static Test_RuleCannotChainRules() {
        cfg := Config.FromText('{ "placements": { "a": { "rule": "b" }, "b": { "match": "x" } } }')
        Assert.Throws(() => PlacementModule.Resolve(Map("rule", "a"), "test", cfg.Section("placements"), Map()), "refer to another rule")
    }

    static Test_AssignGivesEachEntryItsOwnWindow() {
        got := PlacementModule.Assign([[10, 20, 30], [10, 20], [10], [40, 30]])
        Assert.Equal("10,20,0,40", Placement_Tests.Join(got))
        Assert.Equal("", Placement_Tests.Join(PlacementModule.Assign([])))
    }

    static Test_LaunchFor() {
        Assert.Equal("explorer.exe shell:AppsFolder\App.Id!App", PlacementModule.LaunchFor("App.Id!App", "C:\x\app.exe"))
        Assert.Equal('"C:\x\app.exe"', PlacementModule.LaunchFor("", "C:\x\app.exe"))
        Assert.Equal("", PlacementModule.LaunchFor("", ""))
    }

    static Test_SavedPathNeverTheConfig() {
        Assert.Equal("C:\cfg\layouts.json", PlacementModule.SavedPathFor("C:\cfg\config.json", "C:\cfg"))
        Assert.Equal("C:\cfg\layouts.saved.json", PlacementModule.SavedPathFor("C:\CFG\Layouts.json", "C:\cfg"))
        Assert.Equal("C:\cfg\layouts.json", PlacementModule.SavedPathFor("", "C:\cfg"))
    }

    static Test_Label() {
        mk := (desc, match) => Map("description", desc, "match", match)
        Assert.Equal("Mail", PlacementModule.Label(mk("Mail", "x")))
        Assert.Equal("a.exe", PlacementModule.Label(mk("", Map("exe", "a.exe", "class", "C"))))
        Assert.Equal("C", PlacementModule.Label(mk("", Map("class", "C"))))
        Assert.Equal("ahk_exe b.exe", PlacementModule.Label(mk("", "ahk_exe b.exe")))
    }

    static Test_LayoutEntriesFromConfigAndSaved() {
        saveRules := PlacementModule.Rules, saveLayouts := PlacementModule.Layouts, saveSaved := PlacementModule.Saved
        try {
            cfg := Config.FromText('{ "placements": { "e": { "match": "x" } }, "layouts": { "desk": { "activate": false, "windows": [ { "rule": "e" }, { "match": "y", "placement": { "snap": "right" } } ] }, "empty": { "windows": [] } } }')
            PlacementModule.Rules := cfg.Section("placements")
            PlacementModule.Layouts := cfg.Section("layouts")
            PlacementModule.Saved := Config.FromText('{ "desk": { "windows": [ { "match": "z" } ] }, "mine": { "savedAt": "now", "windows": [ { "match": "z" } ] } }').data
            l := PlacementModule.LayoutEntries("desk")
            Assert.Equal(2, l.entries.Length)
            Assert.False(l.activate)
            Assert.Equal("right", l.entries[2]["placement"]["snap"])
            Assert.True(PlacementModule.LayoutEntries("mine").activate)
            Assert.Throws(() => PlacementModule.LayoutEntries("empty"), "non-empty")
            PlacementModule.Saved["bad"] := Config.FromText('{ "activate": "false", "windows": [ { "match": "z" } ] }').data
            Assert.Throws(() => PlacementModule.LayoutEntries("bad"), "activate must be true or false")
            PlacementModule.Saved.Delete("bad")
            Assert.Throws(() => PlacementModule.LayoutEntries("nope"), "Unknown layout 'nope'")
            Assert.Equal("desk,empty,mine", Placement_Tests.Join(PlacementModule.LayoutIds()))
        } finally {
            PlacementModule.Rules := saveRules, PlacementModule.Layouts := saveLayouts, PlacementModule.Saved := saveSaved
        }
    }

    static Test_LayoutProblemsNameTheEntry() {
        saveLayouts := PlacementModule.Layouts
        try {
            PlacementModule.Layouts := Config.FromText('{ "layouts": { "d": { "windows": [ { "match": "x" }, { "placement": {} } ], "x": 1 } } }').Section("layouts")
            Assert.Throws(() => PlacementModule.LayoutEntries("d"), "layouts.d: unknown field 'x'")
            PlacementModule.Layouts["d"].Delete("x")
            Assert.Throws(() => PlacementModule.LayoutEntries("d"), "layouts.d.windows[2]")
        } finally {
            PlacementModule.Layouts := saveLayouts
        }
    }

    static Test_QuickWindowDefaultPlacementFollowsMouse() {
        spec := QuickWindowsModule.PlacementFor(Map())
        Assert.Equal("mouse", spec["at"])
        Assert.Equal("50%", spec["width"])
    }

    static Test_QuickWindowSizeIsRemoved() {
        Assert.Throws(() => QuickWindowsModule.PlacementFor(Config.FromText('{ "size": { "width": 0.4 } }').data), "was removed")
        Assert.Throws(() => QuickWindowsModule.PlacementFor(Config.FromText('{ "placement": { "alwaysOnTop": true } }').data), "quick window's")
    }

    static Test_QuickWindowPlacementFillsDefaults() {
        spec := QuickWindowsModule.PlacementFor(Config.FromText('{ "placement": { "width": "30%" } }').data)
        Assert.Equal("30%", spec["width"])
        Assert.Equal("mouse", spec["at"])
        spec := QuickWindowsModule.PlacementFor(Config.FromText('{ "placement": { "monitor": 2, "snap": "right" } }').data)
        Assert.False(spec.Has("at"))
        Assert.False(spec.Has("width"))
        Assert.Equal(2, spec["monitor"])
        spec := QuickWindowsModule.PlacementFor(Config.FromText('{ "placement": { "at": "center" } }').data)
        Assert.False(spec.Has("monitor"))
        Assert.Throws(() => QuickWindowsModule.PlacementFor(Config.FromText('{ "placement": { "snap": "x" } }').data), "snap")
        Assert.Throws(() => QuickWindowsModule.PlacementFor(Config.FromText('{ "placement": 1 }').data), "must be an object")
    }

    static Test_TitleMatchesFindTheSavedTitle() {
        list := [1, 2, 3, 4]
        titles := ["Inbox - Mail", "News - Edge", "Docs - Edge", "News - Edge"]
        Assert.Equal("2,4", Placement_Tests.Join(PlacementModule.TitleMatches(list, titles, "News - Edge")))
        Assert.Equal("", Placement_Tests.Join(PlacementModule.TitleMatches(list, titles, "")))
        Assert.Equal("", Placement_Tests.Join(PlacementModule.TitleMatches(list, titles, "news - edge")), "titles match with case")
        Assert.Equal("3", Placement_Tests.Join(PlacementModule.TitleMatches(list, titles, "Docs…")), "a cut title matches its start")
    }

    static Test_AssignHandsOutTitleMatchesFirst() {
        ; Entry 1's window changed title; entry 2's still matches. Window 20 is
        ; in front, but entry 2 keeps it and entry 1 gets the other.
        got := PlacementModule.Assign([[20, 10], [20, 10]], [[], [20]])
        Assert.Equal("10,20", Placement_Tests.Join(got))
        got := PlacementModule.Assign([[20, 10], [20, 10]], [[10], [10]])
        Assert.Equal("10,20", Placement_Tests.Join(got), "two entries with one title share it in order")
        got := PlacementModule.Assign([[20], [20, 10]], [[], [20, 10]])
        Assert.Equal("20,10", Placement_Tests.Join(got), "a title match never leaves another entry without a window")
    }

    static Test_FocusIndexPrefersTheMarkedEntry() {
        mk := (activate) => Map("placement", activate = "" ? Map() : Map("activate", activate))
        Assert.Equal(2, PlacementModule.FocusIndex([mk(""), mk(true), mk(true)], true))
        Assert.Equal(1, PlacementModule.FocusIndex([mk(""), mk(false)], true))
        Assert.Equal(0, PlacementModule.FocusIndex([mk(true)], false), "the layout's activate false focuses nothing")
        Assert.Equal(0, PlacementModule.FocusIndex([], true))
    }

    static Test_WordStartForCtrlBackspace() {
        Assert.Equal(5, EditKeys.WordStart("Desk Main", 9))
        Assert.Equal(5, EditKeys.WordStart("Desk Main  ", 11), "trailing spaces go with the word")
        Assert.Equal(0, EditKeys.WordStart("Desk", 4))
        Assert.Equal(0, EditKeys.WordStart("", 0))
        Assert.Equal(4, EditKeys.WordStart("work--", 6), "a run of symbols is one step")
        Assert.Equal(0, EditKeys.WordStart("work--", 4))
        Assert.Equal(2, EditKeys.WordStart("a b c", 3), "only text before the caret counts")
        Assert.Equal(0, EditKeys.WordStart("my_layout2", 10), "underscores and digits are word characters")
        Assert.Equal(5, EditKeys.WordStart("Desk café", 9), "accented letters are word characters")
    }

    static Saved() => JSON.Parse('{ "Desk": { "savedAt": "now", "windows": [ { "match": { "exe": "a.exe" }, "launch": "a.exe", "launchIfMissing": false, "description": "A", "placement": { "monitor": 1, "state": "maximized", "activate": true } }, { "match": { "exe": "b.exe" }, "description": "B", "placement": { "monitor": 2, "at": "topLeft", "x": "0%", "y": "10%", "width": "50%", "height": "40%" } }, { "match": "ahk_exe c.exe", "placement": {} } ] }, "Other": { "windows": [ { "match": "x" } ] } }')

    static Order(saved, id := "Desk") {
        out := []
        for e in saved[id]["windows"]
            out.Push(LayoutEditor.Row(e)[2])
        return Placement_Tests.Join(out)
    }

    static Test_EditorRenameAndRemove() {
        saved := Placement_Tests.Saved()
        Assert.Equal("Work", LayoutEditor.Rename(saved, "desk", " Work ", Map()))
        Assert.False(saved.Has("Desk"))
        Assert.Equal(3, saved["Work"]["windows"].Length)
        Assert.Equal("WORK", LayoutEditor.Rename(saved, "Work", "WORK", Map()), "a change of case is a rename")
        Assert.Throws(() => LayoutEditor.Rename(saved, "WORK", "other", Map()), "already exists")
        Assert.Throws(() => LayoutEditor.Rename(saved, "WORK", "", Map()), "Type a new name")
        config := Map()
        config.CaseSense := "Off"
        config["Cfg"] := Map()
        Assert.Throws(() => LayoutEditor.Rename(saved, "WORK", "cfg", config), "config.json already defines")
        Assert.Throws(() => LayoutEditor.Rename(saved, "nope", "x", Map()), "No saved layout")
        Assert.Throws(() => LayoutEditor.Rename(saved, "WORK", "$Schema", Map()), "reserved")
        LayoutEditor.Remove(saved, "other")
        Assert.Equal("WORK", Placement_Tests.Join(Placement_Tests.Keys(saved)))
    }

    static Test_EditorMovesAndRemovesWindows() {
        saved := Placement_Tests.Saved()
        Assert.Equal(1, LayoutEditor.MoveWindow(saved, "Desk", 2, -1))
        Assert.Equal("b.exe,a.exe,ahk_exe c.exe", Placement_Tests.Order(saved))
        Assert.Equal(1, LayoutEditor.MoveWindow(saved, "Desk", 1, -1), "the front window stays in front")
        Assert.Equal(3, LayoutEditor.MoveWindow(saved, "Desk", 3, 1), "the back window stays at the back")
        Assert.Throws(() => LayoutEditor.MoveWindow(saved, "Desk", 0, 1), "Select a window")
        LayoutEditor.RemoveWindow(saved, "Desk", 2)
        Assert.Equal("b.exe,ahk_exe c.exe", Placement_Tests.Order(saved))
        Assert.Throws(() => LayoutEditor.RemoveWindow(saved, "Other", 1), "at least one window")
    }

    static Test_EditorTogglesOpenIfMissing() {
        saved := Placement_Tests.Saved()
        Assert.True(LayoutEditor.ToggleOpenIfMissing(saved, "Desk", 1))
        Assert.Equal(JSON.True, saved["Desk"]["windows"][1]["launchIfMissing"])
        Assert.False(LayoutEditor.ToggleOpenIfMissing(saved, "Desk", 1))
        Assert.Equal(JSON.False, saved["Desk"]["windows"][1]["launchIfMissing"])
        Assert.Throws(() => LayoutEditor.ToggleOpenIfMissing(saved, "Desk", 2), "no launch command")
        Assert.True(LayoutEditor.ToggleOpenIfMissing(saved, "Desk", 2, Map("launch", "b.exe", "launchIfMissing", 0)), "a launch from the entry's rule counts")
        Assert.False(LayoutEditor.ToggleOpenIfMissing(saved, "Desk", 2, Map("launch", "b.exe", "launchIfMissing", 1)), "flips what the rule says")
        Assert.Equal(JSON.False, saved["Desk"]["windows"][2]["launchIfMissing"])
    }

    static Test_EditorFocusIsOneWindow() {
        saved := Placement_Tests.Saved()
        w := saved["Desk"]["windows"]
        Assert.True(LayoutEditor.ToggleFocus(saved, "Desk", 3))
        Assert.False(w[1]["placement"].Has("activate"), "only one window is focused")
        Assert.Equal(JSON.True, w[3]["placement"]["activate"])
        Assert.False(LayoutEditor.ToggleFocus(saved, "Desk", 3), "toggling again clears it")
        Assert.False(w[3]["placement"].Has("activate"))
        saved["Desk"]["activate"] := JSON.False
        LayoutEditor.ToggleFocus(saved, "Desk", 2)
        Assert.False(saved["Desk"].Has("activate"), "marking a window turns the layout's focus back on")
    }

    static Test_EditorRows() {
        saved := Placement_Tests.Saved()
        w := saved["Desk"]["windows"]
        Assert.Equal("A|a.exe|1|maximized||No|Yes", Placement_Tests.Join(LayoutEditor.Row(w[1]), "|"))
        Assert.Equal("B|b.exe|2||0%, 10%  50% × 40%|—|", Placement_Tests.Join(LayoutEditor.Row(w[2]), "|"))
        Assert.Equal("ahk_exe c.exe|ahk_exe c.exe||||—|", Placement_Tests.Join(LayoutEditor.Row(w[3]), "|"))
        Assert.Equal("B|b.exe|2||0%, 10%  50% × 40%|No|", Placement_Tests.Join(LayoutEditor.Row(w[2], Map("launch", "b.exe")), "|"))
        Assert.Equal("rule edge|rule edge|||snap left|—|", Placement_Tests.Join(LayoutEditor.Row(Map("rule", "edge", "placement", Map("snap", "left"))), "|"))
    }

    static Test_RestoreToastSkipsClosedWindowsQuietly() {
        t := PlacementModule.RestoreToast("Desk", [], [])
        Assert.Equal("Layout Restored:|Desk", t[2] "|" t[3])
        Assert.False(t[1].HasOwnProp("color"))
        t := PlacementModule.RestoreToast("Desk", [], ["VS Code", "Mail"])
        Assert.Equal("Layout Restored:", t[2], "a closed window is not a problem")
        Assert.Equal("Desk`nSkipped (not open): VS Code, Mail", t[3])
        Assert.False(t[1].HasOwnProp("color"))
        t := PlacementModule.RestoreToast("Desk", ["Edge: didn't open"], ["Mail"])
        Assert.Equal("Layout Restored with Problems:", t[2])
        Assert.Equal("FF6060", t[1].color)
        Assert.Equal("Edge: didn't open`nSkipped (not open): Mail", t[3])
    }

    static Test_ToastWidthFitsTheLongestLine() {
        Assert.Equal(130, Toast.FitWidth(40, 130, 600), "short toasts keep the minimum width")
        Assert.Equal(412, Toast.FitWidth(412, 130, 600), "a long line gets its own width instead of wrapping")
        Assert.Equal(600, Toast.FitWidth(900, 130, 600), "very long lines wrap at the maximum")
        Assert.Equal(64, Toast.FitWidth(40, 130, 64), "the maximum wins over the minimum")
    }

    static Keys(m) {
        out := []
        for k in m
            out.Push(k)
        return out
    }

    static Join(list, sep := ",") {
        s := ""
        for i, v in list
            s .= (i = 1 ? "" : sep) v
        return s
    }
}
TestRunner.Add(Placement_Tests)
