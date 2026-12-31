#Requires AutoHotkey v2.0

; Stands in for UpdateWindow: records what it was asked to show.
class Updates_FakeWindow {
    State := "", Open := false, Shown := [], Views := [], Activated := []
    IsOpen() => this.Open
    Show(state, view, activate := false) {
        this.State := state, this.Open := true
        this.Shown.Push(state), this.Views.Push(view), this.Activated.Push(activate)
    }
    Close() {
        this.Open := false
        Updates.OnWindowClosed(this.State)
    }
    Last => this.Views[this.Views.Length]
    Trail {
        get {
            out := ""
            for state in this.Shown
                out .= (A_Index = 1 ? "" : " ") state
            return out
        }
    }
}

class Updates_Tests {
    static Window := ""
    static Toasts := []
    static ToastOptions := []
    static GitCalls := []
    static Restarts := 0

    static Setup() {
        StatusLog.Path := A_Temp "\hotkit-updates-" A_TickCount ".log"
        Updates_Tests.Toasts := []
        Updates_Tests.ToastOptions := []
        Updates_Tests.GitCalls := []
        Updates_Tests.Restarts := 0
        Updates_Tests.Window := Updates.Window := Updates_FakeWindow()
        Updates._manual := false
        Updates._installed := ""
        Updates._failed := ""
        Updates._auto := false
        Updates._releasePage := ""
        Updates.Version := "1.4.2"
        Updates.RepoDir := "C:\hotkit"
        Updates.Settings := Updates.ReadSettings(Config.FromText("{}"))
        Updates.Available := ""
        Updates.Busy := false
        Updates._checking := false
        Updates._notified := ""
        Updates._autoFailed := ""
        Updates.Toaster := (options, lines*) => (Updates_Tests.ToastOptions.Push(options),
            Updates_Tests.Toasts.Push(Updates_Tests.Join(lines)))
        Updates.OnRestart := () => Updates_Tests.Restarts++
    }

    static Teardown() {
        if (Updates._autoTimer != "")
            SetTimer(Updates._autoTimer, 0)
        Updates._autoTimer := ""
        SetTimer(Updates._restartTimer, 0)
        Updates.Toaster := ""
        Updates.Window := ""
        Updates.Opener := ""
        Updates.GitRunner := ""
        Updates.Fetcher := ""
        Updates.OnRestart := ""
        Updates.Available := ""
        EnvSet("HOTKIT_UPDATED_FROM")
        try FileDelete(StatusLog.Path)
        StatusLog.Path := ""
    }

    static Join(lines) {
        out := ""
        for line in lines
            out .= (A_Index = 1 ? "" : " ") line
        return out
    }

    static Release(tag, extra := "") => '{ "tag_name": "' tag '", "html_url": "https://example.test/' tag '"' extra ' }'

    ; Answers every check with the given status and body.
    static Respond(status, text, error := "") {
        Updates.Fetcher := (url, done) => done.Call(status, text, error)
    }

    ; Fake git: answers maps a command prefix to { exit, out }; anything else
    ; succeeds with no output. The checkout's own root is reported by default.
    static FakeGit(answers := "") {
        answers := answers is Map ? answers : Map()
        if (!answers.Has("rev-parse"))
            answers["rev-parse"] := { exit: 0, out: "C:/hotkit" }
        if (!answers.Has("symbolic-ref"))
            answers["symbolic-ref"] := { exit: 0, out: "refs/heads/main" }
        Updates.GitRunner := (args) => Updates_Tests._Git(answers, args)
    }

    static _Git(answers, args) {
        Updates_Tests.GitCalls.Push(args)
        for prefix, result in answers {
            if (SubStr(args, 1, StrLen(prefix)) = prefix)
                return result
        }
        return { exit: 0, out: "" }
    }

    static Test_DefaultSettings() {
        s := Updates.ReadSettings(Config.FromText("{}"))
        Assert.True(s.check)
        Assert.Equal("manual", s.apply)
        Assert.Equal(6, s.intervalHours)
        Assert.Equal("mikejhill/hotkit", s.repository)
        Assert.Equal(0, s.problems.Length)
    }

    static Test_CustomSettings() {
        s := Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "check": false, "apply": "Auto", '
            '"intervalHours": 1.5, "repository": "someone/fork" } } }'))
        Assert.False(s.check)
        Assert.Equal("auto", s.apply)
        Assert.Equal(1.5, s.intervalHours)
        Assert.Equal("someone/fork", s.repository)
        Assert.Equal(0, s.problems.Length)
    }

    static Test_InvalidSettingsFallBackWithProblems() {
        s := Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "apply": "always", '
            '"intervalHours": 0, "repository": "not a repo" } } }'))
        Assert.Equal("manual", s.apply)
        Assert.Equal(6, s.intervalHours)
        Assert.Equal("mikejhill/hotkit", s.repository)
        Assert.Equal(3, s.problems.Length)
        Assert.Contains(s.problems[1], "settings.updates.apply")
        Assert.Contains(s.problems[2], "settings.updates.intervalHours")
        Assert.Contains(s.problems[3], "settings.updates.repository")
    }

    static Test_ConfigureAddsProblems() {
        problems := []
        Updates.Configure(Config.FromText('{ "settings": { "updates": { "apply": 3 } } }'), problems)
        Assert.Equal(1, problems.Length)
        Assert.Contains(problems[1], "settings.updates.apply")
    }

    static Test_ParseVersion() {
        Assert.Equal("1,2,3", Updates_Tests.Csv(Updates.ParseVersion("1.2.3")))
        Assert.Equal("10,0,12", Updates_Tests.Csv(Updates.ParseVersion("v10.0.12")))
        for bad in ["1.2", "1.2.3-rc.1", "v1.2.3.4", "", "latest"]
            Assert.Equal("", Updates.ParseVersion(bad), bad)
    }

    static Csv(list) {
        out := ""
        for v in list
            out .= (A_Index = 1 ? "" : ",") v
        return out
    }

    static Test_CompareIsNumericNotTextual() {
        Assert.Equal(1, Updates.Compare("1.10.0", "1.9.9"))
        Assert.Equal(-1, Updates.Compare("v1.9.9", "1.10.0"))
        Assert.Equal(0, Updates.Compare("v2.0.0", "2.0.0"))
        Assert.Equal(1, Updates.Compare("2.0.0", "1.99.99"))
        Assert.Throws(() => Updates.Compare("1.0", "1.0.0"), "Not a version")
    }

    static Test_ParseRelease() {
        r := Updates.ParseRelease(Updates_Tests.Release("v1.5.0"))
        Assert.Equal("1.5.0", r.version)
        Assert.Equal("v1.5.0", r.tag)
        Assert.Equal("https://example.test/v1.5.0", r.url)
        Assert.Equal("", Updates.ParseRelease(Updates_Tests.Release("v1.5.0", ', "prerelease": true')))
        Assert.Equal("", Updates.ParseRelease(Updates_Tests.Release("v1.5.0", ', "draft": true')))
        Assert.Equal("", Updates.ParseRelease(Updates_Tests.Release("nightly")))
        Assert.Throws(() => Updates.ParseRelease("[]"), "Unexpected response")
    }

    static Test_MenuTextAndStatus() {
        r := { version: "1.5.0" }
        Assert.Equal("Check for &Updates", Updates.MenuText("", false))
        Assert.Equal("&Update to v1.5.0", Updates.MenuText(r, false))
        Assert.Equal("Updating to v1.5.0…", Updates.MenuText(r, true))
        Assert.Equal("", Updates.Status(""))
        Assert.Equal("v1.5.0 available", Updates.Status(r))
    }

    static Test_CheckFindsNewerReleaseAndNotifiesOnce() {
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.5.0"))
        Updates.Check()
        Assert.Equal("1.5.0", Updates.Available.version)
        Assert.Equal(1, Updates_Tests.Toasts.Length)
        Assert.Equal("Hotkit 1.5.0 Is Available Click here or use the tray menu to update", Updates_Tests.Toasts[1])
        Updates.Check()
        Assert.Equal(1, Updates_Tests.Toasts.Length, "a scheduled check repeats no toast")
        Updates.Check(true)
        Assert.Equal(1, Updates_Tests.Toasts.Length)
        Assert.Equal("checking available", Updates_Tests.Window.Trail, "a manual check always answers, in the window")
        Assert.Equal("Hotkit 1.5.0 Is Available", Updates_Tests.Window.Last.heading)
        Assert.True(Updates_Tests.Window.Activated[1])
        Assert.False(Updates_Tests.Window.Activated[2], "the result takes no focus")
        Assert.Equal(0, Updates_Tests.GitCalls.Length, "manual mode installs nothing by itself")
    }

    static Test_CheckUsesConfiguredRepository() {
        Updates.Settings := Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "repository": "a/b" } } }'))
        seen := []
        Updates.Fetcher := (url, done) => (seen.Push(url), done.Call(200, Updates_Tests.Release("v1.0.0"), ""))
        Updates.Check()
        Assert.Equal("https://api.github.com/repos/a/b/releases/latest", seen[1])
    }

    static Test_SameOrOlderReleaseIsNotOffered() {
        for tag in ["v1.4.2", "v1.4.1", "v0.9.0"] {
            Updates.Available := { version: "9.9.9" }
            Updates_Tests.Respond(200, Updates_Tests.Release(tag))
            Updates.Check()
            Assert.Equal("", Updates.Available, tag)
        }
        Assert.Equal(0, Updates_Tests.Toasts.Length, "scheduled checks stay quiet")
        Updates.Check(true)
        Assert.Equal("checking current", Updates_Tests.Window.Trail)
        Assert.Equal("You have 1.4.2. There is no newer release.", Updates_Tests.Window.Last.text)
    }

    static Test_FailedCheckIsQuietUnlessManual() {
        Updates_Tests.Respond(0, "", "The server name or address could not be resolved")
        Updates.Check()
        Assert.Equal(0, Updates_Tests.Toasts.Length)
        Assert.Contains(FileRead(StatusLog.Path, "UTF-8"), "[WARN] update check failed: The server name")
        Updates.Check(true)
        Assert.Equal("checking checkFailed", Updates_Tests.Window.Trail)
        Assert.Equal("The server name or address could not be resolved", Updates_Tests.Window.Last.text)
        Updates_Tests.Respond(404, "")
        Updates.Check(true)
        Assert.Equal("No releases found for mikejhill/hotkit.", Updates_Tests.Window.Last.text)
        Updates_Tests.Respond(200, "not json")
        Updates.OnWindowAction("checkFailed")
        Assert.Equal("checkFailed", Updates_Tests.Window.State, "Try Again checks again")
        Assert.Equal(6, Updates_Tests.Window.Shown.Length)
        Assert.Equal(0, Updates_Tests.Toasts.Length)
        Assert.Equal("", Updates.Available)
    }

    static Test_InstallFastForwardsToTagAndRestarts() {
        Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "" }
        Updates_Tests.FakeGit()
        Updates.Install()
        calls := Updates_Tests.GitCalls
        Assert.Equal(6, calls.Length)
        Assert.Equal("rev-parse --show-toplevel", calls[1])
        Assert.Equal("status --porcelain --untracked-files=no", calls[2])
        Assert.Equal("symbolic-ref -q HEAD", calls[3])
        Assert.Equal('fetch --no-tags "https://github.com/mikejhill/hotkit.git" "refs/tags/v1.5.0:refs/tags/v1.5.0"', calls[4])
        Assert.Equal('merge-base --is-ancestor HEAD "refs/tags/v1.5.0"', calls[5])
        Assert.Equal('merge --ff-only "refs/tags/v1.5.0"', calls[6])
        Assert.Equal(1, Updates_Tests.Restarts)
        Assert.Equal("1.4.2", EnvGet("HOTKIT_UPDATED_FROM"), "the new process is told what it replaced")
        Assert.Equal(0, Updates_Tests.Toasts.Length)
    }

    static Test_InstallRefusals() {
        cases := [
            [Map("rev-parse", { exit: 128, out: "fatal: not a git repository" }),
                "Git can't use the Hotkit folder C:\hotkit: fatal: not a git repository", 1],
            [Map("rev-parse", { exit: 128, out: "" }), "Git can't use the Hotkit folder C:\hotkit (exit code 128).", 1],
            [Map("rev-parse", { exit: 128, out: "", err: "fatal: detected dubious ownership in repository at 'C:/hotkit'`n"
                "'C:/hotkit' is owned by:`n`tBUILTIN/Administrators (S-1-5-32-544)" }),
                "Git can't confirm you own the Hotkit folder (an elevated clone or a drive without owners). To trust it, run in PowerShell: "
                "git config --global --add safe.directory 'C:/hotkit'", 1],
            [Map("rev-parse", { exit: 128, out: "", err: "fatal: detected dubious ownership in repository at 'C:/Their Code'" }),
                "Hotkit runs from C:\hotkit, but git says that folder belongs to the checkout at C:/Their Code, "
                "which git doesn't trust.", 1],
            [Map("rev-parse", { exit: 128, out: "", err: "warning: x`nfatal: not a git repository" }),
                "Git can't use the Hotkit folder C:\hotkit: fatal: not a git repository", 1],
            [Map("rev-parse", { exit: 0, out: "C:/elsewhere" }),
                "Hotkit runs from C:\hotkit, but git says that folder belongs to the checkout at C:/elsewhere.", 1],
            [Map("rev-parse", { exit: 9009, out: "'git' is not recognized" }), "Git isn't installed", 1],
            [Map("status", { exit: 0, out: " M src/Main.ahk" }), "uncommitted changes", 2],
            [Map("status", { exit: 128, out: "", err: "fatal: index file corrupt" }), "git status failed: fatal: index file corrupt", 2],
            [Map("symbolic-ref", { exit: 1, out: "" }), "isn't on a branch", 3],
            [Map("fetch", { exit: 128, out: "remote: Not Found`nfatal: couldn't find remote ref" }),
                "Couldn't download v1.5.0: fatal: couldn't find remote ref", 4],
            [Map("merge-base", { exit: 1, out: "" }),
                "Hotkit's branch has commits that v1.5.0 doesn't have. Rebase them onto v1.5.0 to update.", 6],
            [Map("merge-base --is-ancestor HEAD", { exit: 1, out: "" }, 'merge-base --is-ancestor "refs', { exit: 0, out: "" }),
                "Hotkit's branch already has everything in v1.5.0, plus newer commits.", 6],
            [Map("symbolic-ref", { exit: 0, out: "refs/heads/fix/thing" }, "merge-base --is-ancestor HEAD", { exit: 1, out: "" }),
                "Hotkit is on the fix/thing branch. Switch to main to update; fix/thing keeps its commits.", 6],
            [Map("symbolic-ref", { exit: 0, out: "refs/heads/fix/thing" }, "merge-base", { exit: 1, out: "" }),
                "Hotkit is on the fix/thing branch, which has commits that v1.5.0 doesn't have. Rebase them onto v1.5.0 to update.", 6],
            [Map("symbolic-ref", { exit: 0, out: "refs/heads/Main" }, "merge-base", { exit: 1, out: "" }),
                "Hotkit is on the Main branch, which has commits", 6],
            [Map("merge --ff-only", { exit: 128, out: "fatal: Not possible to fast-forward, aborting." }),
                "git merge failed: fatal: Not possible to fast-forward, aborting.", 6],
        ]
        for c in cases {
            Updates_Tests.GitCalls := []
            Updates_Tests.Toasts := []
            Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "" }
            Updates_Tests.FakeGit(c[1])
            Updates.Install(true)
            Assert.Equal(0, Updates_Tests.Restarts, c[2])
            Assert.Equal(c[3], Updates_Tests.GitCalls.Length, c[2] ": stops at the failing step")
            Assert.Equal(1, Updates_Tests.Toasts.Length, c[2])
            Assert.Contains(Updates_Tests.Toasts[1], "Couldn't Update to v1.5.0: ")
            Assert.Contains(Updates_Tests.Toasts[1], c[2])
            Assert.False(Updates.Busy)
        }
        Assert.Equal("", EnvGet("HOTKIT_UPDATED_FROM"))
    }

    static Test_CheckoutIgnoresGitWarnings() {
        r := { exit: 0, out: "C:/hotkit", err: "warning: unable to access 'X:/gitconfig': Invalid argument" }
        Assert.Equal("", Updates.CheckoutProblem(r, "C:\hotkit"))
        Assert.Equal("", Updates.CheckoutProblem({ exit: 0, out: "c:/HOTKIT/" }, "C:\hotkit"), "case and slashes")
    }

    static Test_SamePathTreatsPercentLiterally() {
        Assert.False(Updates.SamePath("C:\hotkit\%HOTKIT_UNSET_VAR%", "C:\hotkit"), "a parent never matches its child")
        Assert.True(Updates.SamePath("C:/hotkit/%X%/", "C:\hotkit\%X%"))
    }

    static Test_SamePathDriveRoot() {
        drive := SubStr(A_WinDir, 1, 2)  ; e.g. C:
        Assert.True(Updates.SamePath(drive, drive "/"), "a bare drive is its root, not its current directory")
    }

    static Test_DetailPrefersGitError() {
        r := { exit: 128, out: "", err: "fatal: not a git repository`n12:00 trace2 atexit elapsed:0.01 code:128" }
        Assert.Equal("fatal: not a git repository", Updates.Detail(r))
        Assert.Equal("last", Updates.Detail({ exit: 1, out: "first`nlast" }))
    }

    static Test_DubiousOwnershipPathWithQuotes() {
        r := { exit: 128, out: "", err: "fatal: detected dubious ownership in repository at 'C:/O'Brien/hotkit'`n"
            "'C:/O'Brien/hotkit' is owned by:`n`tBUILTIN/Administrators (S-1-5-32-544)" }
        p := Updates.CheckoutProblem(r, "C:\O'Brien\hotkit")
        Assert.Contains(p.message, "safe.directory 'C:/O''Brien/hotkit'")
        Assert.Equal("'a''b" Chr(0x2019) Chr(0x2019) "c $d'", Updates.PowerShellLiteral("a'b" Chr(0x2019) "c $d"))
    }

    static Test_CheckoutResolvesJunctions() {
        base := A_Temp "\hotkit-realpath-" ProcessExist() "-" A_TickCount
        DirCreate(base "\real")
        try {
            RunWait(A_ComSpec ' /c mklink /J "' base '\link" "' base '\real"', , "Hide")
            Assert.True(DirExist(base "\link"), "junction created")
            ; Git reports the real folder; hotkit was started through the junction.
            ; RealPath also expands a short-named temp folder, so compare resolved paths.
            real := Paths.RealPath(base "\real")
            Assert.Equal(Paths.Normalize(real), Paths.Normalize(Paths.RealPath(base "\link")))
            SplitPath(Paths.RealPath(base "\link"), &leaf)
            Assert.Equal("real", leaf, "the junction is resolved")
            Assert.Equal("", Updates.CheckoutProblem({ exit: 0, out: StrReplace(real, "\", "/") }, base "\link"))
            Assert.Equal("Z:\missing\dir", Paths.RealPath("Z:/missing/dir"), "unresolvable paths come back as given")
        } finally {
            try DirDelete(base "\link")
            try DirDelete(base, true)
        }
    }

    static Test_InstallWithoutKnownReleaseChecksFirst() {
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.4.2"))
        Updates_Tests.FakeGit()
        Updates.Install()
        Assert.Equal(0, Updates_Tests.GitCalls.Length)
        Assert.Equal("checking current", Updates_Tests.Window.Trail)
    }

    ; A fetcher that answers when Answer.Call(status, text, error) is called.
    static Answer := ""
    static Defer() {
        Updates.Fetcher := (url, done) => Updates_Tests.Answer := done
    }

    static Test_ManualCheckJoinsOneInProgress() {
        Updates_Tests.Defer()
        Updates.Check()
        Updates.Check(true)
        Assert.Equal("checking", Updates_Tests.Window.Trail)
        Updates_Tests.Answer.Call(200, Updates_Tests.Release("v1.4.2"), "")
        Assert.Equal("checking current", Updates_Tests.Window.Trail)
    }

    static Test_ClosingTheWindowLeavesTheCheckInTheBackground() {
        Updates_Tests.Defer()
        Updates.Check(true)
        Updates_Tests.Window.Close()
        Updates_Tests.Answer.Call(200, Updates_Tests.Release("v1.5.0"), "")
        Assert.Equal("checking", Updates_Tests.Window.Trail, "the window stays closed")
        Assert.Equal(1, Updates_Tests.Toasts.Length, "a new release is still announced")
    }

    static Test_ToastClickOffersWithoutInstalling() {
        Updates_Tests.FakeGit()
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.5.0"))
        Updates.Check()
        Updates_Tests.ToastOptions[1].onClick.Call()
        Assert.Equal("available", Updates_Tests.Window.Trail)
        Assert.True(Updates_Tests.Window.Activated[1])
        Assert.Equal(0, Updates_Tests.GitCalls.Length)
        Updates.OnWindowAction("available")
        Assert.Equal("available installing", Updates_Tests.Window.Trail)
        Assert.Equal(1, Updates_Tests.Restarts)
    }

    static Test_OpenOfferFollowsANewerRelease() {
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.5.0"))
        Updates.Check(true)
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.6.0"))
        Updates.Check()
        Assert.Equal("Hotkit 1.6.0 Is Available", Updates_Tests.Window.Last.heading)
        Updates.Check()
        Assert.Equal(3, Updates_Tests.Window.Shown.Length, "an unchanged offer isn't redrawn")
        Assert.Equal(0, Updates_Tests.Toasts.Length)
    }

    static Test_ManualCheckInAutoModeOffersInstead() {
        Updates.Settings := Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "apply": "auto" } } }'))
        Updates_Tests.FakeGit()
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.5.0"))
        Updates.Check(true)
        Assert.Equal("checking available", Updates_Tests.Window.Trail)
        Assert.Equal("", Updates._autoTimer)
        Assert.Equal(0, Updates_Tests.GitCalls.Length)
        saved := Updates.IdleMs
        try {
            Updates.IdleMs := 0x7FFFFFFF
            Updates_Tests.Window.Close()
            Assert.True(Updates._autoTimer != "", "Later installs it once idle")
        } finally {
            Updates.IdleMs := saved
        }
    }

    static Test_LaterDoesNotRetryAFailedAutomaticInstall() {
        Updates.Settings := Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "apply": "auto" } } }'))
        Updates._autoFailed := "1.5.0"
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.5.0"))
        Updates.Check(true)
        Updates_Tests.Window.Close()
        Assert.Equal("", Updates._autoTimer)
    }

    static Test_ManualInstallFailureStaysInTheWindow() {
        Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "https://example.test/v1.5.0" }
        Updates_Tests.FakeGit(Map("status", { exit: 0, out: " M x" }))
        Updates.Install()
        Assert.Equal("installing installFailed", Updates_Tests.Window.Trail)
        Assert.Equal(0, Updates_Tests.Toasts.Length)
        Assert.Equal("The Hotkit folder has uncommitted changes.`n`nYou still have 1.4.2.", Updates_Tests.Window.Last.text)
        Assert.Equal("&Try Again", Updates_Tests.Window.Last.primary)
        Updates_Tests.FakeGit()
        Updates.OnWindowAction("installFailed")
        Assert.Equal(1, Updates_Tests.Restarts, "Try Again installs")
    }

    static Test_WithoutACloneTheWindowOpensTheReleasePage() {
        opened := []
        Updates.Opener := (url) => opened.Push(url)
        Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "https://example.test/v1.5.0" }
        Updates_Tests.FakeGit(Map("rev-parse", { exit: 128, out: "fatal: not a git repository" }))
        Updates.Install()
        Assert.Equal("&Open Release Page", Updates_Tests.Window.Last.primary)
        Assert.Equal(0, opened.Length, "only on request")
        Updates.OnWindowAction("installFailed")
        Assert.Equal("https://example.test/v1.5.0", opened[1])
        Assert.False(Updates_Tests.Window.Open)
    }

    static Test_ManualInstallTakesOverAnAutomaticOne() {
        Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "" }
        saved := Updates.IdleMs
        try {
            Updates.IdleMs := 0x7FFFFFFF
            ; The user picks the tray item while the automatic install runs.
            Updates.GitRunner := (args) => (InStr(args, "fetch") ? Updates.Install() : "",
                { exit: 0, out: InStr(args, "rev-parse") ? "C:/hotkit" : InStr(args, "symbolic-ref") ? "refs/heads/main" : "" })
            Updates.Install(true)
            Assert.Equal("installing", Updates_Tests.Window.Trail)
            Assert.Equal(1, Updates_Tests.Restarts, "restarts without waiting for idle")
        } finally {
            Updates.IdleMs := saved
        }
    }

    ; Runs fn while an automatic install is downloading; fetchExit is git's answer.
    static AutoInstallDuring(fn, fetchExit := 0) {
        Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "" }
        Updates.GitRunner := (args) => (InStr(args, "fetch") ? fn.Call() : "",
            { exit: InStr(args, "fetch") ? fetchExit : 0,
                out: InStr(args, "rev-parse") ? "C:/hotkit" : InStr(args, "symbolic-ref") ? "refs/heads/main" : "" })
        Updates.Install(true)
    }

    static Test_CheckDuringAutomaticInstallKeepsTheIdleRestart() {
        saved := Updates.IdleMs
        try {
            Updates.IdleMs := 0x7FFFFFFF
            Updates_Tests.AutoInstallDuring(() => Updates.Check(true))
            Assert.Equal("installing installed", Updates_Tests.Window.Trail)
            Assert.Equal(0, Updates_Tests.Restarts, "checking doesn't ask for a restart")
            Updates_Tests.Window.Close()
            Updates.Check(true)
            Assert.Equal("installing installed installed", Updates_Tests.Window.Trail, "not offered a second time")
            Updates.OnWindowAction("installed")
            Assert.Equal(1, Updates_Tests.Restarts, "Restart Now does")
        } finally {
            Updates.IdleMs := saved
        }
    }

    static Test_FollowedAutomaticInstallFailsInTheWindow() {
        Updates_Tests.AutoInstallDuring(() => Updates.Check(true), 1)
        Assert.Equal("installing installFailed", Updates_Tests.Window.Trail)
        Assert.Equal(0, Updates_Tests.Toasts.Length)
        Assert.Equal("1.5.0", Updates._autoFailed)
    }

    static Test_AutomaticInstallWaitsForAnOpenOffer() {
        Updates.Settings := Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "apply": "auto" } } }'))
        Updates_Tests.FakeGit()
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.5.0"))
        saved := Updates.IdleMs
        try {
            Updates.IdleMs := 0
            Updates.Check(true)
            Updates.Check()
            Assert.Equal(0, Updates_Tests.GitCalls.Length, "the offer is still open")
            Updates_Tests.Window.Close()
            Updates._AutoTick()  ; the timer the scheduled check started
            Assert.Equal(1, Updates_Tests.Restarts)
        } finally {
            Updates.IdleMs := saved
        }
    }

    static Test_InstallAfterAnInstallOnlyRestarts() {
        saved := Updates.IdleMs
        try {
            Updates.IdleMs := 0x7FFFFFFF
            Updates_Tests.AutoInstallDuring(() => "")
            Updates_Tests.FakeGit()
            Updates.Install()
            Assert.Equal(0, Updates_Tests.GitCalls.Length)
            Assert.Equal(1, Updates_Tests.Restarts)
        } finally {
            Updates.IdleMs := saved
        }
    }

    static Test_TryAgainOffersAReleaseFoundSinceTheFailure() {
        Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "" }
        Updates_Tests.FakeGit(Map("fetch", { exit: 1, out: "offline" }))
        Updates.Install()
        calls := Updates_Tests.GitCalls.Length
        Updates_Tests.Respond(200, Updates_Tests.Release("v2.0.0"))
        Updates.Check()
        Updates.OnWindowAction("installFailed")
        Assert.Equal("installing installFailed available", Updates_Tests.Window.Trail)
        Assert.Equal("Hotkit 2.0.0 Is Available", Updates_Tests.Window.Last.heading)
        Assert.Equal(calls, Updates_Tests.GitCalls.Length)
    }

    static Test_AutomaticInstallSkipsAReleaseThatFailedMeanwhile() {
        Updates.Settings := Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "apply": "auto" } } }'))
        Updates_Tests.FakeGit()
        saved := Updates.IdleMs
        try {
            Updates.IdleMs := 0x7FFFFFFF
            Updates._autoFailed := "1.5.0"
            Updates.Available := { version: "1.6.0", tag: "v1.6.0", url: "" }
            Updates._StartAutoInstall()
            Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "" }
            Updates.IdleMs := 0
            Updates._AutoTick()
            Assert.Equal(0, Updates_Tests.GitCalls.Length)
            Assert.Equal("", Updates._autoTimer)
        } finally {
            Updates.IdleMs := saved
        }
    }

    static Test_OpenUpToDateResultFollowsANewRelease() {
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.4.2"))
        Updates.Check(true)
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.5.0"))
        Updates.Check()
        Assert.Equal("checking current available", Updates_Tests.Window.Trail)
        Assert.False(Updates_Tests.Window.Activated[3])
    }

    static Test_ReleasePageThatCannotOpenIsReported() {
        Updates.Opener := (url) => Updates_Tests.Fail("no browser")
        Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "https://example.test/v1.5.0" }
        Updates_Tests.FakeGit(Map("rev-parse", { exit: 128, out: "fatal: not a git repository" }))
        Updates.Install()
        Updates.OnWindowAction("installFailed")
        Assert.True(Updates_Tests.Window.Open)
        Assert.Contains(Updates_Tests.Window.Last.text, "Couldn't open https://example.test/v1.5.0: no browser")
    }

    static Fail(message) {
        throw Error(message)
    }

    static Test_AutomaticInstallWaitsForAManualCheck() {
        Updates.Settings := Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "apply": "auto" } } }'))
        Updates_Tests.FakeGit()
        Updates_Tests.Defer()
        Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "" }
        saved := Updates.IdleMs
        try {
            Updates.IdleMs := 0
            Updates.Check(true)
            Updates._StartAutoInstall()
            Assert.Equal(0, Updates_Tests.GitCalls.Length)
        } finally {
            Updates.IdleMs := saved
        }
    }

    static Test_DismissedToastOfferIgnoresTheCheckItReplaced() {
        Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "" }
        Updates._notified := "1.5.0"
        Updates_Tests.Defer()
        Updates.Check(true)
        Updates.Offer()
        Updates_Tests.Window.Close()
        Updates_Tests.Answer.Call(200, Updates_Tests.Release("v1.5.0"), "")
        Assert.Equal("checking available", Updates_Tests.Window.Trail)
        Assert.False(Updates_Tests.Window.Open)
    }

    static Test_WithdrawnReleaseClosesTheOffer() {
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.5.0"))
        Updates.Check(true)
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.4.2"))
        Updates.Check()
        Assert.Equal("checking available current", Updates_Tests.Window.Trail)
    }

    static Test_CheckResultDuringInstallIsIgnored() {
        Updates_Tests.Defer()
        Updates.Check(true)
        Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "" }
        Updates.GitRunner := (args) => (InStr(args, "status") ? Updates_Tests.Answer.Call(0, "", "offline") : "",
            { exit: InStr(args, "fetch") ? 1 : 0, out: InStr(args, "rev-parse") ? "C:/hotkit" : "" })
        Updates.Install()
        Assert.Equal("checking installing installFailed", Updates_Tests.Window.Trail)
        Assert.False(Updates._checking)
    }

    static Test_WindowViews() {
        for state in ["checking", "installing"] {
            v := UpdateWindow.View(state, "1.4.2", "1.5.0")
            Assert.True(v.busy, state)
            Assert.Equal("", v.primary, state)
        }
        v := UpdateWindow.View("available", "1.4.2", "1.5.0")
        Assert.False(v.busy)
        Assert.Equal("You have 1.4.2. Hotkit restarts when the update is done.", v.text)
        Assert.Equal("&Install Now", v.primary)
        Assert.Equal("&Later", v.secondary)
        Assert.Equal("&Try Again", UpdateWindow.View("checkFailed", "1.4.2", "x").primary)
        Assert.Throws(() => UpdateWindow.View("nope", "1.4.2"), "Unknown update window state")
    }

    static Test_AutoModeWaitsForIdleThenInstalls() {
        Updates.Settings := Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "apply": "auto" } } }'))
        Updates_Tests.FakeGit()
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.5.0"))
        saved := Updates.IdleMs
        try {
            Updates.IdleMs := 0x7FFFFFFF
            Updates.Check()
            Assert.Equal(0, Updates_Tests.GitCalls.Length, "not idle yet")
            Assert.Equal(0, Updates_Tests.Toasts.Length, "auto mode doesn't announce what it will install")
            Assert.True(Updates._autoTimer != "")
            Updates.IdleMs := 0
            Updates._AutoTick()
            Assert.Equal(1, Updates_Tests.Restarts)
            Assert.Equal("", Updates._autoTimer)
        } finally {
            Updates.IdleMs := saved
        }
    }

    static Test_AutoModeFailureFallsBackToManual() {
        Updates.Settings := Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "apply": "auto" } } }'))
        Updates_Tests.FakeGit(Map("status", { exit: 0, out: " M x" }))
        Updates_Tests.Respond(200, Updates_Tests.Release("v1.5.0"))
        saved := Updates.IdleMs
        try {
            Updates.IdleMs := 0
            Updates.Check()
            Assert.Contains(Updates_Tests.Toasts[1], "uncommitted changes")
            calls := Updates_Tests.GitCalls.Length
            Updates.Check()
            Assert.Equal(calls, Updates_Tests.GitCalls.Length, "no retry for a version that failed")
            Assert.Equal("1.5.0", Updates.Available.version, "still offered in the tray")
            Assert.Equal("Hotkit 1.5.0 Is Available Click here or use the tray menu to update", Updates_Tests.Toasts[2])
        } finally {
            Updates.IdleMs := saved
        }
    }

    static Test_IntervalAboveTimerLimitIsRejected() {
        s := Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "intervalHours": 721 } } }'))
        Assert.Equal(6, s.intervalHours)
        Assert.Contains(s.problems[1], "from 1 to 720")
        Assert.Equal(720, Updates.ReadSettings(Config.FromText('{ "settings": { "updates": { "intervalHours": 720 } } }')).intervalHours)
    }

    static Test_AutoInstallDefersRestartUntilIdleAgain() {
        Updates.Available := { version: "1.5.0", tag: "v1.5.0", url: "" }
        Updates_Tests.FakeGit()
        saved := Updates.IdleMs
        try {
            Updates.IdleMs := 0x7FFFFFFF
            Updates.Install(true)
            Assert.Equal(6, Updates_Tests.GitCalls.Length, "installed")
            Assert.Equal(0, Updates_Tests.Restarts, "user became active during the download")
            Updates.IdleMs := 0
            Updates._RestartWhenIdle()
            Assert.Equal(1, Updates_Tests.Restarts)
        } finally {
            Updates.IdleMs := saved
        }
    }

    static Test_LastLine() {
        Assert.Equal("b", Updates.LastLine("a`r`nb`r`n"))
        Assert.Equal("", Updates.LastLine(""))
    }
}
TestRunner.Add(Updates_Tests)
