#Requires AutoHotkey v2.0

; Looks for a newer hotkit release on GitHub and installs it into the git
; checkout hotkit runs from. Config:
;
;   "settings": {
;     "updates": {
;       "check": true,                    ; look for new releases (default true)
;       "apply": "manual",                ; "manual": tray › Update to vX.Y.Z
;                                         ; "auto": install and reload once you're idle
;       "intervalHours": 6,               ; how often to look (default 6, at most 720)
;       "repository": "mikejhill/hotkit"  ; GitHub owner/name to follow
;     }
;   }
;
; Installing fetches the release tag and fast-forwards the checkout to it. It
; refuses when the checkout has uncommitted changes, is not on a branch, or has
; commits the release doesn't have. hotkit then restarts itself.
;
; What the user asked for (a check, an install) is followed from start to end
; in the update window (Ui/UpdateWindow). Work hotkit starts on its own only
; shows a toast.
class Updates {
    static DefaultRepository := "mikejhill/hotkit"
    static Version := ""            ; running version (set by App)
    static RepoDir := ""            ; checkout to update (set by App)
    static OnRestart := ""          ; fn() that restarts hotkit (set by App)
    static Settings := ""
    static Available := ""          ; { version, tag, url } of a newer release, or ""
    static Busy := false
    static FirstCheckMs := 60000
    static IdleMs := 120000
    static Fetcher := ""            ; tests: (url, done) => done(status, text, error)
    static GitRunner := ""          ; tests: (args) => { exit, out }
    static Toaster := ""            ; tests: (options, lines*) => ...
    static Window := ""             ; tests: stands in for UpdateWindow
    static Opener := ""             ; tests: (url) => ...
    static UpdatedNote := ""        ; { options, title, body } after an update, shown by App
    static _checking := false
    static _manual := false         ; the user is waiting for the check in progress
    static _auto := false           ; nobody is waiting for the install in progress
    static _installed := ""         ; version installed on disk, waiting for the restart
    static _failed := ""            ; version the failure in the window is about
    static _releasePage := ""       ; what the window's Open Release Page opens
    static _notified := ""
    static _autoFailed := ""
    static _autoTimer := ""
    static _restartTimer := () => Updates._RestartWhenIdle()
    static _menu := ""
    static _menuItem := ""

    ; Reads settings.updates. Returns { check, apply, intervalHours,
    ; repository, problems }; invalid values fall back to their defaults.
    static ReadSettings(cfg) {
        s := cfg.Section("settings.updates")
        out := { check: !!MapGet(s, "check", true), apply: "manual", intervalHours: 6,
            repository: Updates.DefaultRepository, problems: [] }
        apply := MapGet(s, "apply", "manual")
        if (!IsObject(apply) && (apply = "manual" || apply = "auto"))
            out.apply := StrLower(apply)
        else
            out.problems.Push('settings.updates.apply: use "manual" or "auto"; using "manual".')
        hours := MapGet(s, "intervalHours", 6)
        if (IsNumber(hours) && hours >= 1 && hours <= 720)
            out.intervalHours := hours
        else
            out.problems.Push("settings.updates.intervalHours: use a number of hours from 1 to 720; using 6.")
        repo := MapGet(s, "repository", Updates.DefaultRepository)
        if (!IsObject(repo) && RegExMatch(repo, "^[\w.-]+/[\w.-]+$"))
            out.repository := repo
        else
            out.problems.Push('settings.updates.repository: use "owner/name"; using "' Updates.DefaultRepository '".')
        return out
    }

    ; Pure: [major, minor, patch] from "1.2.3" or "v1.2.3", or "" for anything
    ; else (including pre-release versions).
    static ParseVersion(text) {
        if (IsObject(text) || !RegExMatch(text, "^v?(\d+)\.(\d+)\.(\d+)$", &m))
            return ""
        return [Integer(m[1]), Integer(m[2]), Integer(m[3])]
    }

    ; Pure: -1, 0 or 1 as version a is older than, equal to or newer than b.
    static Compare(a, b) {
        pa := Updates.ParseVersion(a), pb := Updates.ParseVersion(b)
        if (pa = "" || pb = "")
            throw ValueError("Not a version: " (pa = "" ? a : b))
        loop 3 {
            if (pa[A_Index] != pb[A_Index])
                return pa[A_Index] > pb[A_Index] ? 1 : -1
        }
        return 0
    }

    ; Pure: { version, tag, url } from a GitHub "latest release" response, or
    ; "" for a draft, pre-release or tag that isn't vX.Y.Z.
    static ParseRelease(text) {
        data := Config.Normalize(JSON.Parse(text))
        if !(data is Map)
            throw ValueError("Unexpected response from GitHub.")
        tag := MapGet(data, "tag_name", "")
        if (MapGet(data, "draft", false) || MapGet(data, "prerelease", false) || Updates.ParseVersion(tag) = "")
            return ""
        return { version: LTrim(tag, "v"), tag: tag, url: MapGet(data, "html_url", "") }
    }

    ; Pure: the tray item's text.
    static MenuText(available, busy) {
        if (available = "")
            return "Check for &Updates"
        return busy ? "Updating to v" available.version "…" : "&Update to v" available.version
    }

    ; Pure: tray tooltip status.
    static Status(available) => available = "" ? "" : "v" available.version " available"

    ; ---------------- Running app                    ------------------------------

    static Configure(cfg, problems) {
        Updates.Settings := Updates.ReadSettings(cfg)
        for p in Updates.Settings.problems
            problems.Push(p)
    }

    ; Adds the tray item before the item named `before` and starts checking.
    static Start(trayMenu, before) {
        Updates._menu := trayMenu
        Updates._menuItem := Updates.MenuText("", false)
        try trayMenu.Insert(before, Updates._menuItem, (*) => Updates.Install())
        from := EnvGet("HOTKIT_UPDATED_FROM")
        if (from != "") {
            EnvSet("HOTKIT_UPDATED_FROM")
            Updates.UpdatedNote := { options: { fadeDelay: 6000 }, title: "Updated Hotkit to " Updates.Version, body: "From " from }
            StatusLog.Info("updated from " from " to " Updates.Version)
        }
        if (Updates.Settings.check) {
            SetTimer(() => Updates.Check(), -Updates.FirstCheckMs)
            SetTimer(() => Updates.Check(), Round(Updates.Settings.intervalHours * 3600000))
        }
    }

    ; Asks GitHub for the latest release. manual: follow the check in the update
    ; window, also when one is already in progress, and report any result.
    static Check(manual := false) {
        if (Updates._installed != "") {
            if (manual)
                Updates._ShowWindow("installed", Updates._installed, true)
            return  ; the restarted Hotkit checks again
        }
        if (manual) {
            if (Updates.Busy)
                return Updates._ShowWindow("installing", Updates.Available.version, true)
            Updates._manual := true
            Updates._ShowWindow("checking", , true)
        }
        if (Updates._checking || Updates.Busy)
            return
        Updates._checking := true
        url := "https://api.github.com/repos/" Updates.Settings.repository "/releases/latest"
        fetch := Updates.Fetcher != "" ? Updates.Fetcher : ObjBindMethod(Updates, "HttpGet")
        fetch.Call(url, (status, text, error) => Updates._OnChecked(status, text, error))
    }

    static _OnChecked(status, text, error) {
        Updates._checking := false
        manual := Updates._manual
        Updates._manual := false
        if (Updates.Busy)
            return  ; an install started meanwhile
        release := ""
        if (error = "" && status != 200)
            error := status = 404 ? "No releases found for " Updates.Settings.repository "." : "GitHub answered " status "."
        if (error = "") {
            try {
                release := Updates.ParseRelease(text)
            } catch as e {
                error := e.Message
            }
        }
        if (error != "") {
            StatusLog.Warn("update check failed: " error)
            if (manual)
                Updates._ShowWindow("checkFailed", error)
            return
        }
        if (release = "" || Updates.Compare(release.version, Updates.Version) <= 0) {
            Updates._SetAvailable("")
            if (manual || Updates._Offering())  ; an open offer is out of date
                Updates._ShowWindow("current")
            return
        }
        isNew := Updates.Available = "" || Updates.Available.version != release.version
        Updates._SetAvailable(release)
        if (isNew)
            StatusLog.Info("update available: " release.version)
        ; Offered in the window: to someone who asked, or in place of an older offer.
        outdated := Updates._Offering() || (Updates._Window().IsOpen() && Updates._Window().State = "current")
        if (manual || (isNew && outdated)) {
            Updates._notified := release.version
            Updates._ShowWindow("available", release.version)
            return
        }
        if Updates._InstallsItself() {
            Updates._StartAutoInstall()
            return
        }
        if (Updates._notified != release.version) {
            Updates._notified := release.version
            Updates._Toast({ fadeDelay: 10000, onClick: () => Updates.Offer() }, "Hotkit " release.version " Is Available",
                "Click here or use the tray menu to update")
        }
    }

    ; Opens the update window on the available release. A toast can appear under
    ; the pointer, so clicking it only offers the update.
    static Offer() {
        if (Updates.Available = "" || Updates.Busy || Updates._installed != "")
            return Updates.Check(true)
        Updates._ShowWindow("available", Updates.Available.version, true)
    }

    ; The update window's main button.
    static OnWindowAction(state) {
        switch state {
            case "checkFailed":
                Updates.Check(true)
            case "available":
                Updates.Install()
            case "installed":
                if (Updates.OnRestart != "")
                    Updates.OnRestart.Call()
            case "installFailed":
                if (Updates.Available = "" || Updates.Available.version != Updates._failed)
                    return Updates.Offer()  ; not the release the window is about
                if (Updates._releasePage = "")
                    return Updates.Install()
                try {
                    (Updates.Opener != "" ? Updates.Opener : Run).Call(Updates._releasePage)
                } catch as e {
                    Updates._ShowWindow("installFailed", "Couldn't open " Updates._releasePage ": " e.Message)
                    return
                }
                Updates._Window().Close()
        }
    }

    ; Closing the window lets a check go on in the background: it then only
    ; reports a new release, in a toast. Later in auto mode means once idle.
    static OnWindowClosed(state) {
        if (state = "checking")
            Updates._manual := false
        if (state = "available" && Updates._InstallsItself())
            Updates._StartAutoInstall()
    }

    ; Whether auto mode installs the available release by itself.
    static _InstallsItself() => Updates.Available != "" && Updates.Settings.apply = "auto"
        && Updates._autoFailed != Updates.Available.version

    static _SetAvailable(release) {
        Updates.Available := release
        Updates._RefreshMenu()
        Tray.RefreshTip()
    }

    ; Auto mode installs only after IdleMs without keyboard or mouse input, so
    ; the restart doesn't interrupt typing.
    static _StartAutoInstall() {
        if (Updates._autoTimer != "")
            return
        Updates._autoTimer := () => Updates._AutoTick()
        SetTimer(Updates._autoTimer, 30000)
        Updates._AutoTick()
    }

    static _AutoTick() {
        if !Updates._InstallsItself() {  ; the release changed while waiting
            if (Updates._autoTimer != "")
                SetTimer(Updates._autoTimer, 0)
            Updates._autoTimer := ""
            return
        }
        if (A_TimeIdle < Updates.IdleMs || Updates.Busy || Updates._manual || Updates._Offering())
            return
        SetTimer(Updates._autoTimer, 0)
        Updates._autoTimer := ""
        Updates.Install(true)
    }

    static _RestartWhenIdle() {
        if (A_TimeIdle < Updates.IdleMs) {
            SetTimer(Updates._restartTimer, -15000)
            return
        }
        if (Updates.OnRestart != "")
            Updates.OnRestart.Call()
    }

    ; The tray item, app.update, and Install Now: installs the available
    ; release, or checks for one when none is known yet.
    static Install(auto := false) {
        if (Updates._installed != "") {
            if (!auto && Updates.OnRestart != "")
                Updates.OnRestart.Call()
            return
        }
        release := Updates.Available
        if (release = "") {
            if (!auto)
                Updates.Check(true)
            return
        }
        if (!auto) {
            Updates._auto := false  ; also takes over an automatic install in progress
            Updates._ShowWindow("installing", release.version, true)
        }
        if (Updates.Busy)
            return
        Updates.Busy := true
        Updates._auto := auto
        Updates._RefreshMenu()
        StatusLog.Info("updating to " release.version)
        result := Updates.Apply(release)
        Updates.Busy := false
        if (result.ok) {
            Updates._installed := release.version
            StatusLog.Info("updated to " release.version ", restarting")
            EnvSet("HOTKIT_UPDATED_FROM", Updates.Version)
            if (Updates._auto) {
                if Updates._Following()
                    Updates._ShowWindow("installed", release.version)
                Updates._RestartWhenIdle()  ; input may have resumed during the download
            }
            else if (Updates.OnRestart != "")
                Updates.OnRestart.Call()
            return
        }
        Updates._RefreshMenu()
        StatusLog.Warn("update to " release.version " failed: " result.message)
        if (auto)
            Updates._autoFailed := release.version
        if (Updates._auto && !Updates._Following()) {
            Updates._Toast({ color: "FF6060", fadeDelay: 8000 }, "Couldn't Update to v" release.version ":", result.message)
            return
        }
        Updates._failed := release.version
        Updates._releasePage := result.notGit ? release.url : ""
        Updates._ShowWindow("installFailed", result.message)
    }

    ; Fast-forwards the checkout to the release tag. Returns { ok, message,
    ; notGit }; nothing is changed unless every check passes.
    static Apply(release) {
        fail := (message, notGit := false) => { ok: false, message: message, notGit: notGit }
        r := Updates.Git("rev-parse --show-toplevel")
        if (r.exit = 9009)
            return fail("Git isn't installed or isn't on PATH.", true)
        problem := Updates.CheckoutProblem(r, Updates.RepoDir)
        if (problem != "")
            return fail(problem.message, problem.notGit)
        r := Updates.Git("status --porcelain --untracked-files=no")
        if (r.exit != 0)
            return fail("git status failed: " Updates.Detail(r))
        if (r.out != "")
            return fail("The Hotkit folder has uncommitted changes.")
        r := Updates.Git("symbolic-ref -q HEAD")
        if (r.exit != 0)
            return fail("The Hotkit folder isn't on a branch.")
        headRef := Updates.LastLine(r.out)
        tag := release.tag
        ref := '"refs/tags/' tag '"'
        r := Updates.Git('fetch --no-tags "https://github.com/' Updates.Settings.repository '.git" "refs/tags/' tag ':refs/tags/' tag '"')
        if (r.exit != 0)
            return fail("Couldn't download " tag ": " Updates.Detail(r))
        if (Updates.Git("merge-base --is-ancestor HEAD " ref).exit != 0) {
            ; Case-sensitive: git ref names are, and "Main" isn't main.
            return fail(Updates.NotFastForwardMessage(headRef, tag))
        }
        r := Updates.Git("merge --ff-only " ref)
        if (r.exit != 0)
            return fail("git merge failed: " Updates.Detail(r))
        return { ok: true, message: "", notGit: false }
    }

    ; Why `git rev-parse --show-toplevel` (result r) doesn't confirm that
    ; repoDir is its own checkout: { message, notGit }, or "" when it does.
    ; Git may report a junction, subst drive, or short name by its real path.
    static CheckoutProblem(r, repoDir) {
        mismatch := (root, extra := "") => { notGit: true, message: "Hotkit runs from " repoDir
            ", but git says that folder belongs to the checkout at " root extra "." }
        if (r.exit != 0) {
            text := (r.HasProp("err") ? r.err "`n" : "") r.out
            ; Through the line's last quote: the path itself may hold one.
            if (RegExMatch(text, "m)dubious ownership in repository at '(.+)'\s*$", &m)) {
                if (!Updates.SamePath(m[1], repoDir))
                    return mismatch(m[1], ", which git doesn't trust")
                return { notGit: false, message: "Git can't confirm you own the Hotkit folder (an elevated clone or a drive "
                    "without owners). To trust it, run in PowerShell: "
                    "git config --global --add safe.directory " Updates.PowerShellLiteral(m[1]) }
            }
            detail := Updates.Detail(r)
            return { notGit: true, message: "Git can't use the Hotkit folder " repoDir
                (detail != "" ? ": " detail : " (exit code " r.exit ").") }
        }
        root := Updates.LastLine(r.out)
        return Updates.SamePath(root, repoDir) ? "" : mismatch(root)
    }

    ; Whether two paths name the same folder, after resolving aliases. No
    ; Paths.Normalize: real folder names may contain %, which it expands.
    static SamePath(a, b) {
        return a != "" && Updates._Canon(a) = Updates._Canon(b)
    }

    static _Canon(p) {
        p := StrReplace(p, "/", "\")
        if (RegExMatch(p, "^[A-Za-z]:$"))
            p .= "\"  ; "R:" alone would mean R:'s current directory
        return RTrim(StrReplace(Paths.RealPath(p), "/", "\"), "\")
    }

    ; Pure: s as a PowerShell single-quoted literal (spaces and $ stay
    ; literal; every quote PowerShell treats as single, typographic too, doubles).
    static PowerShellLiteral(s) {
        for q in ["'", Chr(0x2018), Chr(0x2019), Chr(0x201A), Chr(0x201B)]
            s := StrReplace(s, q, q q)
        return "'" s "'"
    }

    ; Pure: what went wrong in a git result: its last fatal:/error: line
    ; (trace output can follow it), else the last line of stderr, else stdout.
    static Detail(r) {
        text := (r.HasProp("err") && Trim(r.err) != "") ? r.err : r.out
        pos := 1, found := ""
        while (pos := RegExMatch(text, "m)^(?:fatal|error): .*$", &m, pos))
            found := Trim(m[0]), pos += m.Len
        return found != "" ? found : Updates.LastLine(text)
    }

    ; Why HEAD can't fast-forward to the release, and what to do about it.
    ; Typical cause: a feature branch left checked out, often a squash-merged
    ; one whose commits never appear in the release history.
    static NotFastForwardMessage(headRef, tag) {
        ref := '"refs/tags/' tag '"'
        ; Case-sensitive: git ref names are, and "Main" isn't main.
        if (SubStr(headRef, 1, 11) == "refs/heads/" && headRef !== "refs/heads/main") {
            branch := SubStr(headRef, 12)
            if (Updates.Git("merge-base --is-ancestor refs/heads/main " ref).exit = 0)
                return "Hotkit is on the " branch " branch. Switch to main to update; " branch " keeps its commits."
            return "Hotkit is on the " branch " branch, which has commits that " tag " doesn't have. Rebase them onto " tag " to update."
        }
        if (Updates.Git("merge-base --is-ancestor " ref " HEAD").exit = 0)
            return "Hotkit's branch already has everything in " tag ", plus newer commits."
        return "Hotkit's branch has commits that " tag " doesn't have. Rebase them onto " tag " to update."
    }

    ; Pure: last non-empty line of command output.
    static LastLine(text) {
        lines := StrSplit(Trim(text, " `t`r`n"), "`n", "`r")
        return lines.Length ? Trim(lines[lines.Length]) : ""
    }

    ; Runs git in the checkout without a window; returns { exit, out, err }
    ; with stdout and stderr apart, so warnings never read as command output.
    static Git(args) {
        if (Updates.GitRunner != "")
            return Updates.GitRunner.Call(args)
        base := A_Temp "\hotkit-git-" ProcessExist() "-" A_TickCount
        outFile := base ".out.txt", errFile := base ".err.txt"
        cmd := A_ComSpec ' /c set "GIT_TERMINAL_PROMPT=0" && git -C "' Updates.RepoDir '" ' args
            . ' > "' outFile '" 2> "' errFile '"'
        try {
            code := RunWait(cmd, Updates.RepoDir, "Hide")
        } catch as e {
            return { exit: -1, out: "", err: e.Message }
        }
        out := "", err := ""
        try out := FileRead(outFile, "UTF-8")
        try err := FileRead(errFile, "UTF-8")
        try FileDelete(outFile)
        try FileDelete(errFile)
        return { exit: code, out: Trim(out, " `t`r`n"), err: Trim(err, " `t`r`n") }
    }

    ; GETs url without blocking; calls done(status, text, error) once.
    static HttpGet(url, done) {
        try {
            req := ComObject("WinHttp.WinHttpRequest.5.1")
            req.Open("GET", url, true)
            req.SetRequestHeader("User-Agent", "hotkit/" Updates.Version)
            req.SetRequestHeader("Accept", "application/vnd.github+json")
            req.Send()
        } catch as e {
            return done.Call(0, "", Updates._ComMessage(e))
        }
        start := A_TickCount
        Poll() {
            try {
                finished := req.WaitForResponse(0)
            } catch as e {
                SetTimer(Poll, 0)
                return done.Call(0, "", Updates._ComMessage(e))
            }
            if (finished) {
                SetTimer(Poll, 0)
                status := 0, text := ""
                try {
                    status := req.Status
                    text := req.ResponseText
                }
                return done.Call(status, text, "")
            }
            if (A_TickCount - start > 30000) {
                SetTimer(Poll, 0)
                try req.Abort()
                return done.Call(0, "", "GitHub didn't answer within 30 seconds.")
            }
        }
        SetTimer(Poll, 250)
    }

    static _Toast(options, lines*) {
        if (Updates.Toaster != "")
            return Updates.Toaster.Call(options, lines*)
        Toast.ShowToast(options, lines*)
    }

    static _Window() => Updates.Window != "" ? Updates.Window : UpdateWindow

    ; Whether the window is open and waiting for Install Now or Later.
    static _Offering() => Updates._Window().IsOpen() && Updates._Window().State = "available"

    ; Whether the window is open on the install in progress.
    static _Following() => Updates._Window().IsOpen() && Updates._Window().State = "installing"

    static _ShowWindow(state, detail := "", activate := false) {
        if (state != "checking")
            Updates._manual := false  ; the window no longer waits for a check
        view := UpdateWindow.View(state, Updates.Version, detail, state = "installFailed" && Updates._releasePage != "")
        Updates._Window().Show(state, view, activate)
    }

    static _ComMessage(e) => Trim(RegExReplace(e.Message, "^\(0x[0-9A-Fa-f]+\)\s*"), " `t`r`n")

    static _RefreshMenu() {
        if (Updates._menu = "")
            return
        text := Updates.MenuText(Updates.Available, Updates.Busy)
        try {
            if (text != Updates._menuItem) {
                Updates._menu.Rename(Updates._menuItem, text)
                Updates._menuItem := text
            }
            if (Updates.Busy)
                Updates._menu.Disable(text)
            else
                Updates._menu.Enable(text)
        }
    }
}
