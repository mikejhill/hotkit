#Requires AutoHotkey v2.0

class Power_Tests {
    static S(awake := false, screen := false, unlocked := false) {
        return { keepAwake: awake, keepScreenOn: screen, keepUnlocked: unlocked }
    }

    static Test_FlagsAllOffClearsRequests() {
        Assert.Equal(0x80000000, PowerModule.Flags(Power_Tests.S()))
    }

    static Test_FlagsKeepAwakeHoldsSystemOnly() {
        Assert.Equal(0x80000001, PowerModule.Flags(Power_Tests.S(true)))
    }

    static Test_FlagsScreenOnAndUnlockedHoldDisplayAndSystem() {
        Assert.Equal(0x80000003, PowerModule.Flags(Power_Tests.S(false, true)))
        Assert.Equal(0x80000003, PowerModule.Flags(Power_Tests.S(false, false, true)))
        Assert.Equal(0x80000003, PowerModule.Flags(Power_Tests.S(true, true, true)))
    }

    static Test_FlagsDropDisplayWhileMonitorsAreOff() {
        Assert.Equal(0x80000001, PowerModule.Flags(Power_Tests.S(false, true), true), "screen on: stay awake only")
        Assert.Equal(0x80000001, PowerModule.Flags(Power_Tests.S(false, false, true), true))
        Assert.Equal(0x80000000, PowerModule.Flags(Power_Tests.S(), true))
    }

    static Test_FlagsReleaseEverythingInStandby() {
        Assert.Equal(0x80000000, PowerModule.Flags(Power_Tests.S(true, true, true), true, true))
        Assert.Equal(0x80000000, PowerModule.Flags(Power_Tests.S(true), true, true))
    }

    static Test_SummaryNamesStrongestToggle() {
        Assert.Equal("", PowerModule.Summary(Power_Tests.S()))
        Assert.Equal("Keep Awake", PowerModule.Summary(Power_Tests.S(true)))
        Assert.Equal("Keep Screen On", PowerModule.Summary(Power_Tests.S(true, true)))
        Assert.Equal("Keep Unlocked", PowerModule.Summary(Power_Tests.S(true, true, true)))
    }

    static Test_SummaryShowsEndTimeOfStrongestToggle() {
        ends := { keepAwake: "20261114013000", keepScreenOn: "", keepUnlocked: "20261114143000" }
        Assert.Equal("Keep Unlocked Until 2:30 PM", PowerModule.Summary(Power_Tests.S(true, false, true), ends))
        Assert.Equal("Keep Awake Until 1:30 AM", PowerModule.Summary(Power_Tests.S(true), ends))
        Assert.Equal("Keep Screen On", PowerModule.Summary(Power_Tests.S(true, true), ends), "no limit on the strongest")
    }

    static Test_EndTimeFromMinutes() {
        Assert.Equal("", PowerModule.EndTime(0, "20261114010000"))
        Assert.Equal("", PowerModule.EndTime("", "20261114010000"))
        Assert.Equal("20261114013000", PowerModule.EndTime(30, "20261114010000"))
        Assert.Equal("20261114090000", PowerModule.EndTime("480", "20261114010000"))
        Assert.Equal("20261114010030", PowerModule.EndTime(0.5, "20261114010000"))
        Assert.Equal("20261114023000", PowerModule.EndTime("20261114023000", "20261114010000"), "end time passes through")
    }

    static Test_EndTimeRejectsBadMinutes() {
        Assert.Throws(() => PowerModule.EndTime(-5, "20261114010000"), "positive number of minutes")
        Assert.Throws(() => PowerModule.EndTime("abc", "20261114010000"), "positive number of minutes")
    }

    static Test_OnText() {
        Assert.Equal("On.", PowerModule.OnText(""))
        Assert.Equal("On until 9:05 AM.", PowerModule.OnText("20261114090500"))
    }

    static Test_ExpiredListsFinishedToggles() {
        ends := { keepAwake: "20261114010000", keepScreenOn: "20261114020000", keepUnlocked: "" }
        Assert.Equal(["keepAwake"], PowerModule.Expired(ends, "20261114010000"))
        Assert.Equal(["keepAwake", "keepScreenOn"], PowerModule.Expired(ends, "20261114030000"))
        Assert.Equal([], PowerModule.Expired(ends, "20261114005959"))
    }

    static Test_HandoffUntil() {
        Assert.Equal("none", PowerModule.HandoffUntil("", "20261114010000"))
        Assert.Equal("none", PowerModule.HandoffUntil("junk", "20261114010000"))
        Assert.Equal("active", PowerModule.HandoffUntil("20261114010001", "20261114010000"))
        Assert.Equal("expired", PowerModule.HandoffUntil("20261114010000", "20261114010000"))
    }

    static Test_DurationLabels() {
        Assert.Equal("For &30 Minutes", PowerModule.DurationLabel(30))
        Assert.Equal("For &1 Hour", PowerModule.DurationLabel(60))
        Assert.Equal("For &8 Hours", PowerModule.DurationLabel(480))
        Assert.Equal("For &90 Minutes", PowerModule.DurationLabel(90))
    }

    static Test_TitlesDropMenuMarkup() {
        Assert.Equal("Keep Awake", PowerModule.Title("keepAwake"))
        Assert.Equal("Keep Screen On", PowerModule.Title("keepScreenOn"))
        Assert.Equal("Keep Unlocked", PowerModule.Title("keepUnlocked"))
    }

    static Test_LockPolicyNoneEnforced() {
        Assert.Equal("", PowerModule.LockPolicy({ inactivityTimeoutSecs: "", screenSaveActive: "", screenSaverIsSecure: "" }))
        Assert.Equal("", PowerModule.LockPolicy({ inactivityTimeoutSecs: 0, screenSaveActive: "0", screenSaverIsSecure: "0" }))
    }

    static Test_LockPolicyInactivityLimitRefuses() {
        reason := PowerModule.LockPolicy({ inactivityTimeoutSecs: 900, screenSaveActive: "", screenSaverIsSecure: "" })
        Assert.Contains(reason, "900 seconds")
        Assert.Contains(reason, "Keep Screen On still works")
    }

    static Test_LockPolicyScreenSaverPolicyRefuses() {
        Assert.Contains(PowerModule.LockPolicy({ inactivityTimeoutSecs: "", screenSaveActive: "1", screenSaverIsSecure: "" }), "screen saver")
        Assert.Contains(PowerModule.LockPolicy({ inactivityTimeoutSecs: "", screenSaveActive: "", screenSaverIsSecure: "1" }), "screen saver")
    }

    static Test_LockPolicyMdmInactivityRefuses() {
        reason := PowerModule.LockPolicy({ inactivityTimeoutSecs: "", screenSaveActive: "", screenSaverIsSecure: "", mdmMaxInactivityMinutes: 15 })
        Assert.Contains(reason, "MDM")
        Assert.Contains(reason, "15 minutes")
        Assert.Equal("", PowerModule.LockPolicy({ inactivityTimeoutSecs: "", screenSaveActive: "", screenSaverIsSecure: "", mdmMaxInactivityMinutes: 0 }))
    }

    static Test_InputSinceCountsAnyInputAfterOff() {
        Assert.False(PowerModule.InputSince(1000, 5000, 4000), "idle since the monitors went off")
        Assert.False(PowerModule.InputSince(1000, 5000, 4600), "last input came before")
        Assert.True(PowerModule.InputSince(1000, 5000, 200), "recent input")
        Assert.True(PowerModule.InputSince(1000, 5000, 3800), "input right after off still counts")
        Assert.True(PowerModule.InputSince(1000, 1300, 100))
    }

    static Test_HandoffFreshness() {
        Assert.True(PowerModule.HandoffFresh("20261114010000", "20261114010100"))
        Assert.True(PowerModule.HandoffFresh("20261114010000", "20261114010000"))
        Assert.False(PowerModule.HandoffFresh("20261114010000", "20261114010201"), "older than two minutes")
        Assert.False(PowerModule.HandoffFresh("20261114010100", "20261114010000"), "from the future")
        Assert.False(PowerModule.HandoffFresh("", "20261114010000"))
        Assert.False(PowerModule.HandoffFresh("junk", "20261114010000"))
    }

    static Test_TrayTipListsStatuses() {
        Assert.Equal("Hotkit 1.2.0", Tray.Tip("1.2.0", []))
        Assert.Equal("Hotkit 1.2.0: Keep Unlocked", Tray.Tip("1.2.0", ["Keep Unlocked"]))
        Assert.Equal("Hotkit 1.2.0: a, b", Tray.Tip("1.2.0", ["a", "b"]))
    }

    ; ScreenSaverGuard runs in dry-run mode here: it writes to a file instead
    ; of touching the screen saver.
    static _Guard(mutex, marker, out, ready := "") {
        EnvSet("HOTKIT_GUARD_DRY_RUN", out)
        Run('"' A_AhkPath '" "' PowerModule.GuardScript() '" "' mutex '" "' marker '" "' ready '"', , "Hide", &pid)
        EnvSet("HOTKIT_GUARD_DRY_RUN")
        return pid
    }

    static _GuardFiles(tag) {
        base := A_Temp "\hotkit-guard-test-" tag "-" A_TickCount
        try FileDelete(base "*")
        FileAppend("x", base ".marker")
        return { mutex: "Local\hotkit-guard-test-" tag "-" A_TickCount, marker: base ".marker", out: base ".out" }
    }

    static _ReadOut(f) => FileExist(f) ? FileRead(f) : ""

    static Test_GuardRestoresWhenThePauseEnds() {
        f := Power_Tests._GuardFiles("release")
        h := DllCall("CreateMutexW", "Ptr", 0, "Int", 1, "Str", f.mutex, "Ptr")
        ready := PowerModule.GuardReadyEvent(DllCall("GetCurrentProcessId", "UInt"))
        ev := DllCall("CreateEventW", "Ptr", 0, "Int", 1, "Int", 0, "Str", ready, "Ptr")
        pid := Power_Tests._Guard(f.mutex, f.marker, f.out, ready)
        Assert.Equal(0, DllCall("WaitForSingleObject", "Ptr", ev, "UInt", 5000, "UInt"), "guard reports ready")
        DllCall("CloseHandle", "Ptr", ev)
        Sleep(300)
        Assert.Equal("", Power_Tests._ReadOut(f.out), "waits while the pause lasts")
        DllCall("ReleaseMutex", "Ptr", h)
        DllCall("CloseHandle", "Ptr", h)
        Assert.True(ProcessWaitClose(pid, 5) = 0, "guard exits")
        Assert.Equal("restored`n", Power_Tests._ReadOut(f.out))
        Assert.False(FileExist(f.marker), "marker removed")
        try FileDelete(f.out)
    }

    static Test_GuardRestoresWhenTheOwnerIsKilled() {
        f := Power_Tests._GuardFiles("kill")
        owner := A_Temp "\hotkit-guard-test-owner-" A_TickCount ".ahk"
        FileOpen(owner, "w").Write('#Requires AutoHotkey v2.0`n#NoTrayIcon`nDllCall("CreateMutexW", "Ptr", 0, "Int", 1, "Str", A_Args[1], "Ptr")`nSleep(30000)`n')
        Run('"' A_AhkPath '" "' owner '" "' f.mutex '"', , "Hide", &ownerPid)
        try {
            deadline := A_TickCount + 5000
            while (A_TickCount < deadline) {
                h := DllCall("OpenMutexW", "UInt", 0x00100000, "Int", 0, "Str", f.mutex, "Ptr")
                if (h)
                    break
                Sleep(50)
            }
            Assert.True(h, "owner created the mutex")
            DllCall("CloseHandle", "Ptr", h)
            ready := PowerModule.GuardReadyEvent(DllCall("GetCurrentProcessId", "UInt"))
            ev := DllCall("CreateEventW", "Ptr", 0, "Int", 1, "Int", 0, "Str", ready, "Ptr")
            pid := Power_Tests._Guard(f.mutex, f.marker, f.out, ready)
            Assert.Equal(0, DllCall("WaitForSingleObject", "Ptr", ev, "UInt", 10000, "UInt"), "guard reports ready")
            DllCall("CloseHandle", "Ptr", ev)
            Assert.Equal("", Power_Tests._ReadOut(f.out), "waits while the owner lives")
            ProcessClose(ownerPid)
            Assert.True(ProcessWaitClose(pid, 5) = 0, "guard exits")
            Assert.Equal("restored`n", Power_Tests._ReadOut(f.out))
            Assert.False(FileExist(f.marker), "marker removed")
        } finally {
            try ProcessClose(ownerPid)
            try FileDelete(owner)
            try FileDelete(f.out)
        }
    }

    static Test_GuardExitsWhenThePauseIsAlreadyOver() {
        f := Power_Tests._GuardFiles("gone")
        pid := Power_Tests._Guard(f.mutex, f.marker, f.out)
        Assert.True(ProcessWaitClose(pid, 5) = 0, "guard exits")
        Assert.Equal("", Power_Tests._ReadOut(f.out), "nothing to restore")
        try FileDelete(f.marker)
    }

    static Test_ExitCallbackDoesNotCancelExit() {
        ; OnExit treats a non-zero return as "cancel the exit".
        Assert.Equal("", PowerModule._OnExit())
    }

    static Test_SleepMethodModernStandbyTurnsMonitorsOff() {
        Assert.Equal("standby", PowerModule.SleepMethod({ s1: false, s2: false, s3: false, aoac: true }))
        Assert.Equal("standby", PowerModule.SleepMethod({ s1: false, s2: false, s3: true, aoac: true }), "standby wins")
    }

    static Test_SleepMethodSuspendsOnS1ToS3() {
        Assert.Equal("suspend", PowerModule.SleepMethod({ s1: false, s2: false, s3: true, aoac: false }))
        Assert.Equal("suspend", PowerModule.SleepMethod({ s1: true, s2: false, s3: false, aoac: false }))
        Assert.Equal("suspend", PowerModule.SleepMethod({ s1: false, s2: true, s3: false, aoac: false }))
    }

    static Test_SleepMethodNoneWithoutSleepStates() {
        Assert.Equal("none", PowerModule.SleepMethod({ s1: false, s2: false, s3: false, aoac: false }))
    }

    static Test_SleepMethodUnknownCapabilitiesTrySuspend() {
        Assert.Equal("suspend", PowerModule.SleepMethod(""))
    }

    static Test_ReadSleepCapsOffsets() {
        caps := Buffer(128, 0)
        NumPut("UChar", 1, caps, 5)
        Assert.Equal(true, PowerModule.ReadSleepCaps(caps).s3)
        Assert.Equal(false, PowerModule.ReadSleepCaps(caps).aoac)
        NumPut("UChar", 1, caps, 25)
        Assert.Equal(false, PowerModule.ReadSleepCaps(caps).aoac, "byte 25 is reserved")
        NumPut("UChar", 1, caps, 20)
        r := PowerModule.ReadSleepCaps(caps)
        Assert.Equal(true, r.aoac)
        Assert.Equal(false, r.s1)
        Assert.Equal(false, r.s2)
    }

    static Test_SuspendErrorMessages() {
        Assert.Equal("The sleep helper failed.", PowerModule.SuspendError(2))
        Assert.Equal("Windows doesn't support sleep on this PC.", PowerModule.SuspendError(50))
        Assert.Equal("Windows refused to sleep (error 5).", PowerModule.SuspendError(5))
    }

    static Test_KeysDownCountsKeysAndMouseButtons() {
        Assert.Equal(false, PowerModule.KeysDown((vk) => false))
        Assert.Equal(true, PowerModule.KeysDown((vk) => vk = 5), "XButton1")
        Assert.Equal(true, PowerModule.KeysDown((vk) => vk = 1), "LButton")
        Assert.Equal(true, PowerModule.KeysDown((vk) => vk = 0x14), "CapsLock")
        Assert.Equal(true, PowerModule.KeysDown((vk) => vk = 0x5B), "LWin")
        Assert.Equal(true, PowerModule.KeysDown((vk) => vk = 254))
    }

    static Test_UnknownToggleThrows() {
        Assert.Throws(() => PowerModule.Set("keepWarm", true), "Unknown power toggle")
    }
}
TestRunner.Add(Power_Tests)
