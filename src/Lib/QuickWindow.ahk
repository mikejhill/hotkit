#Requires AutoHotkey v2.0

#Include %A_LineFile%\..\WindowUtil.ahk
#Include %A_LineFile%\..\Debugger.ahk
#Include %A_LineFile%\..\Toast.ahk
#Include %A_LineFile%\..\FocusHistory.ahk
#Include %A_LineFile%\..\WindowPlacement.ahk

; A summonable "quick window": toggle any app window in and out of view with
; one key, optionally as a floating always-on-top tool window, with support for
; several windows of the same app and multiple launch modes.
;
; The caller supplies what to launch and how to recognize the app's windows:
;   qw := QuickWindow("Notes", "notepad.exe",
;       (manager, existing) => Run("notepad.exe"),
;       (hwnd) => WinGetClass(hwnd) = "Notepad",
;       Map("alwaysOnTop", true, "toolWindow", true))
;   qw.Toggle()
;
; Options (Map): modes, toolWindow, alwaysOnTop, claimExisting, multipleWindows,
;   launchTimeoutSeconds, placement (a WindowPlacement spec), placeOn ("launch",
;   "show", or "never").
; Window state is stored in a window property so styles can be restored after a
; crash or reload (see Recover()).
;
; Hiding makes the window fully transparent and click-through instead of
; minimizing it: the app keeps rendering, so it reappears instantly. A hidden
; window that gets activated any other way (taskbar button, Alt+Tab) is revealed
; through FocusHistory's activation events, so it never stays invisible. When
; hotkit exits or reloads, a hidden window is minimized to the taskbar instead
; of shown again.
class QuickWindow {
    static ToolWindow := 0x80
    static AppWindow := 0x40000
    static Topmost := 0x8
    static ClickThrough := 0x20
    static Visible := 0x10000000

    ; Half the work area, centered on the mouse and kept on its monitor.
    static DefaultPlacement() => Map("monitor", "mouse", "at", "mouse", "width", "50%", "height", "50%")

    __New(name, exeName, launchWindow, isTarget, options?) {
        options := IsSet(options) ? options : Map()
        this.name := name
        this.exeName := exeName
        this.launchWindow := launchWindow
        this.isTarget := isTarget
        this.modes := options.Get("modes", [])
        this.toolWindow := options.Get("toolWindow", false)
        this.alwaysOnTop := options.Get("alwaysOnTop", false)
        this.claimExisting := options.Get("claimExisting", false)
        this.multipleWindows := options.Get("multipleWindows", false)
        this.launchTimeoutSeconds := options.Get("launchTimeoutSeconds", 10)
        this.placement := options.Get("placement", QuickWindow.DefaultPlacement())
        this.placeOn := options.Get("placeOn", "launch")
        this.modeIndex := 1
        this.windows := []
        this.currentIndex := 0
        this.creating := false
        this.propertyName := "AHK.QuickWindow." name
        this.Recover()
        OnExit((*) => this.Recover())
        FocusHistory.OnActivate((hwnd) => this.OnActivated(hwnd))
    }

    ; A hidden window was activated from outside (taskbar, Alt+Tab): show it.
    OnActivated(hwnd) {
        for idx, tracked in this.windows {
            if (tracked = hwnd) {
                try {
                    if this.IsHidden(hwnd)
                        this.Activate(idx)
                }
                return
            }
        }
    }

    IsHidden(hwnd) {
        alpha := WinGetTransparent("ahk_id " hwnd)
        return (WinGetExStyle("ahk_id " hwnd) & QuickWindow.ClickThrough) && alpha != "" && alpha = 0
    }

    Toggle() {
        this.Clean()
        if (this.claimExisting)
            this.AdoptExisting()
        if (!this.windows.Length) {
            this.Create()
            return
        }
        hwnd := this.windows[this.currentIndex]
        if (this.IsActive(hwnd)) {
            this.Hide(hwnd)
            WindowUtil.FocusNextWindow()
        } else {
            this.Activate(this.currentIndex)
        }
    }

    Create() {
        if (this.creating)
            return
        this.creating := true
        newHwnd := 0
        try {
            this.Clean()
            before := this.GetCandidates()
            if (!this.multipleWindows && before.Length) {
                Toast.ShowToast(, this.name " New Window Unavailable", "The installed app has no CLI parameter for a second window.")
                return
            }
            this.SetManagedTopmost(false)
            this.launchWindow.Call(this, before)
            newHwnd := this.WaitForNewWindow(before)
            if (!newHwnd)
                throw Error("No new " this.name " window appeared within " this.launchTimeoutSeconds " seconds.")
            ; The window may be one the app hid and re-showed, still marked from before.
            this.Claim(newHwnd)
            if (this.placeOn != "never")
                this.Place(newHwnd)
            this.Activate(this.currentIndex, false)
        } catch as caughtError {
            if (newHwnd && DllCall("GetPropW", "ptr", newHwnd, "str", this.propertyName, "ptr")) {
                try this.Restore(newHwnd)
                for index, trackedHwnd in this.windows {
                    if (trackedHwnd = newHwnd) {
                        this.windows.RemoveAt(index)
                        break
                    }
                }
                this.Clean()
            }
            Debugger.Log(this.name ": " caughtError.Message)
            Toast.ShowToast({color: "Red", fadeDelay: 5000}, this.name " Window Failed", caughtError.Message)
        } finally {
            this.SetManagedTopmost(true)
            this.creating := false
        }
    }

    Cycle() {
        this.Clean()
        if (this.claimExisting)
            this.AdoptExisting(true)
        if (!this.windows.Length)
            return
        hwnd := this.windows[this.currentIndex]
        if (!this.IsActive(hwnd) || this.windows.Length = 1) {
            this.Activate(this.currentIndex)
            return
        }
        this.Activate(Mod(this.currentIndex, this.windows.Length) + 1)
    }

    ShowAll() {
        this.Clean()
        if (this.claimExisting)
            this.AdoptExisting(true)
        for hwnd in this.windows {
            if (this.placeOn = "show" && (this.IsHidden(hwnd) || WinGetMinMax("ahk_id " hwnd) = -1))
                this.Place(hwnd)
            this.Reveal(hwnd)
        }
    }

    Detach() {
        this.Clean()
        for hwnd in this.windows
            this.Restore(hwnd)
        this.windows := []
        this.currentIndex := 0
    }

    CycleMode() {
        if (!this.modes.Length)
            return
        this.modeIndex := Mod(this.modeIndex, this.modes.Length) + 1
        Toast.ShowToast(, "Selected Mode [" this.modeIndex "]: [" this.CurrentMode() "]")
    }

    CurrentMode() => this.modes.Length ? this.modes[this.modeIndex] : ""

    AdoptExisting(includeOtherWindows := false) {
        candidates := this.GetCandidates()
        activeHwnd := this.ActiveWindow()
        previousIndex := this.currentIndex
        activeIndex := 0
        for hwnd in candidates {
            if (hwnd = activeHwnd) {
                activeIndex := this.TryClaim(hwnd)
                break
            }
        }
        ; The active window was already tried above; don't try it again.
        if (includeOtherWindows) {
            for hwnd in candidates {
                if (hwnd != activeHwnd)
                    this.TryClaim(hwnd)
            }
        } else if (!this.windows.Length) {
            for hwnd in candidates {
                if (hwnd != activeHwnd && this.TryClaim(hwnd))
                    break
            }
        }
        if (this.windows.Length)
            this.currentIndex := activeIndex ? activeIndex : (previousIndex ? previousIndex : 1)
        return this.windows.Length > 0
    }

    ; Claims an existing window, skipping one hotkit can't manage (for example a
    ; window of an app running as administrator while hotkit is not). Returns its
    ; index, or 0 when skipped.
    TryClaim(hwnd) {
        try
            return this.Claim(hwnd)
        catch as caughtError {
            Debugger.Log(this.name ": skipped window " hwnd ": " caughtError.Message)
            ; Undo a partial claim: the window may be marked and restyled but untracked.
            ; Claiming never changed its minimized state, so don't reveal it.
            if (!this.IsTracked(hwnd))
                try this.Restore(hwnd, false)
            return 0
        }
    }

    IsTracked(hwnd) {
        for trackedHwnd in this.windows {
            if (trackedHwnd = hwnd)
                return true
        }
        return false
    }

    ActiveWindow() => WinActive("ahk_exe " this.exeName)

    Claim(hwnd) {
        for index, trackedHwnd in this.windows {
            if (trackedHwnd = hwnd)
                return index
        }
        if (DllCall("GetPropW", "ptr", hwnd, "str", this.propertyName, "ptr")) {
            ; A prior instance may have marked the window without retaining it in memory.
            this.ApplyManagedStyle(hwnd)
            this.windows.Push(hwnd)
            this.currentIndex := this.windows.Length
        } else {
            if (this.claimExisting && this.IsOrphan(hwnd))
                this.RepairOrphan(hwnd)
            this.Track(hwnd)
        }
        return this.currentIndex
    }

    IsOrphan(hwnd) {
        style := WinGetExStyle("ahk_id " hwnd)
        alpha := WinGetTransparent("ahk_id " hwnd)
        return (style & (QuickWindow.ToolWindow | QuickWindow.ClickThrough))
            || (alpha != "" && alpha = 0)
    }

    RepairOrphan(hwnd) {
        this.Reveal(hwnd)
        WinSetExStyle("-" QuickWindow.ToolWindow, "ahk_id " hwnd)
        if (this.toolWindow)
            WinSetExStyle("+" QuickWindow.AppWindow, "ahk_id " hwnd)
        WinSetAlwaysOnTop(false, "ahk_id " hwnd)
    }

    GetCandidates(includeHidden := false) {
        result := []
        previous := A_DetectHiddenWindows
        DetectHiddenWindows(true)
        try {
            for hwnd in WinGetList("ahk_exe " this.exeName) {
                try {
                    ; An app that "closes" to the tray only hides its window; treat it as
                    ; closed so the launch command brings it back the app's own way.
                    if (!includeHidden && !(WinGetStyle("ahk_id " hwnd) & QuickWindow.Visible))
                        continue
                    if (DllCall("GetPropW", "ptr", hwnd, "str", this.propertyName, "ptr") || this.isTarget.Call(hwnd))
                        result.Push(hwnd)
                }
            }
        } finally {
            DetectHiddenWindows(previous)
        }
        return result
    }

    WaitForNewWindow(before) {
        loop Ceil(this.launchTimeoutSeconds * 1000 / 250) {
            Sleep(250)
            for hwnd in this.GetCandidates() {
                found := false
                for previousHwnd in before {
                    if (hwnd = previousHwnd) {
                        found := true
                        break
                    }
                }
                if (!found)
                    return hwnd
            }
        }
        return 0
    }

    Track(hwnd) {
        style := WinGetExStyle("ahk_id " hwnd)
        alpha := WinGetTransparent("ahk_id " hwnd)
        saved := 0x100000 | (style & (QuickWindow.ToolWindow | QuickWindow.AppWindow | QuickWindow.Topmost | QuickWindow.ClickThrough))
        if (alpha != "")
            saved |= 0x10000 | (alpha << 8)
        if (!DllCall("SetPropW", "ptr", hwnd, "str", this.propertyName, "ptr", saved, "int"))
            throw Error("Could not mark the window for recovery (error " A_LastError ").")
        this.ApplyManagedStyle(hwnd)
        this.windows.Push(hwnd)
        this.currentIndex := this.windows.Length
    }

    ApplyManagedStyle(hwnd) {
        if (this.toolWindow) {
            WinSetExStyle("-" QuickWindow.AppWindow, "ahk_id " hwnd)
            WinSetExStyle("+" QuickWindow.ToolWindow, "ahk_id " hwnd)
        }
        if (this.alwaysOnTop)
            WinSetAlwaysOnTop(true, "ahk_id " hwnd)
    }

    ; reveal: false puts the saved styles back without unminimizing the window.
    ; minimize: true sends the window to the taskbar while it is still invisible,
    ; so a hidden window stays out of view instead of reappearing.
    Restore(hwnd, reveal := true, minimize := false) {
        saved := DllCall("GetPropW", "ptr", hwnd, "str", this.propertyName, "ptr")
        if (!saved)
            return
        ; Keep the marker until the window is restored, so a later Recover() can retry.
        ; The window may be hidden: closed to the tray, or hidden by the app on minimize.
        previous := A_DetectHiddenWindows
        DetectHiddenWindows(true)
        try {
            this.RestoreSaved(hwnd, saved, reveal, minimize)
        } finally {
            DetectHiddenWindows(previous)
        }
    }

    RestoreSaved(hwnd, saved, reveal, minimize) {
        if (reveal)
            this.Reveal(hwnd)
        WinSetExStyle((saved & QuickWindow.ToolWindow) ? ("+" QuickWindow.ToolWindow) : ("-" QuickWindow.ToolWindow), "ahk_id " hwnd)
        WinSetExStyle((saved & QuickWindow.AppWindow) ? ("+" QuickWindow.AppWindow) : ("-" QuickWindow.AppWindow), "ahk_id " hwnd)
        ; Minimize after the taskbar styles are back (a minimized tool window has
        ; no taskbar button) and before the window becomes opaque again.
        if (minimize)
            QuickWindow.MinimizeQuietly(hwnd)
        WinSetExStyle((saved & QuickWindow.ClickThrough) ? ("+" QuickWindow.ClickThrough) : ("-" QuickWindow.ClickThrough), "ahk_id " hwnd)
        if (saved & 0x10000)
            WinSetTransparent((saved >> 8) & 0xff, "ahk_id " hwnd)
        else
            WinSetTransparent("Off", "ahk_id " hwnd)
        WinSetAlwaysOnTop(!!(saved & QuickWindow.Topmost), "ahk_id " hwnd)
        DllCall("RemovePropW", "ptr", hwnd, "str", this.propertyName, "ptr")
    }

    ; Minimizes without activating another window and without the minimize
    ; animation, which could show the transparent window's contents. Asks
    ; asynchronously and waits briefly, so an app that hangs can't block exit.
    ; If it doesn't minimize in time, the caller still makes it opaque: a visible
    ; window is better than one left invisible and click-through.
    static MinimizeQuietly(hwnd, timeoutMs := 1000) {
        flag := Buffer(4, 0)
        NumPut("int", 1, flag)
        ; DWMWA_TRANSITIONS_FORCEDISABLED; fails harmlessly without DWM. It can't
        ; be read back, so it is reset to the default afterwards.
        DllCall("dwmapi\DwmSetWindowAttribute", "ptr", hwnd, "uint", 3, "ptr", flag, "uint", 4)
        DllCall("ShowWindowAsync", "ptr", hwnd, "int", 7) ; SW_SHOWMINNOACTIVE
        start := A_TickCount
        while (!DllCall("IsIconic", "ptr", hwnd) && DllCall("IsWindowVisible", "ptr", hwnd)
                && A_TickCount - start < timeoutMs)
            Sleep(10)
        NumPut("int", 0, flag)
        DllCall("dwmapi\DwmSetWindowAttribute", "ptr", hwnd, "uint", 3, "ptr", flag, "uint", 4)
    }

    ; Puts managed windows back to how they were before hotkit, on exit and after
    ; a crash or reload. A hidden window goes to the taskbar minimized instead of
    ; reappearing; other windows keep their minimized or normal state.
    Recover() {
        previous := A_DetectHiddenWindows
        DetectHiddenWindows(true)
        try {
            for hwnd in this.GetCandidates(true) {
                if (DllCall("GetPropW", "ptr", hwnd, "str", this.propertyName, "ptr")) {
                    ; An app that closed its window to the tray keeps it closed.
                    try this.Restore(hwnd, false, this.IsHidden(hwnd) && DllCall("IsWindowVisible", "ptr", hwnd))
                } else if (this.claimExisting && DllCall("IsWindowVisible", "ptr", hwnd) && this.IsOrphan(hwnd)) {
                    ; Repair styling left by a prior manager before adopting the window.
                    try this.RepairOrphan(hwnd)
                }
            }
        } finally {
            DetectHiddenWindows(previous)
        }
    }

    Clean() {
        idx := 1
        while (idx <= this.windows.Length) {
            if (!WinExist("ahk_id " this.windows[idx])) {
                this.windows.RemoveAt(idx)
                if (this.currentIndex >= idx)
                    this.currentIndex--
            } else if (WinActive("ahk_id " this.windows[idx])) {
                this.currentIndex := idx
                idx++
            } else {
                idx++
            }
        }
        this.currentIndex := this.windows.Length ? Max(1, Min(this.currentIndex, this.windows.Length)) : 0
    }

    IsActive(hwnd) {
        alpha := WinGetTransparent("ahk_id " hwnd)
        return WinActive("ahk_id " hwnd) = hwnd
            && WinGetMinMax("ahk_id " hwnd) != -1
            && (alpha = "" || alpha = 255)
            && !(WinGetExStyle("ahk_id " hwnd) & QuickWindow.ClickThrough)
    }

    Hide(hwnd) {
        WinSetExStyle("+" QuickWindow.ClickThrough, "ahk_id " hwnd)
        WinSetTransparent(0, "ahk_id " hwnd)
    }

    Reveal(hwnd) {
        WinSetExStyle("-" QuickWindow.ClickThrough, "ahk_id " hwnd)
        WinSetTransparent("Off", "ahk_id " hwnd)
        if (WinGetMinMax("ahk_id " hwnd) = -1)
            WinRestore("ahk_id " hwnd)
    }

    ; place: false skips placeOn "show", for a window just placed.
    Activate(idx, place := true) {
        hwnd := this.windows[idx]
        if (place && this.placeOn = "show")
            this.Place(hwnd)
        this.Reveal(hwnd)
        WinActivate("ahk_id " hwnd)
        this.currentIndex := idx
    }

    SetManagedTopmost(enabled) {
        if (!this.alwaysOnTop)
            return
        for hwnd in this.windows {
            try {
                if (WinExist("ahk_id " hwnd))
                    WinSetAlwaysOnTop(enabled, "ahk_id " hwnd)
            }
        }
    }

    ; A failed placement leaves the window where it is: showing it matters more.
    Place(hwnd) {
        try WindowPlacement.Apply(hwnd, this.placement)
        catch as caughtError
            Debugger.Log(this.name ": placement failed: " caughtError.Message)
    }
}
