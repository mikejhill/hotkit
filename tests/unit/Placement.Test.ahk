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

    static Test_QuickWindowSizeBecomesPercentages() {
        spec := QuickWindowsModule.PlacementFor(Config.FromText('{ "size": { "width": 0.4 } }').data)
        Assert.Equal("40%", spec["width"])
        Assert.Equal("50%", spec["height"])
        Assert.Equal("mouse", spec["monitor"])
        Assert.Throws(() => QuickWindowsModule.PlacementFor(Config.FromText('{ "size": { "width": 2 } }').data), "size.width")
        Assert.Throws(() => QuickWindowsModule.PlacementFor(Config.FromText('{ "size": {}, "placement": {} }').data), "both")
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

    static Join(list) {
        s := ""
        for i, v in list
            s .= (i = 1 ? "" : ",") v
        return s
    }
}
TestRunner.Add(Placement_Tests)
