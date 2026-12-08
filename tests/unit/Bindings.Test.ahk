#Requires AutoHotkey v2.0

class Bindings_Tests {
    static Setup() {
        Bindings.Reset()
        ActionRegistry.Clear()
        ActionRegistry.Register("t.a", (*) => 0, { description: "Action A" })
        ActionRegistry.Register("t.b", (x := "") => 0)
    }

    static Teardown() {
        Bindings.Reset()
        Bindings_Tests.RestoreHookFactory()
    }

    ; Joins JSON fragments (AHK string literals cannot span lines).
    static Load(parts*) {
        text := ""
        for p in parts
            text .= p " "
        Bindings.LoadConfig(Config.FromText(text))
        Bindings.Validate()
        return Bindings.problems
    }

    static Test_SimpleBinding() {
        problems := Bindings_Tests.Load('{ "bindings": [ { "keys": "F13", "action": "t.a" } ] }')
        Assert.Equal(0, problems.Length)
        Assert.Equal(1, Bindings.specs.Length)
        Assert.Equal("Action A", Bindings.specs[1].description, "default description comes from the action")
    }

    static Test_DescriptionIncludesArgs() {
        Bindings_Tests.Load('{ "bindings": [ { "keys": "F13", "action": "t.b", "args": ["x", 2] } ] }')
        Assert.Equal("t.b (x, 2)", Bindings.specs[1].description)
    }

    static Test_MissingKeysAndBadShapes() {
        problems := Bindings_Tests.Load('{ "bindings": [ { "action": "t.a" }, 5, { "keys": "F1" } ] }')
        Assert.Equal(3, problems.Length)
        Assert.Contains(problems[1], "missing 'keys'")
        Assert.Contains(problems[2], "must be an object")
        Assert.Contains(problems[3], "action")
    }

    static Test_DisabledBindingsAreSkipped() {
        Bindings_Tests.Load('{ "bindings": [ { "keys": "F13", "action": "t.a", "enabled": false } ] }')
        Assert.Equal(0, Bindings.specs.Length)
    }

    static Test_UnknownActionIsReported() {
        problems := Bindings_Tests.Load('{ "bindings": [ { "keys": "F13", "action": "nope" } ] }')
        Assert.Equal(1, problems.Length)
        Assert.Contains(problems[1], "unknown action 'nope'")
    }

    static Test_UnknownLayerIsReported() {
        problems := Bindings_Tests.Load('{ "bindings": [ { "keys": "F13", "layer": "x", "action": "t.a" } ] }')
        Assert.Contains(problems[1], "unknown layer 'x'")
    }

    static Test_ModifierWithoutKeyIsReported() {
        problems := Bindings_Tests.Load('{ "modifiers": { "bad": {} } }')
        Assert.Contains(problems[1], "Modifier 'bad' has no key")
    }

    static Test_ConflictsDetectedPerContext() {
        problems := Bindings_Tests.Load(
            '{ "modifiers": { "caps": { "key": "CapsLock" } }, "bindings": [',
            '{ "keys": "F13", "action": "t.a" },',
            '{ "keys": "F13", "action": "t.a", "modifier": "caps" },',
            '{ "keys": "f13", "action": "t.b" } ] }')
        Assert.Equal(1, problems.Length)
        Assert.Contains(problems[1], "Conflict")
    }

    static Test_GroupsAreImplicitAndToggle() {
        Bindings_Tests.Load('{ "bindings": [ { "keys": "F13", "action": "t.a", "group": "g" } ] }')
        Assert.True(Bindings.GroupEnabled("g"))
        Assert.False(Bindings.ToggleGroup("g"))
        Assert.False(Bindings.Rows()[1].active)
        Assert.True(Bindings.SetGroup("g", true))
        Assert.Throws(() => Bindings.SetGroup("missing", true), "Unknown binding group")
    }

    static Test_ExplicitGroupDefaults() {
        Bindings_Tests.Load('{ "groups": { "g": { "enabled": false, "description": "Gee" } } }')
        Assert.False(Bindings.GroupEnabled("g"))
        Assert.Equal("Gee", Bindings.groups["g"].description)
    }

    static Test_Gestures() {
        problems := Bindings_Tests.Load('{ "bindings": [ { "keys": "F23", "gestures": {',
            '"tap": "t.a", "doubleTap": { "action": "t.b", "args": [1] }, "hold": "nope", "holdMs": 300 } } ] }')
        Assert.Equal(1, problems.Length, "unknown action inside gestures is reported")
        spec := Bindings.specs[1]
        Assert.Equal("gestures", spec.kind)
        Assert.Equal(300, spec.gestures.holdMs)
        Assert.Equal(250, spec.gestures.doubleTapMs)
        Assert.Equal("tap: t.a, doubleTap: t.b, hold: nope", spec.description)
    }

    static Test_EmptyGesturesRejected() {
        problems := Bindings_Tests.Load('{ "bindings": [ { "keys": "F23", "gestures": {} } ] }')
        Assert.Contains(problems[1], "at least one")
    }

    static Test_HoldBinding() {
        problems := Bindings_Tests.Load('{ "bindings": [ { "keys": "Space", "action": "t.a", "onRelease": "t.b" } ] }')
        Assert.Equal(0, problems.Length)
        Assert.Equal("hold", Bindings.specs[1].kind)
        Assert.Equal("t.b", Bindings.specs[1].onRelease.action)
    }

    ; ---- Hold and latch bindings ----

    static calls := []

    ; Registers recording actions t.start / t.stop / t.cancel and a fake latch
    ; hook factory, so no real keyboard hook is installed.
    static UseRecorder() {
        Bindings_Tests.calls := []
        calls := Bindings_Tests.calls
        for name in ["start", "stop", "cancel", "start2", "stop2"] {
            n := name
            ActionRegistry.Register("t." n, ((n, *) => calls.Push(n)).Bind(n))
        }
        Bindings.LatchHookFactory := (*) => FakeLatchHook()
    }

    static RestoreHookFactory() => Bindings.LatchHookFactory := (*) => InputHook("L0 I V")

    static Joined(list) {
        out := ""
        for i, x in list
            out .= (i = 1 ? "" : ",") x
        return out
    }

    static LoadKeyBindings(bindingsJson) {
        Bindings_Tests.UseRecorder()
        problems := Bindings_Tests.Load('{ "modifiers": { "caps": { "key": "CapsLock" } }, "bindings": [', bindingsJson, '] }')
        Assert.Equal(0, problems.Length, problems.Length ? problems[1] : "")
    }

    static Test_LatchBindingParses() {
        Bindings_Tests.LoadKeyBindings('{ "keys": "^Space", "modifier": "caps", "action": "t.start", "onNextKey": "t.stop", "onCancel": "t.cancel", "exclusive": "rec" }')
        spec := Bindings.specs[1]
        Assert.Equal("latch", spec.kind)
        Assert.Equal("t.stop", spec.onNextKey.action)
        Assert.Equal("t.cancel", spec.onCancel.action)
        Assert.Equal("rec", spec.exclusive)
        Assert.Equal(3, Bindings._Refs(spec).Length)
    }

    static Test_LatchAndHoldFieldProblems() {
        Bindings_Tests.UseRecorder()
        problems := Bindings_Tests.Load('{ "bindings": [',
            '{ "keys": "F1", "action": "t.start", "onRelease": "t.stop", "onNextKey": "t.stop" },',
            '{ "keys": "F2", "action": "t.start", "onCancel": "t.cancel" },',
            '{ "keys": "F3", "action": "t.start", "exclusive": "rec" },',
            '{ "keys": "F4", "gestures": { "tap": "t.start" }, "onNextKey": "t.stop" },',
            '{ "keys": "F5 UP", "action": "t.start", "onNextKey": "t.stop" },',
            '{ "keys": "F6", "action": "t.start", "onNextKey": "nope" } ] }')
        Assert.Equal(6, problems.Length)
        Assert.Contains(problems[1], "not both")
        Assert.Contains(problems[2], "'onCancel' needs 'onNextKey'")
        Assert.Contains(problems[3], "'exclusive' needs")
        Assert.Contains(problems[4], "can't be combined with 'gestures'")
        Assert.Contains(problems[5], "key-down")
        Assert.Contains(problems[6], "unknown action 'nope'")
    }

    static Test_HoldIgnoresRepeatAndStopsOnce() {
        Bindings_Tests.LoadKeyBindings('{ "keys": "Space", "modifier": "caps", "action": "t.start", "onRelease": "t.stop" }')
        spec := Bindings.specs[1], state := Bindings.NewKeyState()
        Bindings.HoldPress(spec, state)
        Bindings.HoldPress(spec, state)          ; auto-repeat
        Bindings.HoldEnd(spec, state)            ; modifier released first
        state.baseDown := false                  ; then the key
        Bindings.HoldEnd(spec, state)
        Assert.Equal("start,stop", Bindings_Tests.Joined(Bindings_Tests.calls))
    }

    static Test_EndPendingFinishesHoldsAndLatches() {
        Bindings_Tests.LoadKeyBindings('{ "keys": "Space", "modifier": "caps", "action": "t.start", "onRelease": "t.stop" },'
            . '{ "keys": "^Space", "modifier": "caps", "action": "t.start", "onNextKey": "t.stop" }')
        hold := Bindings.specs[1], latch := Bindings.specs[2]
        hold.holdState := Bindings.NewKeyState(), latch.latchState := Bindings.NewKeyState()
        Bindings.HoldPress(hold, hold.holdState)
        Bindings.LatchPress(latch, latch.latchState)
        Bindings.EndPending()
        Assert.Equal("start,start,stop,stop", Bindings_Tests.Joined(Bindings_Tests.calls))
        Assert.False(hold.holdState.baseDown, "held keys are forgotten")
        Assert.False(latch.latchState.active)
        Bindings.EndPending()
        Assert.Equal(4, Bindings_Tests.calls.Length, "nothing runs twice")
    }

    static Test_HoldModifierKeyIsTheBindingModifier() {
        Bindings_Tests.LoadKeyBindings('{ "keys": "+Space", "modifier": "caps", "action": "t.start", "onRelease": "t.stop" }')
        Assert.Equal("CapsLock", Bindings.ModifierKey(Bindings.specs[1]))
    }

    static Test_LatchStopsOnNextKeyAndConsumesIt() {
        Bindings_Tests.LoadKeyBindings('{ "keys": "^Space", "modifier": "caps", "action": "t.start", "onNextKey": "t.stop", "onCancel": "t.cancel" }')
        spec := Bindings.specs[1], state := Bindings.NewKeyState()
        Bindings.LatchPress(spec, state)
        hook := state.hook
        Assert.True(hook.started)
        Assert.Equal("ES", hook.opts["{All}"])
        Assert.Equal("-ES", hook.opts[Bindings.LatchIgnoredKeys], "modifiers never end a latch")
        Assert.Equal("-ES", hook.opts[Bindings.KeyOptKeys("Space")], "the chord key doesn't end it while held")
        Assert.Equal("-ES", hook.opts[Bindings.KeyOptKeys("CapsLock")], "nor does the held modifier key")
        Bindings.LatchPress(spec, state)          ; auto-repeat
        Assert.Equal("start", Bindings_Tests.Joined(Bindings_Tests.calls))
        state.baseDown := false
        Bindings.LatchKeyReleased(state, "Space")
        Assert.Equal("+ES", hook.opts[Bindings.KeyOptKeys("Space")], "a released chord key ends it on its next press")
        hook.Finish("EndKey", "Enter")
        Bindings.LatchHookEnded(spec, state, hook)
        Assert.Equal("start,stop", Bindings_Tests.Joined(Bindings_Tests.calls))
        Assert.False(state.active)
        Assert.Equal("Enter", Bindings._rearmKey)
    }

    static Test_LatchEscapeCancels() {
        Bindings_Tests.LoadKeyBindings('{ "keys": "^Space", "action": "t.start", "onNextKey": "t.stop", "onCancel": "t.cancel" }')
        spec := Bindings.specs[1], state := Bindings.NewKeyState()
        Bindings.LatchPress(spec, state)
        hook := state.hook
        hook.Finish("EndKey", "Escape")
        Bindings.LatchHookEnded(spec, state, hook)
        Assert.Equal("start,cancel", Bindings_Tests.Joined(Bindings_Tests.calls))
    }

    static Test_LatchEscapeWithoutOnCancelStops() {
        Bindings_Tests.LoadKeyBindings('{ "keys": "^Space", "action": "t.start", "onNextKey": "t.stop" }')
        Assert.Equal("t.stop", Bindings.LatchStopRef(Bindings.specs[1], "Escape").action)
    }

    static Test_StoppedLatchHookRunsNothing() {
        Bindings_Tests.LoadKeyBindings('{ "keys": "^Space", "action": "t.start", "onNextKey": "t.stop" }')
        spec := Bindings.specs[1], state := Bindings.NewKeyState()
        Bindings.LatchPress(spec, state)
        hook := state.hook
        hook.Finish("Stopped", "")
        Bindings.LatchHookEnded(spec, state, hook)
        Assert.Equal("start", Bindings_Tests.Joined(Bindings_Tests.calls))
        Assert.True(state.active, "still recording; only a key ends it")
    }

    static Test_LatchChordAgainStops() {
        Bindings_Tests.LoadKeyBindings('{ "keys": "^Space", "action": "t.start", "onNextKey": "t.stop" }')
        spec := Bindings.specs[1], state := Bindings.NewKeyState()
        Bindings.LatchPress(spec, state)
        hook := state.hook
        state.baseDown := false
        Bindings.LatchPress(spec, state)
        Assert.Equal("start,stop", Bindings_Tests.Joined(Bindings_Tests.calls))
        Assert.True(hook.stopped, "the waiting hook is stopped")
    }

    static Test_ExclusiveStopsActiveInsteadOfStarting() {
        Bindings_Tests.LoadKeyBindings(
            '{ "keys": "Space", "action": "t.start", "onRelease": "t.stop", "exclusive": "rec" },'
            . '{ "keys": "^Space", "action": "t.start2", "onNextKey": "t.stop2", "exclusive": "rec" }')
        hold := Bindings.specs[1], latch := Bindings.specs[2]
        holdState := Bindings.NewKeyState(), latchState := Bindings.NewKeyState()
        Bindings.LatchPress(latch, latchState)
        Bindings.HoldPress(hold, holdState)       ; stops the latch, starts nothing
        Assert.Equal("start2,stop2", Bindings_Tests.Joined(Bindings_Tests.calls))
        Assert.False(holdState.active)
        holdState.baseDown := false
        Bindings.HoldPress(hold, holdState)       ; nothing active now: starts
        Bindings.HoldEnd(hold, holdState)
        Assert.Equal("start2,stop2,start,stop", Bindings_Tests.Joined(Bindings_Tests.calls))
        Assert.Equal(0, Bindings._sessions.Count)
    }

    static Test_RearmKeyBlocksStartsUntilReleased() {
        Bindings_Tests.LoadKeyBindings('{ "keys": "Space", "action": "t.start", "onRelease": "t.stop" }')
        spec := Bindings.specs[1], state := Bindings.NewKeyState()
        ; F24 is not physically held, so the rearm key clears and the press starts.
        Bindings._rearmKey := "F24"
        Bindings.HoldPress(spec, state)
        Assert.Equal("start", Bindings_Tests.Joined(Bindings_Tests.calls))
        Assert.Equal("", Bindings._rearmKey)
    }

    static Test_ApplyRegistersLatchKeys() {
        Bindings_Tests.LoadKeyBindings(
            '{ "keys": "^Space", "modifier": "caps", "action": "t.start", "onNextKey": "t.stop" },'
            . '{ "keys": "Space", "modifier": "caps", "action": "t.start", "onRelease": "t.stop" }')
        problems := Bindings.Apply()
        Assert.Equal(0, problems.Length, problems.Length ? problems[1] : "")
        ; Two hotkeys, plus one shared repeat swallow, Space up and CapsLock up.
        Assert.Equal(5, Bindings._registered.Length)
        Bindings.UnregisterAll()
        Bindings_Tests.RestoreHookFactory()
    }

    static Test_ReleasedModifierKeyNeverEndsLatch() {
        Bindings_Tests.UseRecorder()
        Bindings_Tests.Load('{ "modifiers": { "ctl": { "key": "LCtrl" } }, "bindings": [',
            '{ "keys": "Space", "modifier": "ctl", "action": "t.start", "onNextKey": "t.stop" } ] }')
        spec := Bindings.specs[1], state := Bindings.NewKeyState()
        Bindings.LatchPress(spec, state)
        hook := state.hook
        Bindings.LatchKeyReleased(state, "LCtrl")
        Assert.False(hook.opts.Has(Bindings.KeyOptKeys("LCtrl")) && hook.opts[Bindings.KeyOptKeys("LCtrl")] = "+ES")
        Assert.True(Bindings.IsLatchIgnoredKey("rshift"))
        Assert.False(Bindings.IsLatchIgnoredKey("CapsLock"))
    }

    static Test_ReleaseRunsEveryActiveWatcher() {
        calls := []
        a := { on: true }, b := { on: true }, c := { on: false }
        list := [
            { active: () => a.on, run: () => (a.on := false, calls.Push("a")) },
            { active: () => b.on, run: () => (b.on := false, calls.Push("b")) },
            { active: () => c.on, run: () => calls.Push("c") }
        ]
        Bindings.RunActiveWatchers(list)
        Assert.Equal("a,b", Bindings_Tests.Joined(calls))
    }

    static Test_OtherBindingsStandAsideWhileLatchWaits() {
        Bindings_Tests.LoadKeyBindings(
            '{ "keys": "^Space", "action": "t.start", "onNextKey": "t.stop" },'
            . '{ "keys": "F2", "action": "t.start2" }')
        context := Bindings._Context(Bindings.specs[2])
        Assert.True(context != "", "global bindings get a context once a latch exists")
        Assert.True(context.Call())
        state := Bindings.NewKeyState()
        Bindings._latchStates.Push(state)
        Bindings.LatchPress(Bindings.specs[1], state)
        Assert.False(context.Call(), "the next key must reach the latch")
        hook := state.hook
        hook.Finish("EndKey", "F2")
        Bindings.LatchHookEnded(Bindings.specs[1], state, hook)
        Assert.True(context.Call())
    }

    static Test_ChordKeysIncludeModifierAndComboPrefix() {
        Bindings_Tests.LoadKeyBindings(
            '{ "keys": "^+Space", "modifier": "caps", "action": "t.start", "onNextKey": "t.stop" },'
            . '{ "keys": "F13 & Space", "action": "t.start2", "onNextKey": "t.stop2" }')
        Assert.Equal("Space,CapsLock", Bindings_Tests.Joined(Bindings.ChordKeys(Bindings.specs[1])))
        Assert.Equal("Space,F13", Bindings_Tests.Joined(Bindings.ChordKeys(Bindings.specs[2])))
        state := Bindings.NewKeyState()
        Bindings.LatchPress(Bindings.specs[2], state)
        Assert.Equal("-ES", state.hook.opts[Bindings.KeyOptKeys("F13")], "a held combo prefix doesn't end it")
        Bindings.LatchEnd(Bindings.specs[2], state, Bindings.specs[2].onNextKey)
    }

    static Test_RearmGateOnlyWhileEndKeyHeld() {
        Bindings_Tests.LoadKeyBindings('{ "keys": "^Space", "modifier": "caps", "action": "t.start", "onNextKey": "t.stop" }')
        Bindings._rearmKey := "F24"            ; not physically held
        Assert.False(Bindings.RearmGate())
        Assert.Equal("", Bindings._rearmKey)
    }

    static Test_ModifierChordsNeedPhysicalHotkeyModifiers() {
        Bindings_Tests.Load('{ "modifiers": { "caps": { "key": "CapsLock" } }, "bindings": [',
            '{ "keys": "<^V", "modifier": "caps", "action": "t.a" },',
            '{ "keys": "V", "modifier": "caps", "action": "t.a" },',
            '{ "keys": "<^V", "action": "t.a" },',
            '{ "keys": "F13 & V", "modifier": "caps", "action": "t.a" },',
            '{ "keys": "#!V", "modifier": "caps", "action": "t.a" } ] }')
        Assert.Equal("LCtrl", Bindings_Tests.Joined(Bindings.PhysicalMods(Bindings.specs[1])))
        Assert.Equal(0, Bindings.PhysicalMods(Bindings.specs[2]).Length)
        Assert.Equal(0, Bindings.PhysicalMods(Bindings.specs[3]).Length, "only bindings on a held modifier")
        Assert.Equal(0, Bindings.PhysicalMods(Bindings.specs[4]).Length, "custom combinations are left alone")
        Assert.Equal("Win,Alt", Bindings_Tests.Joined(Bindings.PhysicalMods(Bindings.specs[5])))
        Assert.False(Bindings._Context(Bindings.specs[1]) == Bindings._Context(Bindings.specs[2]), "different chords get their own context")
        Assert.True(Bindings.AllPhysicallyDown([]))
    }

    static Test_SuspendWhenActiveIsParsed() {
        Bindings_Tests.Load('{ "settings": { "suspendWhenActive": ["ahk_exe a.exe", "ahk_exe b.exe"] }, "bindings": [] }')
        Assert.Equal("ahk_exe a.exe,ahk_exe b.exe", Bindings_Tests.Joined(Bindings.suspendWindows))
        Bindings_Tests.Load('{ "settings": { "suspendWhenActive": "ahk_exe a.exe" }, "bindings": [] }')
        Assert.Equal(1, Bindings.suspendWindows.Length, "a single WinTitle")
        Bindings_Tests.Load('{ "settings": { "suspendWhenActive": [""] }, "bindings": [] }')
        Assert.Equal(0, Bindings.suspendWindows.Length)
        Assert.True(Bindings.problems.Length > 0, "empty entries are reported")
    }

    static Test_SuspendTracksRuntimeLockPolicy() {
        saved := SuspendWindows.locks
        try {
            SuspendWindows.locks := SuspendWindows.ForcedLocks(Map("CapsLock", "AlwaysOff"))
            SuspendWindows.SetForced("CapsLock", "AlwaysOn")
            SuspendWindows.SetForced("NumLock", "On")
            Assert.Equal("AlwaysOn", SuspendWindows.locks["CapsLock"])
            Assert.False(SuspendWindows.locks.Has("NumLock"), "only forced states are restored")
        } finally {
            SuspendWindows.locks := saved
        }
        Assert.Equal(1, SuspendWindows.Parse("").problems.Length, "an explicit empty title is reported")
        Assert.Equal(0, SuspendWindows.ForcedToggle("AlwaysOff"))
        Assert.Equal(1, SuspendWindows.ForcedToggle("AlwaysOn"))
    }

    static Test_SuspendRestoreCorrectsALateToggle() {
        savedLocks := SuspendWindows.locks, savedTitles := SuspendWindows.titles
        savedSet := SuspendWindows.GetOwnPropDesc("_SetLock"), savedToggle := SuspendWindows.GetOwnPropDesc("ToggleOf")
        savedMatches := SuspendWindows.GetOwnPropDesc("Matches")
        calls := []
        try {
            SuspendWindows.DefineProp("_SetLock", { Call: (this, name, state) => calls.Push(name ":" state) })
            SuspendWindows.DefineProp("ToggleOf", { Call: (this, name) => 1 })   ; synced back on
            SuspendWindows.locks := Map("CapsLock", "AlwaysOff")
            SuspendWindows.titles := []                                          ; no listed window active
            SuspendWindows._Reassert()
            Assert.Equal("CapsLock:Off,CapsLock:AlwaysOff", Bindings_Tests.Joined(calls), "set back, then forced")
            calls.Length := 0
            SuspendWindows.titles := ["A"]
            SuspendWindows.DefineProp("Matches", { Call: (this) => true })
            SuspendWindows._Reassert()
            Assert.Equal(0, calls.Length, "focus is back on a listed window")
        } finally {
            SuspendWindows.DefineProp("_SetLock", savedSet), SuspendWindows.DefineProp("ToggleOf", savedToggle)
            SuspendWindows.DefineProp("Matches", savedMatches)
            SuspendWindows.locks := savedLocks, SuspendWindows.titles := savedTitles
        }
        Assert.Equal(0, SuspendWindows.Parse([]).problems.Length)
    }

    static Test_SuspendKeepsLocksOnlyAfterRelease() {
        Assert.True(SuspendWindows.NeedsCorrection(1, 0, false), "toggled on, key released")
        Assert.False(SuspendWindows.NeedsCorrection(1, 0, true), "still held as a modifier")
        Assert.False(SuspendWindows.NeedsCorrection(0, 0, false), "already off")
        Assert.True(SuspendWindows.NeedsCorrection(0, 1, false), "AlwaysOn")
        Assert.False(SuspendWindows.NeedsCorrection(1, 0, false, true), "waits for Ctrl/Alt/Shift/Win")
        Assert.False(SuspendWindows.NeedsCorrection(1, 0, false, false, SuspendWindows.MaxCorrections), "attempts are bounded")
    }

    static Test_SuspendLiftsOnlyForcedLockStates() {
        locks := SuspendWindows.ForcedLocks(Map("CapsLock", "AlwaysOff", "NumLock", "On", "ScrollLock", ""))
        Assert.Equal(1, locks.Count)
        Assert.Equal("AlwaysOff", locks["CapsLock"])
        Assert.Equal(0, SuspendWindows.ForcedLocks(Map()).Count)
    }

    static Test_AllowSimulatedModifierChordsAcceptInjectedKeys() {
        Bindings_Tests.Load('{ "modifiers": { "relay": { "key": "F17" } }, "bindings": [',
            '{ "keys": "<^V", "modifier": "relay", "allowSimulated": true, "action": "t.a" },',
            '{ "keys": "<^V", "modifier": "relay", "action": "t.b", "whenActive": "x" } ] }')
        Assert.Equal("LCtrl", Bindings_Tests.Joined(Bindings.PhysicalMods(Bindings.specs[1])), "Ctrl is still required")
        Assert.True(InStr(Bindings.ContextKey(Bindings.specs[1]), "|simmod") > 0)
        Assert.False(InStr(Bindings.ContextKey(Bindings.specs[2]), "|simmod") > 0)
        saved := Bindings.LogicalKeyDown, savedPhysical := Bindings.PhysicalKeyDown
        try {
            Bindings.PhysicalKeyDown := (k) => false   ; independent of the real keyboard
            Bindings.LogicalKeyDown := (k) => k = "F17" || k = "LCtrl"
            modifier := { key: "F17", remoteKey: "" }
            Assert.True(Bindings.ModifierDown(modifier, true), "a held injected modifier key counts")
            Assert.False(Bindings.ModifierDown(modifier), "only for bindings that allow simulated keys")
            Assert.True(Bindings.AllPhysicallyDown(["LCtrl"], true), "an injected Ctrl counts")
            Assert.False(Bindings.AllPhysicallyDown(["LCtrl"]))
            Assert.False(Bindings.AllPhysicallyDown(["LShift"], true), "a key nobody holds never counts")
            Assert.True(Bindings.SimulatedModifierKey("F17"))
            Assert.True(Bindings.HeldKey("F17"), "holds last while the injected modifier key is down")
            Assert.False(Bindings.HeldKey("LCtrl"), "only modifier keys with simulated bindings")
        } finally {
            Bindings.LogicalKeyDown := saved, Bindings.PhysicalKeyDown := savedPhysical
        }
    }

    static Test_SimulatedKeysDecide() {
        Assert.True(SimulatedKeys.Decide(false, 0x56, 0x56, 0, 1000), "typed keys fire")
        Assert.False(SimulatedKeys.Decide(true, 0x56, 0x56, 5, 1000), "a fresh injected event for the key is blocked")
        Assert.True(SimulatedKeys.Decide(true, 0x41, 0x56, 5, 1000), "a different key's event proves nothing")
        Assert.True(SimulatedKeys.Decide(true, 0x56, 0x56, 1500, 1000), "a stale event proves nothing")
        Assert.True(SimulatedKeys.Decide(true, 0x56, 0, 5, 1000), "unknown hotkey key is allowed")
        Assert.False(SimulatedKeys.Decide(true, 0xA2, 0x11, 5, 1000), "LCtrl event matches a Ctrl hotkey")
        Assert.True(SimulatedKeys.Decide(true, 0xA3, 0xA2, 5, 1000), "RCtrl event does not match LCtrl")
    }

    static Test_RemoteWindowsSettingIsParsed() {
        problems := Bindings_Tests.Load('{ "settings": { "remoteWindows": ["ahk_exe mstsc.exe", "", 5] } }')
        Assert.Equal(1, Bindings.remoteWindows.Length)
        Assert.Equal("ahk_exe mstsc.exe", Bindings.remoteWindows[1])
        Assert.Equal(2, problems.Length, "empty and non-string entries are reported")
        Assert.Contains(problems[1], "settings.remoteWindows")
        Assert.Equal(1, RemoteSessions.Parse("ahk_exe a.exe").titles.Length, "a single string is accepted")
        Assert.Equal(0, RemoteSessions.Parse("").titles.Length)
    }

    static Test_RemoteSessionWaitsWhileKeysAreHeld() {
        Assert.True(RemoteSessions.MustWait(true, 1), "a key pressed since activation is held")
        Assert.False(RemoteSessions.MustWait(true, 0))
        Assert.False(RemoteSessions.MustWait(false, 1), "without our hook there is nothing to go by")
        Assert.False(RemoteSessions.MustWait(true, 1, 10000, 10000), "gives up in case the client swallowed the release")
    }

    static Test_ForgetHeldKeysResetsHookState() {
        resets := 0
        saved := RemoteSessions.ResetHook
        RemoteSessions.ResetHook := () => resets++
        SimulatedKeys.down[0x14] := A_TickCount
        SimulatedKeys.winDown := { L: A_TickCount, R: 0 }
        try {
            Bindings.ForgetHeldKeys()
        } finally {
            RemoteSessions.ResetHook := saved
        }
        Assert.Equal(1, resets, "AutoHotkey's hook is re-installed, which resets its key state")
        Assert.Equal(0, SimulatedKeys.down.Count, "keys our hook saw go down are forgotten")
        Assert.Equal(0, SimulatedKeys.winDown.L, "a held Win key is forgotten")
    }

    static Test_HeldKeysForgottenOnUnlockAndResume() {
        resets := 0, done := []
        saved := RemoteSessions.ResetHook
        RemoteSessions.ResetHook := () => resets++
        Schedules.Reset([])
        try {
            Bindings.WatchHeldKeys((event, failure) => done.Push(event ":" failure))
            Schedules.Fire("unlock")
            Assert.Equal(1, resets, "unlock forgets held keys")
            Schedules.Fire("resume")
            Assert.Equal(2, resets, "resume forgets held keys")
            Schedules.Fire("lock")
            Assert.Equal(2, resets, "lock doesn't: keys are still held then")
            Assert.Equal(["unlock:", "resume:"], done)
        } finally {
            RemoteSessions.ResetHook := saved
            Schedules.Reset([])
        }
    }

    static Test_ForgetHeldKeysReportsHookResetFailure() {
        saved := RemoteSessions.ResetHook
        RemoteSessions.ResetHook := () => Bindings_Tests._ThrowNoHook()
        try {
            Assert.Equal("no hook", Bindings.ForgetHeldKeys())
        } finally {
            RemoteSessions.ResetHook := saved
        }
    }

    static _ThrowNoHook() {
        throw Error("no hook")
    }

    static Test_RemoteSessionForwardsModifierAsRemoteKey() {
        idle := { pressed: false, released: false }
        held := RemoteSessions.Next(idle, "down", true)
        Assert.True(RemoteSessions.ShouldHold(held), "a press in a session holds remoteKey")
        Assert.True(RemoteSessions.Next(held, "down", true) == held, "auto-repeat changes nothing")
        let := RemoteSessions.Next(held, "release", true)
        Assert.False(RemoteSessions.ShouldHold(let), "a local binding releases it")
        Assert.True(RemoteSessions.Next(let, "down", true) == let, "auto-repeat does not press it again")
        Assert.False(RemoteSessions.ShouldHold(RemoteSessions.Next(let, "up", true)))
        Assert.True(RemoteSessions.ShouldHold(RemoteSessions.Next(RemoteSessions.Next(let, "up", true), "down", true)),
            "a new press holds it again")
        Assert.False(RemoteSessions.ShouldHold(RemoteSessions.Next(idle, "down", false)),
            "a press outside a session is not passed on")
        Assert.False(RemoteSessions.ShouldHold(RemoteSessions.Next(held, "up", false)))
    }

    static Test_RemoteSessionSyncSendsOnlyChanges() {
        m := { remoteKey: "F18", state: { pressed: true, released: true }, sent: false }
        RemoteSessions._Sync(m)
        Assert.False(m.sent, "a released modifier sends nothing")
    }

    static Test_ModifierRemoteKeyIsParsed() {
        problems := Bindings_Tests.Load('{ "modifiers": {',
            '"caps": { "key": "CapsLock", "remoteKey": "F18" },',
            '"apps": { "key": "AppsKey", "remoteKey": "NoSuchKey" },',
            '"plain": { "key": "ScrollLock" } } }')
        Assert.Equal(1, problems.Length)
        Assert.Contains(problems[1], "remoteKey")
        Assert.Equal("F18", Bindings.modifiers["caps"].remoteKey)
        Assert.Equal("", Bindings.modifiers["apps"].remoteKey, "an invalid remoteKey is dropped")
        list := Bindings.RemoteModifiers()
        Assert.Equal(1, list.Length)
        Assert.Equal("CapsLock", list[1].key)
        Assert.True(Bindings.ForwardableKey("CapsLock"))
        Assert.True(Bindings.ForwardableKey("LCtrl"))
        Assert.False(Bindings.ForwardableKey("Ctrl"), "either side would match")
        Assert.False(Bindings.ForwardableKey("NumpadEnter"), "shares Enter's key code")
        Assert.False(Bindings.ForwardableKey("XButton1"), "the hook only sees the keyboard")
        Assert.Equal("F18", list[1].remoteKey)
    }

    static Test_RemoteKeyCountsOnlyOutsideOwnSessions() {
        modifier := { key: "F17", remoteKey: "F18" }
        original := RemoteSessions.GetOwnPropDesc("IsActive")
        try {
            RemoteSessions.DefineProp("IsActive", { Call: (*) => false })
            Assert.False(Bindings.ModifierDown(modifier), "neither key is down in the test run")
            Assert.False(Bindings.ModifierDown({ key: "F17", remoteKey: "" }))
        } finally {
            RemoteSessions.DefineProp("IsActive", original)
        }
    }

    static Test_YieldToRemoteStandsAsideInSessions() {
        Bindings_Tests.Load('{ "modifiers": { "caps": { "key": "CapsLock" } }, "bindings": [',
            '{ "keys": "F13", "action": "t.a", "yieldToRemote": true },',
            '{ "keys": "F14", "action": "t.a" } ] }')
        Assert.True(Bindings.specs[1].yieldToRemote)
        Assert.False(Bindings.specs[2].yieldToRemote)
        Assert.Equal("", Bindings._Context(Bindings.specs[2]), "plain global binding stays context-free")
        ctx := Bindings._Context(Bindings.specs[1])
        Assert.NotEqual("", ctx)
        original := RemoteSessions.GetOwnPropDesc("IsActive")
        try {
            RemoteSessions.DefineProp("IsActive", { Call: (*) => false })
            Assert.True(ctx.Call("F13"), "fires outside remote sessions")
            RemoteSessions.DefineProp("IsActive", { Call: (*) => true })
            Assert.False(ctx.Call("F13"), "stands aside in a remote session")
        } finally {
            RemoteSessions.DefineProp("IsActive", original)
        }
    }

    static Test_ModifierBindingsReleaseTheKeyRemotelyFirst() {
        calls := []
        handler := Bindings._ReleasingRemote((*) => calls.Push("action"), "CapsLock")
        original := RemoteSessions.GetOwnPropDesc("ReleaseKey")
        try {
            RemoteSessions.DefineProp("ReleaseKey", { Call: (cls, key) => calls.Push("release " key) })
            handler("E")
        } finally {
            RemoteSessions.DefineProp("ReleaseKey", original)
        }
        Assert.Equal(2, calls.Length)
        Assert.Equal("release CapsLock", calls[1])
        Assert.Equal("action", calls[2])
    }

    static Test_BindingsRefuseSimulatedKeysUnlessAllowed() {
        Bindings_Tests.Load('{ "bindings": [',
            '{ "keys": "^V", "action": "t.a" },',
            '{ "keys": "F13", "action": "t.a", "allowSimulated": true } ] }')
        Assert.Equal("", Bindings._Context(Bindings.specs[1]), "off: global bindings stay context-free")
        Bindings._contexts := Bindings._CaseMap()
        Bindings.ignoreSimulated := true
        Assert.True(Bindings.ChecksSimulated(Bindings.specs[1]))
        Assert.False(Bindings.ChecksSimulated(Bindings.specs[2]))
        strict := Bindings._Context(Bindings.specs[1])
        Assert.Equal("", Bindings._Context(Bindings.specs[2]), "allowSimulated keeps a global binding context-free")
        saved := SimulatedKeys.last
        try {
            SimulatedKeys.enabled := true
            SimulatedKeys.last := { vk: GetKeyVK("V"), injected: true, up: false, time: A_TickCount & 0xFFFFFFFF }
            Assert.False(strict.Call("^V"), "an injected V doesn't fire ^V")
            SimulatedKeys.last := { vk: GetKeyVK("V"), injected: false, up: false, time: A_TickCount & 0xFFFFFFFF }
            Assert.True(strict.Call("^V"))
        } finally {
            SimulatedKeys.enabled := false
            SimulatedKeys.last := saved
        }
    }

    static Test_RowsUseModifierLabels() {
        Bindings_Tests.Load('{ "modifiers": { "caps": { "key": "CapsLock", "label": "Caps" } },',
            '"bindings": [ { "keys": "<^c", "modifier": "caps", "action": "t.a", "description": "Do it" } ] }')
        row := Bindings.Rows()[1]
        Assert.Equal("Caps+LCtrl+C", row.keys)
        Assert.Equal("Do it", row.description)
        Assert.Equal("t.a", row.action)
    }

    static Test_ApplyRegistersAndUnregisters() {
        Bindings_Tests.Load('{ "modifiers": { "caps": { "key": "CapsLock" } }, "bindings": [',
            '{ "keys": "F20", "action": "t.a" },',
            '{ "keys": "F20", "modifier": "caps", "action": "t.b" },',
            '{ "keys": "Space", "modifier": "caps", "action": "t.a", "onRelease": "t.b" },',
            '{ "keys": "F21", "gestures": { "tap": "t.a" } },',
            '{ "keys": "F22", "action": "t.a", "waitRelease": true } ] }')
        problems := Bindings.Apply()
        Assert.Equal(0, problems.Length, "apply problems: " (problems.Length ? problems[1] : ""))
        ; 5 bindings + 3 extra hotkeys for the hold binding's release tracking
        ; (repeat swallow, key up, modifier key up).
        Assert.Equal(8, Bindings._registered.Length)
        Bindings.UnregisterAll()
        Assert.Equal(0, Bindings._registered.Length)
    }

    static Test_InvalidKeyNameIsAProblemNotACrash() {
        Bindings_Tests.Load('{ "bindings": [ { "keys": "NotAKey123", "action": "t.a" } ] }')
        problems := Bindings.Apply()
        Assert.Equal(1, problems.Length)
        Assert.Contains(problems[1], "NotAKey123")
    }

    static Test_ModifierSuspendWhenActiveAcceptsStringOrList() {
        problems := Bindings_Tests.Load('{ "modifiers": {',
            '"a": { "key": "CapsLock", "suspendWhenActive": "ahk_exe One.exe" },',
            '"b": { "key": "F20", "suspendWhenActive": ["ahk_exe One.exe", "ahk_exe Two.exe"] },',
            '"c": { "key": "F21" } } }')
        Assert.Equal(0, problems.Length)
        Assert.Equal(1, Bindings.modifiers["a"].suspendWhenActive.Length)
        Assert.Equal("ahk_exe Two.exe", Bindings.modifiers["b"].suspendWhenActive[2])
        Assert.Equal(0, Bindings.modifiers["c"].suspendWhenActive.Length)
    }

    static Test_ModifierSuspendWhenActiveRejectsBadEntries() {
        problems := Bindings_Tests.Load('{ "modifiers": { "a": { "key": "CapsLock", "suspendWhenActive": ["", 5, "ahk_exe One.exe"] } } }')
        Assert.Equal(2, problems.Length)
        Assert.Contains(problems[1], "suspendWhenActive")
        Assert.Equal(1, Bindings.modifiers["a"].suspendWhenActive.Length)
    }

    static Test_ModifierSuspendedOnlyWhileListedWindowActive() {
        Bindings_Tests.Load('{ "modifiers": { "a": { "key": "CapsLock", "suspendWhenActive": "ahk_exe NoSuchHotkitProcess.exe" },',
            '"b": { "key": "F20" } } }')
        Assert.False(Bindings.ModifierSuspended(Bindings.modifiers["a"]))
        Assert.False(Bindings.ModifierSuspended(Bindings.modifiers["b"]))
        Bindings.modifiers["a"].suspendWhenActive.Push("A")  ; "A" = the active window
        if WinExist("A")
            Assert.True(Bindings.ModifierSuspended(Bindings.modifiers["a"]))
    }

    static Test_ContextsAreShared() {
        Bindings_Tests.Load('{ "modifiers": { "caps": { "key": "CapsLock" } }, "bindings": [',
            '{ "keys": "F20", "modifier": "caps", "action": "t.a" },',
            '{ "keys": "F21", "modifier": "caps", "action": "t.a" } ] }')
        Assert.True(Bindings._Context(Bindings.specs[1]) == Bindings._Context(Bindings.specs[2]))
        Assert.Equal("", Bindings._Context({ modifier: "", layers: [], group: "", whenActive: "" }))
    }

    static Test_ReturnValues() {
        cfg := Config.FromText('{ "bindings": [ { "action": "t.a" } ] }')
        Assert.Equal(1, Bindings.LoadConfig(cfg).Length, "LoadConfig returns the problem list")
        spec := Bindings.Add(Map("keys", "F14", "action", "t.a"))
        Assert.Equal("F14", spec.keys)
        Assert.False(spec.waitRelease, "waitRelease defaults to false")
        Assert.Equal("", Bindings.Add(Map("action", "t.a")), "invalid bindings return an empty string")
        Assert.True(Bindings.Validate() == Bindings.problems, "Validate returns the problem list")
        Assert.Equal(2, Bindings.problems.Length)
    }

    static Test_RunAfterReleaseParses() {
        problems := Bindings_Tests.Load('{ "modifiers": { "caps": { "key": "CapsLock" } }, "bindings": [',
            '{ "keys": "E", "modifier": "caps", "action": "t.a", "runAfterRelease": true },',
            '{ "keys": "F20", "action": "t.a" } ] }')
        Assert.Equal(0, problems.Length, problems.Length ? problems[1] : "")
        Assert.True(Bindings.specs[1].runAfterRelease)
        Assert.False(Bindings.specs[2].runAfterRelease, "runAfterRelease defaults to false")
    }

    static Test_RunAfterReleaseRejectsOtherKinds() {
        problems := Bindings_Tests.Load('{ "bindings": [',
            '{ "keys": "F20", "action": "t.a", "onRelease": "t.b", "runAfterRelease": true },',
            '{ "keys": "F21", "gestures": { "tap": "t.a" }, "runAfterRelease": true },',
            '{ "keys": "F22 Up", "action": "t.a", "runAfterRelease": true } ] }')
        Assert.Equal(3, problems.Length)
        for p in problems
            Assert.Contains(p, "runAfterRelease")
        Assert.Equal(0, Bindings.specs.Length)
    }

    static Test_RunAfterReleaseWaitsForEveryChordKey() {
        saved := Bindings.ReleaseHeld
        held := Map("E", true, "CapsLock", true)
        runs := []
        try {
            Bindings.ReleaseHeld := (k, *) => held.Has(k) && held[k]
            state := { waiting: false }
            run := () => runs.Push(1)
            Assert.False(Bindings.RunIfReleased(["E", "CapsLock"], state, run))
            held["E"] := false
            Assert.False(Bindings.RunIfReleased(["E", "CapsLock"], state, run), "the modifier key is still held")
            Assert.Equal(0, runs.Length)
            held["CapsLock"] := false
            Assert.True(Bindings.RunIfReleased(["E", "CapsLock"], state, run))
            Assert.Equal(1, runs.Length)
            Assert.False(state.waiting)
        } finally {
            Bindings.ReleaseHeld := saved
        }
    }

    static Test_RunAfterReleaseKeysCoverTheWholeChord() {
        Bindings_Tests.Load('{ "modifiers": { "caps": { "key": "CapsLock" } }, "bindings": [',
            '{ "keys": "<^+E", "modifier": "caps", "action": "t.a", "runAfterRelease": true },',
            '{ "keys": "~a & Space", "action": "t.a", "runAfterRelease": true },',
            '{ "keys": "*#F20", "action": "t.a", "runAfterRelease": true },',
            '{ "keys": "b & ~Tab", "action": "t.a", "runAfterRelease": true },',
            '{ "keys": "^$", "action": "t.a", "runAfterRelease": true } ] }')
        Assert.Equal("E|CapsLock|LCtrl|Shift", Bindings_Tests.JoinKeys(Bindings.ReleaseKeys(Bindings.specs[1])))
        Assert.Equal("Space|a", Bindings_Tests.JoinKeys(Bindings.ReleaseKeys(Bindings.specs[2])), "custom prefix without ~")
        Assert.Equal("F20|Win", Bindings_Tests.JoinKeys(Bindings.ReleaseKeys(Bindings.specs[3])))
        Assert.Equal("Tab|b", Bindings_Tests.JoinKeys(Bindings.ReleaseKeys(Bindings.specs[4])), "custom suffix without ~")
        Assert.Equal("$|Ctrl", Bindings_Tests.JoinKeys(Bindings.ReleaseKeys(Bindings.specs[5])), "a literal $ key stays")
    }

    static Test_RunAfterReleaseWaitsForRemoteKey() {
        Bindings_Tests.Load('{ "modifiers": { "caps": { "key": "CapsLock", "remoteKey": "F18" } }, "bindings": [',
            '{ "keys": "E", "modifier": "caps", "action": "t.a", "runAfterRelease": true } ] }')
        keys := Bindings.WithRemoteKeys(Bindings.ReleaseKeys(Bindings.specs[1]))
        Assert.Equal("E|CapsLock|F18", Bindings_Tests.JoinKeys(keys))
    }

    static Test_RunAfterReleaseCountsSimulatedHolds() {
        saved := Bindings.LogicalKeyDown
        try {
            Bindings.LogicalKeyDown := (k) => k = "F20"
            Assert.True(Bindings.IsReleaseHeld("F20", true), "a simulated hold counts with allowSimulated")
            Bindings.LogicalKeyDown := (k) => k = "RWin"
            Assert.True(Bindings.IsReleaseHeld("Win", true), "Win is either Win key")
        } finally {
            Bindings.LogicalKeyDown := saved
        }
    }

    static Test_RunAfterReleaseClearsItsTimer() {
        saved := Bindings.ReleaseHeld
        held := true
        runs := []
        try {
            Bindings.ReleaseHeld := (k, *) => held
            state := { waiting: false, timer: "" }
            Bindings.RunAfterRelease(["E"], state, () => runs.Push(1))
            Assert.True(state.timer != "", "waits on a timer while held")
            timer := state.timer
            SetTimer(timer, 0)   ; run it by hand, so the live timer can't race the test
            held := false
            timer.Call()
            Assert.Equal(1, runs.Length)
            Assert.Equal("", state.timer, "the timer is dropped once it ran")
        } finally {
            Bindings.ReleaseHeld := saved
        }
    }

    static Test_RunAfterReleaseSkipsWhenContextIsGone() {
        Bindings_Tests.Load('{ "groups": { "g": {} }, "bindings": [',
            '{ "keys": "F20", "action": "t.a", "runAfterRelease": true, "whenActive": "ahk_exe NoSuchHotkitProcess.exe" },',
            '{ "keys": "F21", "action": "t.a", "runAfterRelease": true, "group": "g" },',
            '{ "keys": "F22", "action": "t.a", "runAfterRelease": true } ] }')
        Assert.False(Bindings.StillApplies(Bindings.specs[1]), "its window is no longer active")
        Assert.True(Bindings.StillApplies(Bindings.specs[2]))
        Bindings.SetGroup("g", false)
        Assert.False(Bindings.StillApplies(Bindings.specs[2]), "its group was turned off")
        Assert.True(Bindings.StillApplies(Bindings.specs[3]))
    }

    static Test_RunAfterReleaseCancelledByEndPending() {
        saved := Bindings.ReleaseHeld
        runs := []
        try {
            Bindings.ReleaseHeld := (k, *) => true
            state := { waiting: false, timer: "" }
            Bindings._releaseStates.Push(state)
            Bindings.RunAfterRelease(["E"], state, () => runs.Push(1))
            Assert.True(state.waiting)
            Bindings.EndPending()
            Assert.False(state.waiting, "suspension drops the waiting action")
            Assert.Equal("", state.timer)
            Assert.Equal(0, runs.Length)
        } finally {
            Bindings.ReleaseHeld := saved
            Bindings._releaseStates := []
        }
    }

    static Test_RunAfterReleaseRejectsWinChordOnModifier() {
        problems := Bindings_Tests.Load('{ "modifiers": { "caps": { "key": "CapsLock" } }, "bindings": [',
            '{ "keys": "#1", "modifier": "caps", "action": "t.a", "runAfterRelease": true },',
            '{ "keys": "#F20", "action": "t.a", "runAfterRelease": true } ] }')
        Assert.Equal(1, problems.Length, problems.Length ? problems[1] : "")
        Assert.Contains(problems[1], "runAfterRelease")
    }

    static Test_RunAfterReleaseRechecksLayer() {
        Bindings_Tests.Load('{ "layers": ["1", "2"], "bindings": [',
            '{ "keys": "F20", "layer": "1", "action": "t.a", "runAfterRelease": true } ] }')
        Bindings.SetLayer("1")
        Assert.True(Bindings.StillApplies(Bindings.specs[1]))
        Bindings.SetLayer("2")
        Assert.False(Bindings.StillApplies(Bindings.specs[1]), "its layer is no longer active")
    }

    static Test_RunAfterReleaseSkipsOverriddenBinding() {
        Bindings_Tests.Load('{ "layers": ["1", "2"], "bindings": [',
            '{ "keys": "F20", "action": "t.a", "runAfterRelease": true },',
            '{ "keys": "F20", "layer": "2", "action": "t.b" } ] }')
        Bindings.SetLayer("1")
        Assert.True(Bindings.StillApplies(Bindings.specs[1]))
        Bindings.SetLayer("2")
        Assert.False(Bindings.StillApplies(Bindings.specs[1]), "layer 2 overrides it")
    }

    static Test_RunAfterReleaseWaitsOutALatch() {
        Bindings_Tests.Load('{ "bindings": [ { "keys": "F20", "action": "t.a", "runAfterRelease": true } ] }')
        state := Bindings.NewKeyState()
        state.active := true, state.hook := { InProgress: true }
        Bindings._latchStates.Push(state)
        try {
            Assert.False(Bindings.StillApplies(Bindings.specs[1]), "a waiting latch blocks it")
        } finally {
            Bindings._latchStates := []
        }
        Assert.True(Bindings.StillApplies(Bindings.specs[1]))
    }

    static JoinKeys(keys) {
        out := ""
        for k in keys
            out .= (out = "" ? "" : "|") k
        return out
    }

    static Test_RunAfterReleaseIgnoresPressesWhileWaiting() {
        saved := Bindings.ReleaseHeld
        runs := []
        try {
            Bindings.ReleaseHeld := (k, *) => false
            state := { waiting: true, timer: "" }
            Bindings.RunAfterRelease(["E"], state, () => runs.Push(1))
            Assert.Equal(0, runs.Length, "a press while waiting doesn't run again")
            state.waiting := false
            Bindings.RunAfterRelease(["E"], state, () => runs.Push(1))
            Assert.Equal(1, runs.Length, "runs at once when nothing is held")
            Assert.False(state.waiting)
        } finally {
            Bindings.ReleaseHeld := saved
        }
    }

    static Test_GroupsDefaultToEnabled() {
        Bindings_Tests.Load('{ "groups": { "g": { "description": "Gee" } } }')
        Assert.True(Bindings.GroupEnabled("g"))
    }

    static Test_BindingDoesNotRedefineExplicitGroup() {
        Bindings_Tests.Load('{ "groups": { "g": { "enabled": false, "description": "Gee" } },',
            '"bindings": [ { "keys": "F13", "action": "t.a", "group": "g" } ] }')
        Assert.False(Bindings.GroupEnabled("g"), "a binding must not reset its group's state")
        Assert.Equal("Gee", Bindings.groups["g"].description)
    }

    static Test_RowsActiveState() {
        Bindings_Tests.Load('{ "groups": { "off": { "enabled": false } },',
            '"bindings": [ { "keys": "F13", "action": "t.a" }, { "keys": "F14", "action": "t.a", "group": "off" } ] }')
        rows := Bindings.Rows()
        Assert.True(rows[1].active, "ungrouped bindings are always active")
        Assert.False(rows[2].active)
    }

    ; ---------------- Switchable layers ----------------

    static Test_LayersFromListKeepOrderAndDefaultToFirst() {
        problems := Bindings_Tests.Load('{ "layers": ["2", "1", 10] }')
        Assert.Equal(0, problems.Length)
        Assert.Equal("2,1,10", Bindings_Tests.Join(Bindings.layerOrder))
        Assert.Equal("2", Bindings.activeLayer)
        Assert.Equal("Layer 10", Bindings.layers["10"].label)
    }

    static Test_LayersFromObjectUseNaturalOrderAndDefault() {
        problems := Bindings_Tests.Load('{ "layers": { "10": {}, "2": { "label": "Games", "description": "Gaming keys" },',
            '"b": {}, "1": {}, "a": { "default": true } } }')
        Assert.Equal(0, problems.Length)
        Assert.Equal("1,2,10,a,b", Bindings_Tests.Join(Bindings.layerOrder))
        Assert.Equal("a", Bindings.activeLayer)
        Assert.Equal("Games", Bindings.layers["2"].label)
        Assert.Equal("Gaming keys", Bindings.layers["2"].description)
        Assert.Equal("a", Bindings.layers["A"].label)
    }

    static Test_NoLayersMeansNoActiveLayer() {
        Bindings_Tests.Load('{ "bindings": [ { "keys": "F13", "action": "t.a" } ] }')
        Assert.Equal("", Bindings.activeLayer)
        Assert.True(Bindings.Rows()[1].onLayer)
    }

    static Test_BadLayerDefinitionsAreReported() {
        problems := Bindings_Tests.Load('{ "layers": ["1", "", {}] }')
        Assert.Equal(2, problems.Length)
        Bindings.Reset()
        problems := Bindings_Tests.Load('{ "layers": { "1": [] } }')
        Assert.Contains(problems[1], "settings must be an object")
        Bindings.Reset()
        problems := Bindings_Tests.Load('{ "layers": "1" }')
        Assert.Contains(problems[1], "'layers' must be")
    }

    static Test_BindingLayerAcceptsNameNumberOrList() {
        problems := Bindings_Tests.Load('{ "layers": ["1", "2", "3"], "bindings": [',
            '{ "keys": "F13", "action": "t.a", "layer": "1" },',
            '{ "keys": "F14", "action": "t.a", "layer": 2 },',
            '{ "keys": "F15", "action": "t.a", "layer": ["1", 3, "1"] },',
            '{ "keys": "F16", "action": "t.a" },',
            '{ "keys": "F17", "action": "t.a", "layer": "nope" },',
            '{ "keys": "F18", "action": "t.a", "layer": ["1", "nope"] } ] }')
        Assert.Equal(2, problems.Length)
        Assert.Contains(problems[1], "unknown layer 'nope'")
        Assert.Equal(4, Bindings.specs.Length)
        Assert.Equal("1", Bindings_Tests.Join(Bindings.specs[1].layers))
        Assert.Equal("2", Bindings_Tests.Join(Bindings.specs[2].layers))
        Assert.Equal("1,3", Bindings_Tests.Join(Bindings.specs[3].layers))
        Assert.Equal(0, Bindings.specs[4].layers.Length)
    }

    static Test_SetLayerAndRowsFollowActiveLayer() {
        Bindings_Tests.Load('{ "layers": ["1", "2"], "bindings": [',
            '{ "keys": "F13", "action": "t.a", "layer": "1" },',
            '{ "keys": "F14", "action": "t.a", "layer": "2" },',
            '{ "keys": "F15", "action": "t.a" } ] }')
        rows := Bindings.Rows()
        Assert.True(rows[1].onLayer && rows[1].active)
        Assert.False(rows[2].onLayer || rows[2].active)
        Assert.True(rows[3].onLayer)
        Assert.Equal("Layer 2", rows[2].layers)
        Assert.Equal("2", Bindings.SetLayer(2))
        rows := Bindings.Rows()
        Assert.False(rows[1].active)
        Assert.True(rows[2].active)
        Assert.Throws(() => Bindings.SetLayer("9"), "Unknown layer")
        Assert.Equal("2", Bindings.activeLayer, "a failed switch keeps the layer")
    }

    static Test_DefaultLayerIsRememberedAndSurvivesSwitches() {
        Bindings_Tests.Load('{ "layers": { "1": {}, "2": { "default": true } } }')
        Assert.Equal("2", Bindings.defaultLayer)
        Bindings.SetLayer("1")
        Assert.Equal("2", Bindings.defaultLayer, "switching layers keeps the default")
        Bindings.Reset()
        Assert.Equal("", Bindings.defaultLayer)
    }

    static Test_LayerHasBindingsCountsOnlyLayerLimitedBindings() {
        Bindings_Tests.Load('{ "layers": ["1", "2", "3"], "bindings": [',
            '{ "keys": "F13", "action": "t.a", "layer": "1" },',
            '{ "keys": "F14", "action": "t.a", "layer": ["1", "3"] },',
            '{ "keys": "F15", "action": "t.a" } ] }')
        Assert.True(Bindings.LayerHasBindings(Bindings.specs, "1"))
        Assert.True(Bindings.LayerHasBindings(Bindings.specs, "3"))
        Assert.False(Bindings.LayerHasBindings(Bindings.specs, "2"), "every-layer bindings don't count")
        Assert.False(Bindings.LayerHasBindings([], "1"))
    }

    static Test_StepLayerWraps() {
        order := ["1", "2", "3"]
        Assert.Equal("2", Bindings.StepLayer(order, "1", 1))
        Assert.Equal("1", Bindings.StepLayer(order, "3", 1))
        Assert.Equal("3", Bindings.StepLayer(order, "1", -1))
        Assert.Equal("1", Bindings.StepLayer(order, "missing", 1))
        Assert.Equal("", Bindings.StepLayer([], "1", 1))
    }

    static Test_LayerConflicts() {
        problems := Bindings_Tests.Load('{ "layers": ["1", "2"], "bindings": [',
            '{ "keys": "F13", "action": "t.a", "layer": "1" },',
            '{ "keys": "F13", "action": "t.a", "layer": "2" },',
            '{ "keys": "F13", "action": "t.a" },',
            '{ "keys": "F14", "action": "t.a", "layer": ["1", "2"] },',
            '{ "keys": "F14", "action": "t.a", "layer": "2" } ] }')
        Assert.Equal(1, problems.Length, "only overlapping layer lists conflict")
        Assert.Contains(problems[1], "'F14'")
    }

    static Test_LayerContextFollowsActiveLayer() {
        Bindings_Tests.Load('{ "layers": ["1", "2"], "bindings": [',
            '{ "keys": "F13", "action": "t.a", "layer": "1" },',
            '{ "keys": "F14", "action": "t.a", "layer": "1" },',
            '{ "keys": "F15", "action": "t.a", "layer": ["1", "2"] } ] }')
        one := Bindings._Context(Bindings.specs[1])
        Assert.True(one == Bindings._Context(Bindings.specs[2]), "same layer shares a context")
        both := Bindings._Context(Bindings.specs[3])
        Assert.True(one() && both())
        Bindings.SetLayer("2")
        Assert.False(one())
        Assert.True(both())
    }

    static Test_ApplyRegistersLayerBindingsFirst() {
        Bindings_Tests.Load('{ "layers": ["1"], "bindings": [',
            '{ "keys": "F20", "action": "t.a" },',
            '{ "keys": "F20", "action": "t.b", "layer": "1" } ] }')
        problems := Bindings.Apply()
        Assert.Equal(0, problems.Length)
        Assert.True(IsObject(Bindings._registered[1].context), "layer binding registered first")
        Assert.Equal("", Bindings._registered[2].context)
    }

    static Test_LegacyKeyedLayerBecomesModifier() {
        problems := Bindings_Tests.Load('{ "layers": { "caps": { "key": "CapsLock" }, "1": {} }, "bindings": [',
            '{ "keys": "F13", "action": "t.a", "layer": "caps" },',
            '{ "keys": "F14", "action": "t.a", "layer": "1" } ] }')
        Assert.Equal(1, problems.Length)
        Assert.Contains(problems[1], "now modifiers")
        Assert.Equal("caps", Bindings.specs[1].modifier)
        Assert.Equal(0, Bindings.specs[1].layers.Length)
        Assert.Equal("1", Bindings.layerOrder[1])
        Assert.Equal(1, Bindings.layerOrder.Length)
    }

    static Test_LegacyLayerWithEmptyKeyIsReportedNotThrown() {
        problems := Bindings_Tests.Load('{ "layers": { "caps": { "key": "" } }, "bindings": [ { "keys": "F13", "action": "t.a" } ] }')
        Assert.Contains(problems[1], "has no key")
        Assert.Equal(1, Bindings.specs.Length)
    }

    static Test_LayerListsWithCommasGetDistinctContexts() {
        Bindings_Tests.Load('{ "layers": ["a", "b", "a,b"], "bindings": [',
            '{ "keys": "F13", "action": "t.a", "layer": "a,b" },',
            '{ "keys": "F14", "action": "t.a", "layer": ["a", "b"] } ] }')
        one := Bindings._Context(Bindings.specs[1])
        two := Bindings._Context(Bindings.specs[2])
        Assert.False(one == two)
        Assert.False(one())
        Assert.True(two())
    }

    static Test_LegacyShorthandLayerBecomesModifier() {
        problems := Bindings_Tests.Load('{ "layers": { "caps": "CapsLock" }, "bindings": [ { "keys": "F13", "action": "t.a", "layer": "caps" } ] }')
        Assert.Equal(1, problems.Length)
        Assert.Contains(problems[1], "now modifiers")
        Assert.Equal("CapsLock", Bindings.modifiers["caps"].key)
        Assert.Equal("caps", Bindings.specs[1].modifier)
        Assert.Equal(0, Bindings.layerOrder.Length)
    }

    static Test_EmptyLayerListIsReported() {
        problems := Bindings_Tests.Load('{ "layers": ["1"], "bindings": [ { "keys": "F13", "action": "t.a", "layer": [] } ] }')
        Assert.Contains(problems[1], "empty list")
        Assert.Equal(0, Bindings.specs.Length)
    }

    static Test_RowsMarkOverriddenEveryLayerBindings() {
        Bindings_Tests.Load('{ "layers": ["1", "2"], "bindings": [',
            '{ "keys": "F13", "action": "t.a" },',
            '{ "keys": "F13", "action": "t.b", "layer": "2" } ] }')
        rows := Bindings.Rows()
        Assert.True(rows[1].onLayer && !rows[1].overridden, "not overridden on layer 1")
        Bindings.SetLayer("2")
        rows := Bindings.Rows()
        Assert.True(rows[1].overridden)
        Assert.False(rows[1].onLayer || rows[1].active)
        Assert.True(rows[2].onLayer && rows[2].active)
    }

    static Test_WinChordHelpers() {
        Assert.Equal("any", Bindings.WinSide(["Win"]))
        Assert.Equal("L", Bindings.WinSide(["LAlt", "LWin"]))
        Assert.Equal("", Bindings.WinSide(["Ctrl", "Shift"]))
        Assert.True(Bindings.ExactMods(["Win"], true, (k) => true), "a wildcard accepts extra modifiers")
        Assert.False(Bindings.ExactMods(["Win"], false, (k) => k = "Shift"), "Shift is extra")
        Assert.True(Bindings.ExactMods(["Win", "LAlt"], false, (k) => k = "Alt"), "LAlt covers Alt")
        Assert.True(Bindings.ExactMods(["Win"], false, (k) => false))
        Assert.True(SimulatedKeys.IsHeld(1000, 1500, 10000))
        Assert.False(SimulatedKeys.IsHeld(0, 1500, 10000), "0 means up")
        Assert.False(SimulatedKeys.IsHeld(1000, 20000, 10000), "a long-quiet Win counts as released")
    }

    static Test_WinChordsAreModifierBindingsWithWin() {
        Bindings_Tests.Load('{ "modifiers": { "caps": { "key": "CapsLock" } }, "bindings": [',
            '{ "modifier": "caps", "keys": "*#1", "action": "t.a" },',
            '{ "modifier": "caps", "keys": "1", "action": "t.a" },',
            '{ "modifier": "caps", "keys": "*2", "action": "t.a" },',
            '{ "modifier": "caps", "keys": "#3 up", "action": "t.a" },',
            '{ "keys": "#4", "action": "t.a" } ] }')
        Assert.True(Bindings.IsWinChord(Bindings.specs[1]))
        Assert.False(Bindings.IsWinChord(Bindings.specs[2]), "no Win")
        Assert.False(Bindings.IsWinChord(Bindings.specs[4]), "release hotkeys stay with AutoHotkey")
        Assert.False(Bindings.IsWinChord(Bindings.specs[5]), "no held modifier")
        Assert.False(Bindings.RefusesSwallowedWin(Bindings.specs[1]), "Win chords run through InterceptKey")
        Assert.True(Bindings.RefusesSwallowedWin(Bindings.specs[2]), "CapsLock+1 must not fire for CapsLock+Win+1")
        Assert.False(Bindings.RefusesSwallowedWin(Bindings.specs[3]), "wildcards accept Win anyway")
        Assert.False(Bindings.RefusesSwallowedWin(Bindings.specs[5]), "only bindings on a held modifier")
        Assert.False(Bindings._Context(Bindings.specs[2]) == Bindings._Context(Bindings.specs[3]),
            "a binding that refuses a swallowed Win gets its own context")
        problems := Bindings.Apply()
        Assert.Equal(0, problems.Length, problems.Length ? problems[1] : "")
        Assert.Equal(1, Bindings._winChords.Length)
        Assert.Equal(GetKeyVK("1"), Bindings._winChords[1].vk)
        Assert.True(Bindings.HasWinChords())
        Bindings.UnregisterAll()
        Assert.False(Bindings.HasWinChords())
    }

    static FakeChord(runs, keys, mods, wildcard, extra := "") {
        c := { vk: 0x31, matchVk: true, sc: 0x02, spec: { keys: keys, waitRelease: false }, context: "", mods: mods,
            wildcard: wildcard, passThrough: false, winSide: "any", run: () => runs.Push(keys) }
        if (extra != "") {
            for k, v in extra.OwnProps()
                c.%k% := v
        }
        return c
    }

    static Test_InterceptKeyTakesWinChordsWhileWinIsSwallowed() {
        runs := []
        saved := SimulatedKeys.winDown
        savedDown := Bindings.PhysicalKeyDown, savedMask := Bindings.SendWinMask
        try {
            SimulatedKeys.enabled := true
            Bindings.PhysicalKeyDown := (k) => false
            Bindings.SendWinMask := (*) => 0
            chord := (keys, mods, wildcard, extra := "") => Bindings_Tests.FakeChord(runs, keys, mods, wildcard, extra)
            Bindings._winChords := [chord("*#1", ["Win"], true)]
            SimulatedKeys.winDown := { L: 0, R: 0 }
            Assert.False(Bindings.InterceptKey(0x31, 0x02, false, false), "Win not held: AutoHotkey handles the key")
            SimulatedKeys.winDown := { L: A_TickCount, R: 0 }
            Assert.False(Bindings.InterceptKey(0x32, 0x03, false, false), "no chord on this key")
            Assert.False(Bindings.InterceptKey(0x5B, 0x15B, false, false), "Win itself passes")
            Assert.False(Bindings.InterceptKey(0x31, 0x02, false, true), "injected keys pass")
            Assert.False(Bindings.InterceptKey(0x31, 0x4F, false, false), "same virtual key, other scan code")
            Assert.True(Bindings.InterceptKey(0x31, 0x02, false, false), "the chord's key is taken")
            Assert.False(Bindings.InterceptKey(0x31, 0x02, false, true), "the action's own output passes")
            Assert.False(Bindings.InterceptKey(0x31, 0x02, true, true), "and its release")
            Sleep(30)
            Assert.True(Bindings.InterceptKey(0x31, 0x02, false, false), "auto-repeat is taken")
            Assert.True(Bindings.InterceptKey(0x31, 0x02, true, false), "the typed release is taken")
            Assert.False(Bindings.InterceptKey(0x31, 0x02, true, false), "a later release passes")
            Sleep(50)
            Assert.Equal(2, runs.Length, "the binding runs on the press and on auto-repeat")

            runs := []
            Bindings._winChords := [chord("*#1", ["Win"], true), chord("#1", ["Win"], false)]
            Assert.True(Bindings.InterceptKey(0x31, 0x02, false, false))
            Bindings.InterceptKey(0x31, 0x02, true, false)
            Sleep(50)
            Assert.Equal("#1", runs.Length ? runs[1] : "", "the exact chord beats the wildcard")

            runs := []
            Bindings._winChords := [chord("~#1", ["Win"], false, { passThrough: true })]
            Assert.False(Bindings.InterceptKey(0x31, 0x02, false, false), "a pass-through chord leaves the key")
            Assert.False(Bindings.InterceptKey(0x31, 0x02, true, false))
            Sleep(50)
            Assert.Equal(1, runs.Length, "a pass-through chord still runs")

            Bindings._winChords := [chord("#1", ["Win"], false, { winSide: "R" })]
            Assert.False(Bindings.InterceptKey(0x31, 0x02, false, false), "a sided chord needs that Win key")

            Assert.False(Bindings.InWinChord())
            seen := ""
            Bindings._RunWinChord({ keys: "*#1" }, () => seen := Bindings.ThisHotkey() "|" Bindings.InWinChord())
            Assert.Equal("*#1|1", seen, "actions see the chord's keys and that Win was swallowed")
            Assert.False(Bindings.InWinChord())
        } finally {
            SimulatedKeys.enabled := false
            SimulatedKeys.winDown := saved
            Bindings.PhysicalKeyDown := savedDown, Bindings.SendWinMask := savedMask
            Bindings._winChords := []
            Bindings._winChordKeys := Map()
        }
    }

    static Test_UnknownModifierIsReported() {
        problems := Bindings_Tests.Load('{ "bindings": [ { "keys": "F13", "modifier": "x", "action": "t.a" } ] }')
        Assert.Contains(problems[1], "unknown modifier 'x'")
    }

    static Join(list) {
        out := ""
        for i, v in list
            out .= (i = 1 ? "" : ",") v
        return out
    }
}
; Stands in for an InputHook in latch tests.
class FakeLatchHook {
    __New() {
        this.opts := Map()
        this.started := false
        this.stopped := false
        this.InProgress := false
        this.EndReason := ""
        this.EndKey := ""
        this.OnEnd := ""
        this.OnKeyUp := ""
    }
    KeyOpt(keys, opts) => this.opts[keys] := opts
    Start() => (this.started := true, this.InProgress := true)
    Stop() => (this.stopped := true, this.InProgress := false)
    Finish(reason, key) => (this.EndReason := reason, this.EndKey := key, this.InProgress := false)
}

TestRunner.Add(Bindings_Tests)
