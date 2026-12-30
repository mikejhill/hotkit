#Requires AutoHotkey v2.0

#Include %A_LineFile%\..\..\Lib\AppUtil.ahk
#Include %A_LineFile%\..\..\Lib\WindowsProcessSnapshot.ahk

; Generic launch / focus / send actions. Which apps exist is user config:
;
;   "apps": {
;     "notes": {
;       "name": "Notepad",                    // toast label
;       "run": "notepad.exe",                 // command line passed to Run
;       "match": "ahk_exe notepad.exe",       // WinTitle (RegEx title match mode)
;       "options": "",                        // Run options: Min, Max, Hide
;       "exe": "notepad.exe",                 // process name, for app.quit / app.toggleRunning / app.send
;       "quitTimeoutMs": 3000                 // how long app.quit waits after asking windows to close
;     }
;   }
;
; app.toggle activates the app's window, minimizes it if already active, or
; launches it when no window exists. app.cycle switches between the app's
; windows (most recent first, then rotating) and launches it when none exist.
; app.quit asks the app's windows to close, then ends its processes if they are
; still running after quitTimeoutMs. app.toggleRunning launches or quits it.
; app.send sends keys while the app runs (optionally to its window), else launches it.
class AppsModule {
    static Name := "apps"
    static Apps := Map()

    static Register(cfg) {
        AppsModule.Apps := cfg.Section("apps")
        reg := (id, fn, desc, params := "") => ActionRegistry.Register(id, fn,
            { module: AppsModule.Name, description: desc, params: params })

        reg("app.toggle", (id) => AppsModule.Toggle(id), "Focus, minimize, or launch an app", "app id")
        reg("app.cycle", (id) => AppsModule.Toggle(id, true), "Switch between an app's windows, or launch it", "app id")
        reg("app.launch", (id) => AppsModule.Launch(id), "Launch an app", "app id")
        reg("app.quit", (id) => AppsModule.Quit(id), "Quit an app: close its windows, then end its process if it is still running", "app id")
        reg("app.toggleRunning", (id) => AppsModule.ToggleRunning(id), "Launch an app, or quit it if it is running", "app id")
        reg("app.send", (id, keys, focus := false) => AppsModule.SendKeys(id, keys, focus),
            "Send keystrokes while an app is running (to its window if focus is true), or launch it", "app id, keys, [focus]")
        reg("run", (command, options := "", workingDir := "") => Run(Paths.Expand(command), Paths.Expand(workingDir), options),
            "Run a command line", "command, [options], [workingDir]")
        reg("run.wait", (command, options := "", workingDir := "") => RunWait(Paths.Expand(command), Paths.Expand(workingDir), options),
            "Run a command line and wait for it", "command, [options], [workingDir]")
            ; Schedules use this instead, to log what the program printed.
            .capture := (onOutput, command, options := "", workingDir := "") => ProgramOutput.Run(Paths.Expand(command), options, Paths.Expand(workingDir), onOutput)
        reg("send", (keys) => Send(keys), "Send keystrokes (AutoHotkey Send syntax)", "keys")
        reg("sendText", (text) => SendText(text), "Type literal text", "text")
        reg("hotkey.trigger", (hk) => AppUtil.RunHotkey(hk), "Trigger another hotkey by its notation", "hotkey")
    }

    static Start(cfg) {
        FocusHistory.Start()
    }

    static Get(id) {
        if !AppsModule.Apps.Has(id)
            throw ValueError("Unknown app '" id "'. Define it under `"apps`" in your config.")
        app := AppsModule.Apps[id]
        if !(app is Map) || !app.Has("run")
            throw ValueError("App '" id "' needs a `"run`" command.")
        return app
    }

    static Toggle(id, cycle := false) {
        app := AppsModule.Get(id)
        match := MapGet(app, "match", "")
        if (match = "")
            return AppsModule.Launch(id)
        options := MapGet(app, "options", "")
        AppUtil.OpenApp(MapGet(app, "name", id), Paths.Expand(app["run"]), match, options != "" ? options : unset, cycle)
    }

    static Launch(id) {
        app := AppsModule.Get(id)
        options := MapGet(app, "options", "")
        AppUtil.LaunchApp(MapGet(app, "name", id), Paths.Expand(app["run"]), options != "" ? options : unset)
    }

    ; The app's process name, required by the actions that check whether it runs.
    static Exe(id) {
        exe := MapGet(AppsModule.Get(id), "exe", "")
        if (exe = "")
            throw ValueError("App '" id "' needs an `"exe`" (process name) for this action.")
        return exe
    }

    ; How long app.quit waits for the app to exit on its own before ending it.
    static QuitTimeout(app) {
        t := MapGet(app, "quitTimeoutMs", 3000)
        return (IsNumber(t) && t >= 0) ? Integer(t) : 3000
    }

    static IsRunning(id) => AppsModule.SessionPids(AppsModule.Exe(id)).Length > 0

    ; Ids of this app's processes in the current Windows session (not other signed-in
    ; users'), never Hotkit's own process.
    static SessionPids(exe) {
        self := DllCall("Kernel32\GetCurrentProcessId", "UInt")
        own := AppsModule.SessionId(self)
        out := []
        for pid in AppsModule.MatchingPids(WindowsProcessSnapshot.List(), exe)
            if (pid != self && AppsModule.SessionId(pid) = own)
                out.Push(pid)
        return out
    }

    static SessionId(pid) {
        sid := 0
        if !DllCall("Kernel32\ProcessIdToSessionId", "UInt", pid, "UInt*", &sid)
            return -1
        return sid
    }

    static ToggleRunning(id) {
        if AppsModule.IsRunning(id)
            AppsModule.Quit(id)
        else
            AppsModule.Launch(id)
    }

    static Quit(id) {
        app := AppsModule.Get(id)
        exe := AppsModule.Exe(id)
        name := MapGet(app, "name", id)
        pids := AppsModule.SessionPids(exe)
        if !pids.Length {
            Toast.ShowToast(, name, "Not Running")
            return
        }
        Toast.ShowToast(, "Quitting:", name)
        timeout := AppsModule.QuitTimeout(app)
        started := Map()
        for pid in pids
            started[pid] := AppsModule.CreationTime(pid)
        if (timeout = 0)
            return AppsModule.EndSurvivors(pids, exe, started)
        for hwnd in AppsModule.ProcessWindows(pids)
            try PostMessage(0x0010, 0, 0, , "ahk_id " hwnd)  ; WM_CLOSE, without waiting on the window
        ; Check back later instead of blocking other hotkeys while the app shuts down.
        ; Only the processes seen now are ended, so an instance started meanwhile survives.
        SetTimer(() => AppsModule.EndSurvivors(pids, exe, started), -timeout)
    }

    ; Pure: ids of the processes in a snapshot ({ Pid, Name } items) named exe, ignoring case.
    static MatchingPids(processes, exe) {
        pids := []
        for p in processes
            if (StrLower(p.Name) = StrLower(exe))
                pids.Push(p.Pid)
        return pids
    }

    ; Pure: which of the original pids still run under the same name in a new snapshot.
    static Survivors(processes, pids, exe) {
        current := Map()
        for pid in AppsModule.MatchingPids(processes, exe)
            current[pid] := true
        out := []
        for pid in pids
            if current.Has(pid)
                out.Push(pid)
        return out
    }

    ; Visible top-level windows owned by any of these processes.
    static ProcessWindows(pids) {
        wanted := Map()
        for pid in pids
            wanted[pid] := true
        out := []
        for hwnd in WinGetList() {
            try pid := WinGetPID("ahk_id " hwnd)
            catch
                continue
            if wanted.Has(pid) && DllCall("user32\IsWindowVisible", "ptr", hwnd, "int")
                out.Push(hwnd)
        }
        return out
    }

    ; Ends each of the original processes that is still running. A process whose id was
    ; reused (its creation time changed) is left alone. Returns how many were ended.
    static EndSurvivors(pids, exe, started) {
        ended := 0
        for pid in AppsModule.Survivors(WindowsProcessSnapshot.List(), pids, exe)
            if AppsModule.EndIfStartedAt(pid, started[pid])
                ended++
        return ended
    }

    ; A process's creation time (FILETIME as an integer), or 0 when it can't be read.
    static CreationTime(pid) {
        h := DllCall("Kernel32\OpenProcess", "UInt", 0x1000, "Int", 0, "UInt", pid, "Ptr")  ; PROCESS_QUERY_LIMITED_INFORMATION
        if !h
            return 0
        try return AppsModule.HandleCreationTime(h)
        finally DllCall("Kernel32\CloseHandle", "Ptr", h)
    }

    static HandleCreationTime(h) {
        times := Buffer(32, 0)
        if !DllCall("Kernel32\GetProcessTimes", "Ptr", h, "Ptr", times, "Ptr", times.Ptr + 8, "Ptr", times.Ptr + 16, "Ptr", times.Ptr + 24)
            return 0
        return NumGet(times, 0, "Int64")
    }

    ; Ends the process only if it is still the one created at `created`, checking and
    ; ending through one handle so a reused id can't slip in between.
    static EndIfStartedAt(pid, created) {
        if !created
            return false
        h := DllCall("Kernel32\OpenProcess", "UInt", 0x1001, "Int", 0, "UInt", pid, "Ptr")  ; TERMINATE | QUERY_LIMITED_INFORMATION
        if !h
            return false
        try {
            if (AppsModule.HandleCreationTime(h) != created)
                return false
            return !!DllCall("Kernel32\TerminateProcess", "Ptr", h, "UInt", 0)
        } finally DllCall("Kernel32\CloseHandle", "Ptr", h)
    }

    static SendKeys(id, keys, focus := false) {
        app := AppsModule.Get(id)
        if !AppsModule.IsRunning(id)
            return AppsModule.Launch(id)
        if (focus) {
            match := MapGet(app, "match", "")
            if (match = "")
                throw ValueError("App '" id "' needs a `"match`" to send keys to its window.")
            ; Only windows of the app's own process, even if match is broad.
            own := Map()
            for hwnd in AppsModule.ProcessWindows(AppsModule.SessionPids(AppsModule.Exe(id)))
                own[hwnd] := true
            windows := []
            for hwnd in AppUtil.Windows(match)
                if own.Has(hwnd)
                    windows.Push(hwnd)
            if !windows.Length
                return
            hwnd := FocusHistory.MostRecent(windows, FocusHistory.Seq)
            WinActivate(hwnd)
            if !WinWaitActive("ahk_id " hwnd, , 1)
                return
        }
        Send(keys)
    }
}
