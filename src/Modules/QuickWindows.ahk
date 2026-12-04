#Requires AutoHotkey v2.0

#Include %A_LineFile%\..\..\Lib\QuickWindow.ahk
#Include %A_LineFile%\..\..\Lib\WindowMatcher.ahk

; Config-defined quick windows. Nothing is predefined; each entry becomes a
; QuickWindow driven by the quickWindow.* actions.
;
;   "quickWindows": {
;     "scratch": {
;       "exe": "notepad.exe",
;       "launch": "notepad.exe",              // command; "{mode}" is replaced by the current mode
;       "modes": [],                          // optional list cycled by quickWindow.cycleMode
;       "match": { "class": "Notepad" },      // WindowMatcher spec (see Lib/WindowMatcher.ahk)
;       "toolWindow": true,                   // hide from taskbar / Alt+Tab while managed
;       "alwaysOnTop": true,
;       "claimExisting": true,                // adopt windows that were already open
;       "multipleWindows": true,              // allow quickWindow.create for extra windows
;       "launchTimeoutSeconds": 10,
;       "placement": { "monitor": "mouse", "at": "mouse", "width": "50%", "height": "50%" },
;       "placeOn": "launch"                   // "launch", "show", or "never"
;       // "size": { "width": 0.5, "height": 0.5 } is deprecated: use placement width/height
;     }
;   }
class QuickWindowsModule {
    static Name := "quickWindows"
    static Instances := Map()
    static Definitions := Map()

    static Register(cfg) {
        QuickWindowsModule.Definitions := cfg.Section("quickWindows")
        reg := (id, method, desc) => ActionRegistry.Register("quickWindow." id,
            (name) => QuickWindowsModule.Get(name).%method%(),
            { module: QuickWindowsModule.Name, description: desc, params: "quick window id" })
        reg("toggle", "Toggle", "Show or hide a quick window (launches if needed)")
        reg("create", "Create", "Open another quick window")
        reg("cycle", "Cycle", "Cycle through a quick window's windows")
        reg("showAll", "ShowAll", "Reveal all of a quick window's windows")
        reg("detach", "Detach", "Release windows back to normal behavior")
        reg("cycleMode", "CycleMode", "Switch a quick window's launch mode")
    }

    ; Instances are created at startup so styles left by a previous run are repaired.
    static Start(cfg) {
        if QuickWindowsModule.Definitions.Count
            FocusHistory.Start()  ; reveals hidden quick windows activated from the taskbar
        for name in QuickWindowsModule.Definitions {
            try {
                QuickWindowsModule.Get(name)
            } catch as e {
                Bindings.problems.Push("quickWindows." name ": " e.Message)
            }
        }
    }

    static Get(name) {
        if QuickWindowsModule.Instances.Has(name)
            return QuickWindowsModule.Instances[name]
        if !QuickWindowsModule.Definitions.Has(name)
            throw ValueError("Unknown quick window '" name "'. Define it under `"quickWindows`" in your config.")
        qw := QuickWindowsModule.Build(name, QuickWindowsModule.Definitions[name])
        QuickWindowsModule.Instances[name] := qw
        return qw
    }

    static Build(name, def) {
        exe := MapGet(def, "exe", "")
        launch := MapGet(def, "launch", "")
        if (exe = "" || launch = "")
            throw ValueError("needs `"exe`" and `"launch`".")
        placement := QuickWindowsModule.PlacementFor(def)
        placeOn := MapGet(def, "placeOn", "launch")
        if !(placeOn = "launch" || placeOn = "show" || placeOn = "never")
            throw ValueError("placeOn must be launch, show, or never.")
        options := Map(
            "modes", MapGet(def, "modes", []),
            "toolWindow", !!MapGet(def, "toolWindow", false),
            "alwaysOnTop", !!MapGet(def, "alwaysOnTop", false),
            "claimExisting", !!MapGet(def, "claimExisting", false),
            "multipleWindows", !!MapGet(def, "multipleWindows", false),
            "launchTimeoutSeconds", MapGet(def, "launchTimeoutSeconds", 10),
            "placement", placement,
            "placeOn", placeOn)
        isTarget := WindowMatcher.Predicate(MapGet(def, "match", Map()))
        launcher := (manager, *) => Run(QuickWindowsModule.LaunchCommand(launch, manager.CurrentMode()))
        return QuickWindow(name, exe, launcher, isTarget, options)
    }

    ; Pure: the quick window's placement spec. Fields left out come from the
    ; default (half the work area at the mouse); a monitor, position, snap, or
    ; grid drops the default mouse position, and snap or grid the default size.
    ; The deprecated size fractions become width and height percentages.
    static PlacementFor(def) {
        if (def.Has("size") && def.Has("placement"))
            throw ValueError("has both `"size`" and `"placement`"; move size into placement width and height.")
        spec := QuickWindow.DefaultPlacement()
        if def.Has("placement") {
            p := def["placement"]
            if !(p is Map)
                throw ValueError("placement must be an object.")
            positioned := false
            for f in ["monitor", "at", "x", "y", "snap", "grid"] {
                if p.Has(f)
                    positioned := true
            }
            if positioned
                spec.Delete("monitor"), spec.Delete("at")
            if (p.Has("snap") || p.Has("grid"))
                spec.Delete("width"), spec.Delete("height")
            return WindowPlacement.Validate(WindowPlacement.Merge(spec, p))
        }
        if def.Has("size") {
            for f in ["width", "height"] {
                v := MapGet(def["size"], f, 0.5)
                if !IsNumber(v) || v is String || v <= 0 || v > 1
                    throw ValueError("size." f " must be a fraction above 0 and at most 1.")
                spec[f] := WindowPlacement.Percent(v)
            }
        }
        return spec
    }

    ; Pure: substitutes the current mode into the launch command.
    static LaunchCommand(template, mode) {
        cmd := Paths.Expand(template)
        if InStr(cmd, "{mode}")
            return Trim(StrReplace(cmd, "{mode}", mode))
        return mode = "" ? cmd : cmd " " mode
    }
}
