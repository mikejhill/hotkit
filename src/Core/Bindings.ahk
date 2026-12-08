#Requires AutoHotkey v2.0

#Include %A_LineFile%\..\ActionRegistry.ahk
#Include %A_LineFile%\..\..\Lib\HotkeyText.ahk
#Include %A_LineFile%\..\..\Lib\SimulatedKeys.ahk
#Include %A_LineFile%\..\..\Lib\RemoteSessions.ahk
#Include %A_LineFile%\..\..\Lib\SuspendWindows.ahk
#Include %A_LineFile%\..\Config.ahk

; Turns binding definitions (from config or plugins) into live hotkeys.
;
; A binding is a Map with:
;   keys         AutoHotkey hotkey notation, e.g. ">^>!PgUp", "LShift & Volume_Up"
;   action/args  action id and positional arguments            (simple binding)
;   gestures     {tap, doubleTap, hold, holdMs, doubleTapMs}   (multi-gesture key)
;   onRelease    action reference run when the key (or the binding's modifier
;                key) is released (press-and-hold)
;   onNextKey    action reference run on the next press of any other key, which
;                is consumed (press, then latch until the next key)
;   onCancel     with onNextKey: run instead when that next key is Escape
;   exclusive    name shared by hold/latch bindings: while one is active,
;                pressing another stops it instead of starting
;   waitRelease  wait for the key to be released after the action runs
;   allowSimulated  also fire on keys injected by programs (see SimulatedKeys)
;   yieldToRemote  stand aside while a remote session window is active, so the
;                key reaches the remote machine (see RemoteSessions)
;   modifier     name of a held key from "modifiers" (active while it is held)
;   layer        layer name, or list of names, from "layers" (active only while
;                one of them is the active layer; omitted = every layer)
;   group        name of a group that can be toggled on/off at runtime
;   whenActive   WinTitle; binding only fires while a matching window is active
;   description  shown in the shortcut overlay
;   enabled      false to skip
;
; Plan() validates without touching the system; Apply() registers hotkeys.
class Bindings {
    static specs := []
    static problems := []
    static modifiers := Bindings._CaseMap()
    ; Switchable layers: exactly one is active at a time.
    static layers := Bindings._CaseMap()
    static layerOrder := []
    static activeLayer := ""
    ; The layer active at startup: the one marked "default", else the first.
    static defaultLayer := ""
    static groups := Bindings._CaseMap()
    static _contexts := Bindings._CaseMap()
    static _registered := []
    ; exclusive name -> callback that stops the active hold/latch binding
    static _sessions := Bindings._CaseMap()
    ; Key that ended a latch: hold/latch starts are ignored until it is released,
    ; so stopping with a chord key doesn't immediately start again.
    static _rearmKey := ""
    static _latchStates := []
    ; Whether bindings ignore simulated (program-injected) keys; set from
    ; settings.ignoreSimulatedKeys before Apply().
    static ignoreSimulated := false
    ; WinTitles from settings.remoteWindows (see RemoteSessions).
    static remoteWindows := []
    ; WinTitles from settings.suspendWhenActive (see SuspendWindows).
    static suspendWindows := []
    static _rearmHook := ""
    ; key -> watchers for the shared "*key" and "~*key Up" hotkeys
    static _downWatchers := Bindings._CaseMap()
    static _upWatchers := Bindings._CaseMap()
    ; Creates the InputHook a latch binding waits on (replaced in tests).
    static LatchHookFactory := (*) => InputHook("L0 I V")
    ; Keys that never end a latch (they pass through to the focused app).
    static LatchIgnoredKeys := "{LCtrl}{RCtrl}{LShift}{RShift}{LAlt}{RAlt}{LWin}{RWin}"
    ; Win chords on a held modifier, run from the SimulatedKeys hook while
    ; another program's hook swallows Win (see InterceptKey).
    static _winChords := []
    ; "vk|sc" -> chord: keys whose press ran a Win chord, until released
    static _winChordKeys := Map()
    ; States of runAfterRelease bindings: { waiting, timer }
    static _releaseStates := []
    ; Replaced in tests: physical and logical key state, and the Start mask.
    static PhysicalKeyDown := (k) => GetKeyState(k, "P")
    static LogicalKeyDown := (k) => GetKeyState(k)
    ; Whether a key counts as held for runAfterRelease (replaced in tests).
    static ReleaseHeld := (k, simulated := false) => Bindings.IsReleaseHeld(k, simulated)
    static ReleasePollMs := 10
    static SendWinMask := (*) => (DllCall("keybd_event", "uchar", 0xE8, "uchar", 0, "uint", 0, "uptr", 0),
        DllCall("keybd_event", "uchar", 0xE8, "uchar", 0, "uint", 2, "uptr", 0))
    static WinChordRepeatGapMs := 1500
    ; The hotkey of the Win chord being run, for actions that read A_ThisHotkey.
    static _thisHotkey := ""
    static _thisHotkeyBase := ""

    static _CaseMap() {
        m := Map()
        m.CaseSense := "Off"
        return m
    }

    static Reset() {
        Bindings.UnregisterAll()
        Bindings.specs := []
        Bindings.problems := []
        Bindings.modifiers := Bindings._CaseMap()
        Bindings.layers := Bindings._CaseMap()
        Bindings.layerOrder := []
        Bindings.activeLayer := ""
        Bindings.defaultLayer := ""
        Bindings.groups := Bindings._CaseMap()
        Bindings._contexts := Bindings._CaseMap()
        Bindings._sessions := Bindings._CaseMap()
        Bindings._rearmKey := ""
        Bindings.ignoreSimulated := false
        Bindings.remoteWindows := []
        Bindings.suspendWindows := []
        Bindings._thisHotkey := ""
    }

    ; Loads modifiers, layers, groups, and bindings from a Config. Returns
    ; problems found.
    static LoadConfig(cfg, source := "config") {
        for name, modifier in cfg.Section("modifiers")
            Bindings.DefineModifier(name, modifier)
        Bindings.DefineLayers(cfg.Get("layers", ""))
        for name, group in cfg.Section("groups")
            Bindings.DefineGroup(name, MapGet(group, "enabled", true), MapGet(group, "description", ""))
        remote := RemoteSessions.Parse(cfg.Get("settings.remoteWindows", ""))
        Bindings.remoteWindows := remote.titles
        for p in remote.problems
            Bindings.problems.Push(p)
        suspendCfg := SuspendWindows.Parse(cfg.Get("settings.suspendWhenActive", []))
        Bindings.suspendWindows := suspendCfg.titles
        for p in suspendCfg.problems
            Bindings.problems.Push(p)
        for index, raw in cfg.List("bindings")
            Bindings.Add(raw, source " #" index)
        return Bindings.problems
    }

    static DefineModifier(name, modifier) {
        key := (modifier is Map) ? MapGet(modifier, "key", "") : String(modifier)
        if (key = "") {
            Bindings.problems.Push("Modifier '" name "' has no key.")
            return
        }
        label := (modifier is Map) ? MapGet(modifier, "label", key) : key
        titles := []
        raw := (modifier is Map) ? MapGet(modifier, "suspendWhenActive", []) : []
        for title in (raw is Array ? raw : [raw]) {
            if (title is String && Trim(title) != "")
                titles.Push(title)
            else
                Bindings.problems.Push("Modifier '" name "': suspendWhenActive entries must be non-empty WinTitle strings.")
        }
        remoteKey := (modifier is Map) ? MapGet(modifier, "remoteKey", "") : ""
        if (remoteKey != "" && !(remoteKey is String && Bindings._IsKeyName(remoteKey) && Bindings._KeyboardKey(remoteKey))) {
            Bindings.problems.Push("Modifier '" name "': remoteKey must be a keyboard key name, such as F18.")
            remoteKey := ""
        } else if (remoteKey != "" && !Bindings.ForwardableKey(key)) {
            Bindings.problems.Push("Modifier '" name "': remoteKey needs a key with its own key code, such as CapsLock or LCtrl, not Ctrl/Shift/Alt or a numpad key that shares one.")
            remoteKey := ""
        }
        Bindings.modifiers[name] := { name: name, key: key, label: label, suspendWhenActive: titles, remoteKey: remoteKey }
    }

    ; Pure-ish: whether the keyboard hook can tell this key apart by its
    ; virtual key code alone (needed to pass it on as a remoteKey).
    static ForwardableKey(key) {
        vk := 0
        try vk := GetKeyVK(key)
        if (!vk || (vk >= 0x10 && vk <= 0x12) || !Bindings._KeyboardKey(key))
            return false
        ; A numpad key sharing its code with another key has a different scan code.
        try return GetKeySC(GetKeyName(Format("vk{:x}", vk))) = GetKeySC(key)
        return false
    }

    ; Mouse buttons have no scan code; only keyboard keys can be passed on.
    static _KeyboardKey(name) {
        try return GetKeySC(name) != 0
        return false
    }

    static _IsKeyName(name) {
        try return GetKeyVK(name) != 0
        return false
    }

    ; Modifiers with a remoteKey, for RemoteSessions.Start: [{ key, remoteKey }].
    static RemoteModifiers() {
        list := []
        for name, modifier in Bindings.modifiers
            if (modifier.HasOwnProp("remoteKey") && modifier.remoteKey != "")
                list.Push({ key: modifier.key, remoteKey: modifier.remoteKey })
        return list
    }

    ; keys plus the remoteKey of each modifier among them, for actions that
    ; watch the modifier being held (window cycling, taskbar.activate).
    static WithRemoteKeys(keys) {
        out := keys.Clone()
        for k in keys {
            for name, modifier in Bindings.modifiers {
                if (modifier.key = k && modifier.HasOwnProp("remoteKey") && modifier.remoteKey != "")
                    out.Push(modifier.remoteKey)
            }
        }
        return out
    }

    ; Whether a key counts as held: physically, or for a modifier's remoteKey
    ; the same way ModifierDown accepts it.
    static HeldKey(k) {
        if GetKeyState(k, "P")
            return true
        if (Bindings.SimulatedModifierKey(k) && Bindings.LogicalKeyDown.Call(k))
            return true
        if ((k = "LWin" || k = "RWin") && SimulatedKeys.WinHeld(SubStr(k, 1, 1)))
            return true
        for name, modifier in Bindings.modifiers {
            if (modifier.HasOwnProp("remoteKey") && modifier.remoteKey != "" && modifier.remoteKey = k)
                return GetKeyState(k) && !RemoteSessions.IsActive()
        }
        return false
    }

    ; Whether k is the key of a modifier that has a binding with
    ; allowSimulated: actions that last while it is held (window cycling,
    ; taskbar holds) then count it by logical state, as the binding did.
    static SimulatedModifierKey(k) {
        for spec in Bindings.specs {
            if (spec.modifier != "" && Bindings.AllowsSimulated(spec) && Bindings.modifiers.Has(spec.modifier)
                && Bindings.modifiers[spec.modifier].key = k)
                return true
        }
        return false
    }

    ; Pure-ish: whether a held modifier counts as down. The key itself must be
    ; physically down. Its remoteKey (pressed for us by the hotkit of a machine
    ; whose remote session we are in) counts too, by logical state since a
    ; remote client may inject it, but never while we are the one forwarding,
    ; that is, while one of our own remote session windows is active.
    ; With simulated (a binding that sets allowSimulated), the key counts by
    ; logical state too, so a key another program holds down, such as a relay
    ; key forwarded by a remote client, works as the modifier.
    static ModifierDown(modifier, simulated := false) {
        if GetKeyState(modifier.key, "P")
            return true
        logicalDown := Bindings.LogicalKeyDown
        if (simulated && logicalDown(modifier.key))
            return true
        return modifier.HasOwnProp("remoteKey") && modifier.remoteKey != ""
            && GetKeyState(modifier.remoteKey) && !RemoteSessions.IsActive()
    }

    ; True when a window listed in the modifier's suspendWhenActive is active.
    ; Some windows (anti-keylogging protection) feed scrambled keystrokes to
    ; keyboard hooks, so modifier bindings would fire on random keys there.
    static ModifierSuspended(modifier) {
        for title in modifier.suspendWhenActive
            if WinActive(title)
                return true
        return false
    }

    ; "layers" is a list of names (["1", "2"]) or an object of name -> settings
    ; ({ "1": { "label": "Main", "default": true } }). Objects list in natural
    ; name order (2 before 10). The default layer is the one marked "default",
    ; else the first. An entry with a "key", or a plain key string, is a
    ; held-key modifier from before modifiers had their own section: it still
    ; works, and is reported.
    static DefineLayers(raw) {
        entries := []
        if (raw is Array) {
            for name in raw {
                if (!IsObject(name) && Trim(String(name)) != "")
                    entries.Push({ name: String(name), def: Map() })
                else
                    Bindings.problems.Push("layers: entries must be non-empty names.")
            }
        } else if (raw is Map) {
            for name, def in raw {
                ; A key as the whole value ("caps": "CapsLock") was shorthand too.
                if ((def is Map && def.Has("key")) || (!IsObject(def) && def != "")) {
                    Bindings.DefineModifier(name, def)
                    if !Bindings.modifiers.Has(name)
                        continue
                    Bindings.modifiers[name].legacy := true
                    Bindings.problems.Push("Layer '" name "' has a key: held keys are now modifiers. Move it to "
                        '"modifiers" and change "layer": "' name '" to "modifier": "' name '" in its bindings.')
                    continue
                }
                entries.Push({ name: String(name), def: def })
            }
            entries := Bindings.SortLayerEntries(entries)
        } else if (IsObject(raw) || raw != "") {
            Bindings.problems.Push("'layers' must be a list of names or an object.")
        }
        defaultName := ""
        for e in entries {
            if (Bindings.layers.Has(e.name)) {
                Bindings.problems.Push("Layer '" e.name "' is defined twice.")
                continue
            }
            def := e.def
            if !(def is Map) {
                Bindings.problems.Push("Layer '" e.name "': settings must be an object.")
                def := Map()
            }
            label := MapGet(def, "label", "")
            if (label = "")
                label := Bindings.DefaultLayerLabel(e.name)
            Bindings.layers[e.name] := { name: e.name, label: label, description: MapGet(def, "description", "") }
            Bindings.layerOrder.Push(e.name)
            if (MapGet(def, "default", false) && defaultName = "")
                defaultName := e.name
        }
        if (Bindings.layerOrder.Length)
            Bindings.activeLayer := defaultName != "" ? defaultName : Bindings.layerOrder[1]
        Bindings.defaultLayer := Bindings.activeLayer
    }

    ; Pure: whether any spec is limited to the layer `name` (bindings on every
    ; layer don't count). A layer without any leaves only those working.
    static LayerHasBindings(specs, name) {
        for spec in specs {
            for layer in spec.layers {
                if (layer = name)
                    return true
            }
        }
        return false
    }

    ; Pure: "1" -> "Layer 1"; other names are their own label.
    static DefaultLayerLabel(name) => IsInteger(name) ? "Layer " name : name

    ; Pure: natural order: integer names numerically first, then the rest
    ; alphabetically (case-insensitive).
    static SortLayerEntries(entries) {
        out := []
        for e in entries {
            i := out.Length + 1
            while (i > 1 && Bindings._LayerNameLess(e.name, out[i - 1].name))
                i--
            out.InsertAt(i, e)
        }
        return out
    }

    static _LayerNameLess(a, b) {
        ai := IsInteger(a), bi := IsInteger(b)
        if (ai && bi)
            return Integer(a) < Integer(b)
        if (ai != bi)
            return ai
        return StrCompare(a, b) < 0
    }

    static LayerActive(name) => Bindings.activeLayer != "" && Bindings.activeLayer = name

    ; Makes a layer active. Returns its canonical name; throws for unknown names.
    static SetLayer(name) {
        name := String(name)
        if !Bindings.layers.Has(name)
            throw ValueError("Unknown layer: " name)
        Bindings.activeLayer := Bindings.layers[name].name
        return Bindings.activeLayer
    }

    ; Pure: the layer `step` places after `current` in `order`, wrapping around.
    static StepLayer(order, current, step) {
        if (!order.Length)
            return ""
        index := 0
        for i, name in order {
            if (name = current)
                index := i
        }
        if (!index)
            return order[1]
        return order[Mod(Mod(index - 1 + step, order.Length) + order.Length, order.Length) + 1]
    }

    static DefineGroup(name, enabled := true, description := "") {
        Bindings.groups[name] := { name: name, enabled: !!enabled, description: description }
    }

    ; Normalizes and validates one binding definition. Returns the spec or "".
    static Add(raw, source := "plugin") {
        if !(raw is Map) {
            Bindings.problems.Push(source ": binding must be an object.")
            return ""
        }
        if (raw.Has("enabled") && !raw["enabled"])
            return ""
        keys := Trim(MapGet(raw, "keys", ""))
        if (keys = "") {
            Bindings.problems.Push(source ": missing 'keys'.")
            return ""
        }
        spec := {
            keys: keys,
            source: source,
            description: MapGet(raw, "description", ""),
            modifier: Bindings._Name(MapGet(raw, "modifier", "")),
            layers: [],
            group: MapGet(raw, "group", ""),
            whenActive: MapGet(raw, "whenActive", ""),
            waitRelease: !!MapGet(raw, "waitRelease", false),
            runAfterRelease: !!MapGet(raw, "runAfterRelease", false),
            allowSimulated: !!MapGet(raw, "allowSimulated", false),
            yieldToRemote: !!MapGet(raw, "yieldToRemote", false),
            exclusive: Bindings._Name(MapGet(raw, "exclusive", "")),
            kind: "action",
            action: "",
            args: [],
            gestures: "",
            onRelease: "",
            onNextKey: "",
            onCancel: "",
        }
        try {
            if (raw.Has("gestures")) {
                for name in ["onRelease", "onNextKey", "onCancel"] {
                    if raw.Has(name)
                        throw ValueError("'" name "' can't be combined with 'gestures'.")
                }
                spec.kind := "gestures"
                spec.gestures := Bindings._ParseGestures(raw["gestures"])
            } else {
                ref := ActionRegistry.ParseRef(raw)
                spec.action := ref.action
                spec.args := ref.args
                if (raw.Has("onRelease") && raw.Has("onNextKey"))
                    throw ValueError("use either 'onRelease' or 'onNextKey', not both.")
                if (raw.Has("onCancel") && !raw.Has("onNextKey"))
                    throw ValueError("'onCancel' needs 'onNextKey'.")
                if (raw.Has("onRelease")) {
                    spec.kind := "hold"
                    spec.onRelease := ActionRegistry.ParseRef(raw["onRelease"])
                } else if (raw.Has("onNextKey")) {
                    spec.kind := "latch"
                    spec.onNextKey := ActionRegistry.ParseRef(raw["onNextKey"])
                    if raw.Has("onCancel")
                        spec.onCancel := ActionRegistry.ParseRef(raw["onCancel"])
                }
            }
            if (spec.exclusive != "" && spec.kind != "hold" && spec.kind != "latch")
                throw ValueError("'exclusive' needs 'onRelease' or 'onNextKey'.")
            if (spec.kind = "latch" && HotkeyText.Parse(keys).up)
                throw ValueError("'onNextKey' needs a key-down hotkey, not UP.")
            if (spec.runAfterRelease && spec.kind != "action")
                throw ValueError("'runAfterRelease' can't be combined with 'gestures', 'onRelease' or 'onNextKey'.")
            if (spec.runAfterRelease && HotkeyText.Parse(keys).up)
                throw ValueError("'runAfterRelease' needs a key-down hotkey, not UP.")
        } catch as e {
            Bindings.problems.Push(source " (" keys "): " e.Message)
            return ""
        }
        rawLayer := MapGet(raw, "layer", "")
        ; Bindings written before modifiers had their own section.
        if (rawLayer is String && spec.modifier = "" && Bindings.modifiers.Has(rawLayer)
            && Bindings.modifiers[rawLayer].HasOwnProp("legacy") && !Bindings.layers.Has(rawLayer)) {
            spec.modifier := rawLayer
            rawLayer := ""
        }
        if (spec.modifier != "" && !Bindings.modifiers.Has(spec.modifier)) {
            Bindings.problems.Push(source " (" keys "): unknown modifier '" spec.modifier "'.")
            return ""
        }
        if (rawLayer is Array && !rawLayer.Length) {
            Bindings.problems.Push(source " (" keys "): 'layer' is an empty list; omit it to bind on every layer.")
            return ""
        }
        for name in (rawLayer is Array ? rawLayer : (IsObject(rawLayer) || rawLayer != "" ? [rawLayer] : [])) {
            if (IsObject(name) || !Bindings.layers.Has(String(name))) {
                Bindings.problems.Push(source " (" keys "): unknown layer '" (IsObject(name) ? "{…}" : name) "'.")
                return ""
            }
            canonical := Bindings.layers[String(name)].name
            if !Bindings._Includes(spec.layers, canonical)
                spec.layers.Push(canonical)
        }
        ; A Win chord on a modifier can be run from the SimulatedKeys hook,
        ; whose context ends with the press (see InterceptKey).
        if (spec.runAfterRelease && Bindings.IsWinChord(spec)) {
            Bindings.problems.Push(source " (" keys "): 'runAfterRelease' can't be used on a Win (#) chord with a modifier.")
            return ""
        }
        if (spec.group != "" && !Bindings.groups.Has(spec.group))
            Bindings.DefineGroup(spec.group)
        if (spec.description = "")
            spec.description := Bindings._DefaultDescription(spec)
        Bindings.specs.Push(spec)
        return spec
    }

    ; Validates action ids and detects duplicate key assignments. Bindings on
    ; the same keys conflict when their layers overlap; one limited to layers
    ; and one on every layer don't: the layer binding wins on its layers.
    static Validate() {
        seen := Bindings._CaseMap()
        for spec in Bindings.specs {
            for ref in Bindings._Refs(spec) {
                if !ActionRegistry.Has(ref.action)
                    Bindings.problems.Push(spec.source " (" spec.keys "): unknown action '" ref.action "'.")
            }
            id := spec.modifier "|" spec.group "|" spec.whenActive "|" spec.keys
            if !seen.Has(id)
                seen[id] := []
            for prev in seen[id] {
                if Bindings.LayersOverlap(prev.layers, spec.layers) {
                    Bindings.problems.Push("Conflict: '" spec.keys "' bound by " prev.source " and " spec.source ".")
                    break
                }
            }
            seen[id].Push(spec)
        }
        return Bindings.problems
    }

    ; Pure: whether two bindings' layer lists can be live at the same time
    ; (an empty list means every layer, and is overridden by a non-empty one).
    static LayersOverlap(a, b) {
        if (!a.Length || !b.Length)
            return !a.Length && !b.Length
        for x in a {
            if Bindings._Includes(b, x)
                return true
        }
        return false
    }

    ; Layer names may contain any character, so each is length-prefixed.
    static ContextKey(spec) {
        layerText := ""
        for name in spec.layers
            layerText .= StrLen(name) ":" name
        key := spec.modifier "|" layerText "|" spec.group "|" spec.whenActive
        for physical in Bindings.PhysicalMods(spec)
            key .= "|" physical
        if Bindings.ChecksSimulated(spec)
            key .= "|real"
        if (spec.modifier != "" && Bindings.AllowsSimulated(spec))
            key .= "|simmod"
        if Bindings.RefusesSwallowedWin(spec)
            key .= "|nowin"
        if (spec.HasOwnProp("yieldToRemote") && spec.yieldToRemote)
            key .= "|yield"
        return key
    }

    ; Pure: whether a binding refuses keys that programs inject.
    static ChecksSimulated(spec) => Bindings.ignoreSimulated && !Bindings.AllowsSimulated(spec)

    ; Pure: whether a binding sets allowSimulated.
    static AllowsSimulated(spec) => spec.HasOwnProp("allowSimulated") && spec.allowSimulated

    ; Win swallowed: our SimulatedKeys hook saw a Win key go down, but
    ; AutoHotkey's hook, behind another program's, did not. Remote session
    ; clients take Win for the remote machine that way while focused, so
    ; AutoHotkey sees CapsLock+Win+1 as CapsLock+1.
    static WinSwallowed() => SimulatedKeys.WinHeld()
        && !GetKeyState("LWin", "P") && !GetKeyState("RWin", "P")

    ; Pure: whether a binding on a held modifier must stand aside while Win is
    ; swallowed: AutoHotkey would match it on a Win chord it can't see,
    ; such as CapsLock+1 for CapsLock+Win+1. Bindings with Win in their keys
    ; run through InterceptKey instead; wildcard (*) bindings accept extra
    ; modifiers anyway.
    static RefusesSwallowedWin(spec) {
        if (spec.modifier = "" || InStr(spec.keys, " & "))
            return false
        parsed := HotkeyText.Parse(spec.keys)
        return !parsed.wildcard && !parsed.up && Bindings.WinSide(parsed.mods) = ""
    }

    ; Pure: for a list of hotkey modifier names, "L" or "R" for a sided Win,
    ; "any" for Win, "" for none.
    static WinSide(mods) {
        for name in mods {
            if (name = "Win")
                return "any"
            if (name = "LWin" || name = "RWin")
                return SubStr(name, 1, 1)
        }
        return ""
    }

    ; Pure: whether a simple (action) binding on a held modifier has Win in
    ; its keys, so it can run as a Win chord while Win is swallowed.
    static IsWinChord(spec) {
        if (spec.modifier = "" || spec.kind != "action" || InStr(spec.keys, " & "))
            return false
        parsed := HotkeyText.Parse(spec.keys)
        if (parsed.up || Bindings.WinSide(parsed.mods) = "")
            return false
        ; A modifier as the chord's key (#Ctrl) is left to AutoHotkey.
        vk := 0
        try vk := GetKeyVK(parsed.key)
        ; Mouse buttons never reach the keyboard hook.
        return vk && Bindings._KeyboardKey(parsed.key) && !(vk >= 0x10 && vk <= 0x12) && !(vk >= 0xA0 && vk <= 0xA5) && vk != 0x5B && vk != 0x5C
    }

    ; Pure: whether held Ctrl/Shift/Alt match a binding's modifiers exactly:
    ; each family the keys name is held (checked by its context), and no
    ; other family is, unless the binding is a wildcard.
    static ExactMods(mods, wildcard, isDown) {
        if wildcard
            return true
        for family in ["Ctrl", "Shift", "Alt"] {
            named := false
            for name in mods {
                if (name = family || name = "L" family || name = "R" family)
                    named := true
            }
            if (!named && isDown(family))
                return false
        }
        return true
    }

    ; Whether Win chords are registered (they need the SimulatedKeys hook).
    static HasWinChords() => Bindings._winChords.Length > 0

    ; The hotkey that ran the current action: A_ThisHotkey, or the keys of
    ; the Win chord InterceptKey is running.
    static ThisHotkey() => Bindings.InWinChord() ? Bindings._thisHotkey : A_ThisHotkey

    ; Runs inside the SimulatedKeys hook for every key event; true blocks it.
    ; sc is the scan code, plus 0x100 for extended keys. While Win is
    ; swallowed, AutoHotkey can't match Win chords, so a typed key press that
    ; completes one is taken here, ahead of the other program's hook, and the
    ; binding runs on a timer. Auto-repeat runs it again (unless it has
    ; waitRelease), and the release is taken too. Pass-through (~) chords run
    ; without taking the key. Injected keys, such as the action's own output,
    ; always pass.
    static InterceptKey(vk, sc, up, injected) {
        if injected
            return false
        id := vk "|" sc
        if Bindings._winChordKeys.Has(id) {
            taken := Bindings._winChordKeys[id]
            ; Auto-repeat comes well within this; a longer gap means the
            ; release was missed (secure desktop), so this is a new press.
            if (A_TickCount - taken.seen > Bindings.WinChordRepeatGapMs) {
                Bindings._winChordKeys.Delete(id)
            } else {
                taken.seen := A_TickCount
                if up
                    Bindings._winChordKeys.Delete(id)
                else if (!taken.chord.spec.waitRelease && Bindings._WinChordLive(taken.chord))
                    Bindings._QueueWinChord(taken.chord)
                return !taken.chord.passThrough
            }
        }
        if (up || !Bindings._winChords.Length || vk = 0x5B || vk = 0x5C || A_IsSuspended || !Bindings.WinSwallowed())
            return false
        best := "", bestRank := -1
        for chord in Bindings._winChords {
            if ((chord.matchVk && chord.vk != vk) || (chord.sc && sc && chord.sc != sc) || !Bindings._WinChordEligible(chord))
                continue
            rank := Bindings.ChordRank(chord.mods, chord.wildcard)
            if (rank > bestRank)
                best := chord, bestRank := rank
        }
        if (best = "")
            return false
        ; The other program got Win alone; vkE8 (unassigned) keeps Win's
        ; release from opening Start there. Sent now, while Win is down.
        Bindings.SendWinMask.Call()
        Bindings._QueueWinChord(best)
        ; Tracked until released, so auto-repeat follows waitRelease.
        Bindings._winChordKeys[id] := { chord: best, seen: A_TickCount }
        return !best.passThrough
    }

    ; Each accepted press runs in its own timer thread, in arrival order, so
    ; a slow action doesn't hold up others. Like a hotkey, a chord whose
    ; action is still running ignores further presses.
    static _QueueWinChord(chord) {
        if chord.HasOwnProp("running") && chord.running
            return
        SetTimer(Bindings._RunQueuedWinChord.Bind(Bindings, chord), -1)
    }

    static _RunQueuedWinChord(chord) {
        chord.running := true
        try chord.run.Call()
        finally chord.running := false
    }

    ; Whether a taken key's auto-repeat may run its chord again.
    static _WinChordLive(chord) => !A_IsSuspended && Bindings.WinSwallowed() && Bindings._WinChordEligible(chord)

    ; Pure: how specific a chord is; among eligible chords the most specific
    ; runs (earliest registered on a tie), as AutoHotkey prefers exact
    ; modifiers over a wildcard.
    static ChordRank(mods, wildcard) => (wildcard ? 0 : 100) + mods.Length

    static _WinChordEligible(chord) {
        if (chord.winSide = "any" ? !SimulatedKeys.WinHeld() : !SimulatedKeys.WinHeld(chord.winSide))
            return false
        ; The context checks the modifier key, Ctrl/Shift/Alt, layers, groups,
        ; whenActive, and simulated keys (it accepts the Win we saw).
        if (chord.context != "" && !chord.context.Call(chord.spec.keys))
            return false
        return Bindings.ExactMods(chord.mods, chord.wildcard, Bindings.PhysicalKeyDown)
    }

    static _RunWinChord(spec, handler) {
        Bindings._thisHotkey := spec.keys
        Bindings._thisHotkeyBase := A_ThisHotkey
        try handler()
        finally Bindings._thisHotkey := ""
    }

    ; True while InterceptKey runs a Win chord: the program that had focus
    ; swallowed Win, even if Win was released before the action started.
    ; A hotkey that interrupts the chord's action doesn't count.
    static InWinChord() => Bindings._thisHotkey != "" && A_ThisHotkey = Bindings._thisHotkeyBase

    ; Pure: the hotkey modifiers (Ctrl, Shift, Alt, Win) that must be
    ; physically down for a binding on a held modifier key. That modifier is
    ; always a real key press, so a chord on it is too: this keeps keys that
    ; another program injects while it is held, such as a dictation tool's
    ; Ctrl+V paste with CapsLock still down, from firing Caps+Ctrl+V.
    ; A binding that sets allowSimulated also accepts them held by another
    ; program (see AllPhysicallyDown).
    static PhysicalMods(spec) {
        if (spec.modifier = "" || InStr(spec.keys, " & "))
            return []
        return HotkeyText.Parse(spec.keys).mods
    }

    ; Registers every spec as a live hotkey. Problems are collected, not thrown.
    ; Layer bindings go first: when several variants of a hotkey are eligible,
    ; AutoHotkey runs the one created earliest, so a layer binding overrides an
    ; every-layer binding on the same keys.
    static Apply() {
        for layered in [true, false] {
            for spec in Bindings.specs {
                if ((spec.layers.Length > 0) != layered)
                    continue
                try {
                    Bindings._Register(spec)
                } catch as e {
                    Bindings.problems.Push(spec.source " (" spec.keys "): " e.Message)
                }
            }
        }
        return Bindings.problems
    }

    static UnregisterAll() {
        for entry in Bindings._registered {
            try {
                HotIf(entry.context)
                Hotkey(entry.keys, "Off")
            }
        }
        try HotIf()
        Bindings._registered := []
        ; Stop waiting latches without running their actions.
        for state in Bindings._latchStates {
            if (state.hook != "")
                try state.hook.Stop()
        }
        Bindings._latchStates := []
        Bindings.CancelDeferred()
        Bindings._releaseStates := []
        if (Bindings._rearmHook != "")
            try Bindings._rearmHook.Stop()
        Bindings._rearmHook := ""
        Bindings._downWatchers := Bindings._CaseMap()
        Bindings._upWatchers := Bindings._CaseMap()
        Bindings._winChords := []
        Bindings._winChordKeys := Map()
    }

    static GroupEnabled(name) => Bindings.groups.Has(name) && Bindings.groups[name].enabled

    static SetGroup(name, enabled) {
        if !Bindings.groups.Has(name)
            throw ValueError("Unknown binding group: " name)
        Bindings.groups[name].enabled := !!enabled
        return Bindings.groups[name].enabled
    }

    static ToggleGroup(name) => Bindings.SetGroup(name, !Bindings.GroupEnabled(name))

    ; Display rows for the shortcut overlay.
    ; An every-layer binding is "overridden" (and not onLayer) while a binding on
    ; the active layer has the same keys, modifier, group and whenActive.
    static Rows() {
        rows := []
        shadowed := Bindings._CaseMap()
        for spec in Bindings.specs {
            if (spec.layers.Length && Bindings._Includes(spec.layers, Bindings.activeLayer))
                shadowed[spec.modifier "|" spec.group "|" spec.whenActive "|" spec.keys] := true
        }
        for spec in Bindings.specs {
            label := spec.modifier != "" ? Bindings.modifiers[spec.modifier].label : ""
            layerText := ""
            for i, name in spec.layers
                layerText .= (i = 1 ? "" : ", ") Bindings.layers[name].label
            overridden := !spec.layers.Length && shadowed.Has(spec.modifier "|" spec.group "|" spec.whenActive "|" spec.keys)
            onLayer := (!spec.layers.Length && !overridden) || Bindings._Includes(spec.layers, Bindings.activeLayer)
            rows.Push({
                keys: HotkeyText.Format(spec.keys, label),
                raw: spec.keys,
                description: spec.description,
                action: spec.kind = "gestures" ? "(gestures)" : spec.action,
                modifier: spec.modifier,
                layers: layerText,
                onLayer: onLayer,
                overridden: overridden,
                group: spec.group,
                active: onLayer && (spec.group = "" || Bindings.GroupEnabled(spec.group)),
                source: spec.source,
            })
        }
        return rows
    }

    ; ---------------- Internals                    ------------------------------

    ; mutate: off (hotkey registration and key-state handlers; covered by e2e)
    static _Register(spec) {
        context := Bindings._Context(spec)
        handler := Bindings._Handler(spec)
        modifierKey := Bindings.ModifierKey(spec)
        ; In a remote session the modifier key also went to the remote machine:
        ; release it there before the local binding takes over.
        if (modifierKey != "")
            handler := Bindings._ReleasingRemote(handler, modifierKey)
        if Bindings.IsWinChord(spec) {
            vk := GetKeyVK(HotkeyText.BaseKey(spec.keys))
            if vk {
                parsed := HotkeyText.Parse(spec.keys)
                chordHandler := handler
                sc := 0
                try sc := GetKeySC(parsed.key)
                ; A key given by virtual key alone (vk0D) matches any scan code.
                ; A key given by scan code alone (sc04F) matches any virtual key.
                if (RegExMatch(parsed.key, "i)^vk[0-9a-f]+$"))
                    sc := 0
                Bindings._winChords.Push({ vk: vk, matchVk: !RegExMatch(parsed.key, "i)^sc[0-9a-f]+$"), sc: sc, spec: spec, context: context, mods: parsed.mods,
                    wildcard: parsed.wildcard, passThrough: parsed.passThrough, winSide: Bindings.WinSide(parsed.mods),
                    run: () => Bindings._RunWinChord(spec, chordHandler) })
            }
        }
        HotIf(context)
        try {
            Hotkey(spec.keys, handler, "On")
            Bindings._registered.Push({ keys: spec.keys, context: context })
            if (spec.kind = "hold")
                Bindings._RegisterRelease(spec)
            else if (spec.kind = "latch")
                Bindings._RegisterLatchKeys(spec)
        } finally {
            HotIf()
        }
    }

    static _ReleasingRemote(handler, key) => (params*) => (RemoteSessions.ReleaseKey(key), handler(params*))

    ; Returns a shared HotIf callback for a modifier/layer/group/window
    ; combination, or "" for global bindings.
    static _Context(spec) {
        id := Bindings.ContextKey(spec)
        ; While a latch waits for its next key, every other binding stands
        ; aside so that key reaches the latch's InputHook (hook hotkeys see
        ; keys first, so an eligible hotkey would swallow it).
        gated := Bindings._HasLatch()
        checkSimulated := Bindings.ChecksSimulated(spec)
        if (id = "|||" && !gated)
            return ""
        if (Bindings._contexts.Has(id))
            return Bindings._contexts[id]
        modifier := spec.modifier != "" ? Bindings.modifiers[spec.modifier] : ""
        modifierKey := modifier ? modifier.key : ""
        physicalMods := Bindings.PhysicalMods(spec)
        simulatedModifier := Bindings.AllowsSimulated(spec)
        layerNames := spec.layers
        group := spec.group
        winTitle := spec.whenActive
        yieldToRemote := spec.HasOwnProp("yieldToRemote") && spec.yieldToRemote
        refusesSwallowedWin := Bindings.RefusesSwallowedWin(spec)
        fn := (hotkeyName := "", *) => (!checkSimulated || SimulatedKeys.Allows(hotkeyName))
            && (!refusesSwallowedWin || !Bindings.WinSwallowed())
            && (!gated || (!Bindings.LatchWaiting() && !Bindings.RearmGate()))
            && (modifierKey = "" || (Bindings.ModifierDown(modifier, simulatedModifier) && !Bindings.ModifierSuspended(modifier)
                && Bindings.AllPhysicallyDown(physicalMods, simulatedModifier)))
            && (!layerNames.Length || Bindings._Includes(layerNames, Bindings.activeLayer))
            && (group = "" || Bindings.GroupEnabled(group))
            && (winTitle = "" || WinActive(winTitle))
            && (!yieldToRemote || !RemoteSessions.IsActive())
        Bindings._contexts[id] := fn
        return fn
    }

    static _Handler(spec) {
        switch spec.kind {
            case "gestures":
                return Bindings._GestureHandler(spec)
            case "hold":
                return Bindings._HoldHandler(spec)
            case "latch":
                return Bindings._LatchHandler(spec)
        }
        action := spec.action
        args := spec.args
        if (spec.runAfterRelease) {
            keys := Bindings.WithRemoteKeys(Bindings.ReleaseKeys(spec))
            simulated := !Bindings.ChecksSimulated(spec)
            state := { waiting: false, timer: "" }
            Bindings._releaseStates.Push(state)
            run := () => Bindings.StillApplies(spec) && ActionRegistry.SafeInvoke(action, args)
            return (*) => Bindings.RunAfterRelease(keys, state, run, simulated)
        }
        if (spec.waitRelease) {
            base := HotkeyText.BaseKey(spec.keys)
            return (*) => (ActionRegistry.SafeInvoke(action, args), KeyWait(base))
        }
        return (*) => ActionRegistry.SafeInvoke(action, args)
    }

    ; Runs `run` once every key in `keys` is released; presses (and repeats)
    ; while it waits are ignored. For actions that focus a window whose own
    ; keyboard hook takes the keys from then on, such as Remote Desktop: run
    ; on press, the release of the modifier would go to that window and the
    ; modifier would stay held for Hotkit. With simulated (allowSimulated), a
    ; key another program holds down counts as held too.
    static RunAfterRelease(keys, state, run, simulated := false) {
        if (state.waiting)
            return
        state.waiting := true
        if Bindings.RunIfReleased(keys, state, run, simulated)
            return
        ; A bound method, not a closure that refers to itself: state.timer is
        ; cleared on completion, so nothing keeps the callback alive after.
        state.timer := ObjBindMethod(Bindings, "RunIfReleased", keys, state, run, simulated)
        SetTimer(state.timer, Bindings.ReleasePollMs)
    }

    ; Returns true (and runs) once no key in `keys` is held.
    static RunIfReleased(keys, state, run, simulated := false) {
        held := Bindings.ReleaseHeld
        for k in keys {
            if held(k, simulated)
                return false
        }
        if (state.HasOwnProp("timer") && state.timer != "") {
            SetTimer(state.timer, 0)
            state.timer := ""
        }
        state.waiting := false
        run()
        return true
    }

    ; Whether a deferred binding may still run on release: shortcuts not
    ; suspended, and its window, modifier suspension and group as at press.
    ; The modifier itself is not required: it has just been released.
    static StillApplies(spec) {
        if A_IsSuspended
            return false
        if (spec.whenActive != "" && !WinActive(spec.whenActive))
            return false
        if (spec.layers.Length && !Bindings._Includes(spec.layers, Bindings.activeLayer))
            return false
        if Bindings.Overridden(spec)
            return false
        ; A waiting latch owns the next key; nothing else may take focus.
        if (Bindings.LatchWaiting() || Bindings.RearmGate())
            return false
        if (spec.HasOwnProp("yieldToRemote") && spec.yieldToRemote && RemoteSessions.IsActive())
            return false
        if (spec.modifier != "" && Bindings.modifiers.Has(spec.modifier) && Bindings.ModifierSuspended(Bindings.modifiers[spec.modifier]))
            return false
        return spec.group = "" || Bindings.GroupEnabled(spec.group)
    }

    ; Whether an every-layer binding is overridden on the active layer by a
    ; layer binding on the same keys (as Rows shows it).
    static Overridden(spec) {
        if spec.layers.Length
            return false
        for other in Bindings.specs {
            if (other.layers.Length && Bindings._Includes(other.layers, Bindings.activeLayer)
                && other.modifier = spec.modifier && other.group = spec.group
                && other.whenActive = spec.whenActive && other.keys = spec.keys
                && !(other.HasOwnProp("yieldToRemote") && other.yieldToRemote && RemoteSessions.IsActive()))
                return true
        }
        return false
    }

    ; Drops every runAfterRelease action still waiting, without running it.
    static CancelDeferred() {
        for state in Bindings._releaseStates {
            if (state.timer != "")
                try SetTimer(state.timer, 0)
            state.timer := ""
            state.waiting := false
        }
    }

    ; Pure: every key held to press a binding, as key names: the key, the
    ; modifier key, a custom prefix ("a & Space", without ~ * $) and the
    ; Ctrl/Shift/Alt/Win in its keys, keeping left/right ("Win" stays "Win").
    static ReleaseKeys(spec) {
        parsed := HotkeyText.Parse(spec.keys)
        keys := [Bindings._StripHotkeyFlags(parsed.key)]
        modifierKey := Bindings.ModifierKey(spec)
        if (modifierKey != "")
            keys.Push(modifierKey)
        for mod in parsed.mods
            keys.Push(Bindings._StripHotkeyFlags(mod))
        out := []
        for key in keys {
            if (key != "" && !Bindings._Includes(out, key))
                out.Push(key)
        }
        return out
    }

    ; "~a" -> "a", but a literal "$", "*" or "~" key stays.
    static _StripHotkeyFlags(key) {
        stripped := RegExReplace(key, "^[~*$]+")
        return stripped != "" ? stripped : key
    }

    ; Whether a key counts as held for runAfterRelease. "Win" is either Win key.
    static IsReleaseHeld(k, simulated := false) {
        if (k = "Win")
            return Bindings.IsReleaseHeld("LWin", simulated) || Bindings.IsReleaseHeld("RWin", simulated)
        return Bindings.HeldKey(k) || (simulated && Bindings.LogicalKeyDown.Call(k))
    }

    ; Press runs the action once; repeats are swallowed. Releasing the key or
    ; the binding's modifier key, whichever comes first, runs onRelease.
    static _HoldHandler(spec) {
        state := Bindings.NewKeyState()
        spec.holdState := state
        return (*) => Bindings.HoldPress(spec, state)
    }


    static _RegisterRelease(spec) {
        state := spec.holdState
        base := HotkeyText.BaseKey(spec.keys)
        ; Swallow auto-repeat until the key is let go, even after the hold
        ; ended or the modifier key was let go first.
        Bindings._WatchDown(base, () => state.baseDown)
        Bindings._WatchUp(base, () => state.baseDown, () => (state.baseDown := false, Bindings.HoldEnd(spec, state)))
        modifierKey := Bindings.ModifierKey(spec)
        if (modifierKey != "")
            Bindings._WatchUp(modifierKey, () => state.active, () => Bindings.HoldEnd(spec, state))
        ; A hold started through the remote stand-in ends when that is released
        ; too, but not one started on the real key: in our own remote sessions
        ; the stand-in is released for the remote machine while the key is held.
        remoteKey := Bindings.RemoteKey(spec)
        if (remoteKey != "")
            Bindings._WatchUp(remoteKey, () => state.active && !GetKeyState(modifierKey, "P"), () => Bindings.HoldEnd(spec, state))
    }

    static RemoteKey(spec) {
        if (spec.modifier = "" || !Bindings.modifiers.Has(spec.modifier))
            return ""
        modifier := Bindings.modifiers[spec.modifier]
        return modifier.HasOwnProp("remoteKey") ? modifier.remoteKey : ""
    }

    ; Press runs the action and waits for the next press of another key (see
    ; LatchHookFactory), which is consumed and runs onNextKey (or onCancel for
    ; Escape). Keys still held from the chord don't count until released.
    static _LatchHandler(spec) {
        state := Bindings.NewKeyState()
        spec.latchState := state
        Bindings._latchStates.Push(state)
        return (*) => Bindings.LatchPress(spec, state)
    }

    static _RegisterLatchKeys(spec) {
        state := spec.latchState
        base := HotkeyText.BaseKey(spec.keys)
        Bindings._WatchDown(base, () => state.baseDown)
        Bindings._WatchUp(base, () => state.baseDown, () => (state.baseDown := false, Bindings.LatchKeyReleased(state, base)))
        for key in Bindings.ChordKeys(spec) {
            if (key = base)
                continue
            k := key
            Bindings._WatchUp(k, ((k, *) => state.pending.Has(k)).Bind(k), ((k, *) => Bindings.LatchKeyReleased(state, k)).Bind(k))
        }
    }

    ; One "*key" hotkey per key swallows its presses while any watcher is
    ; active. Variants of one hotkey compete (only the first eligible runs),
    ; so bindings sharing a key share one hotkey instead.
    static _WatchDown(key, active) {
        if !Bindings._downWatchers.Has(key) {
            list := []
            Bindings._downWatchers[key] := list
            context := (*) => Bindings._AnyActive(list)
            HotIf(context)
            Bindings._On("*" key, (*) => 0, context)
        }
        Bindings._downWatchers[key].Push({ active: active })
    }

    ; One "~*key Up" hotkey per key runs every active watcher's callback.
    static _WatchUp(key, active, run) {
        if !Bindings._upWatchers.Has(key) {
            list := []
            Bindings._upWatchers[key] := list
            context := (*) => Bindings._AnyActive(list)
            HotIf(context)
            Bindings._On("~*" key " Up", (*) => Bindings.RunActiveWatchers(list), context)
        }
        Bindings._upWatchers[key].Push({ active: active, run: run })
    }

    static _On(keys, callback, context) {
        Hotkey(keys, callback, "On")
        Bindings._registered.Push({ keys: keys, context: context })
    }

    static _StartLatchHook(spec, state) {
        ih := Bindings.LatchHookFactory.Call()
        ih.KeyOpt("{All}", "ES")
        ih.KeyOpt(Bindings.LatchIgnoredKeys, "-ES")
        for key in state.pending
            ih.KeyOpt(Bindings.KeyOptKeys(key), "-ES")
        ih.OnEnd := (hook) => Bindings.LatchHookEnded(spec, state, hook)
        state.hook := ih
        ih.Start()
    }

    ; Keeps suppressing the key that ended a latch (its auto-repeat) until it
    ; is released, so stopping never types into the focused app.
    static _SuppressUntilUp(key) {
        if (Bindings._rearmHook != "")
            try Bindings._rearmHook.Stop()
        Bindings._rearmHook := ""
        if !GetKeyState(key, "P")
            return
        ih := Bindings.LatchHookFactory.Call()
        ih.KeyOpt(Bindings.KeyOptKeys(key), "SN")
        ih.OnKeyUp := (hook, *) => hook.Stop()
        Bindings._rearmHook := ih
        ih.Start()
    }

    ; True when a key that ended a latch is still physically down.
    static _RearmPending() {
        if (Bindings._rearmKey = "")
            return false
        if GetKeyState(Bindings._rearmKey, "P")
            return true
        Bindings._rearmKey := ""
        return false
    }

    ; Tap / double-tap / hold on one key. Hold is detected with KeyWait.
    static _GestureHandler(spec) {
        g := spec.gestures
        base := HotkeyText.BaseKey(spec.keys)
        state := { lastTap: 0 }
        return (*) => Bindings._Gesture(g, base, state)
    }

    static _Gesture(g, base, state) {
        if (g.hold != "" && !KeyWait(base, "T" (g.holdMs / 1000))) {
            state.lastTap := 0
            ActionRegistry.SafeInvoke(g.hold.action, g.hold.args)
            KeyWait(base)
            return
        }
        if (g.doubleTap = "") {
            if (g.tap != "")
                ActionRegistry.SafeInvoke(g.tap.action, g.tap.args)
            return
        }
        now := A_TickCount
        if (state.lastTap && now - state.lastTap <= g.doubleTapMs) {
            state.lastTap := 0
            ActionRegistry.SafeInvoke(g.doubleTap.action, g.doubleTap.args)
            return
        }
        state.lastTap := now
        tick := now
        SetTimer(() => Bindings._GestureSingle(g, state, tick), -g.doubleTapMs)
    }

    static _GestureSingle(g, state, tick) {
        if (state.lastTap != tick)
            return
        state.lastTap := 0
        if (g.tap != "")
            ActionRegistry.SafeInvoke(g.tap.action, g.tap.args)
    }

    ; mutate: on

    ; ---------------- Hold and latch state      ------------------------------
    ; Driven by the hotkeys above; callable directly from tests.

    static NewKeyState() => { active: false, baseDown: false, pending: Bindings._CaseMap(), hook: "" }

    ; The key of the binding's modifier, or "".
    static ModifierKey(spec) {
        if (spec.modifier = "" || !Bindings.modifiers.Has(spec.modifier))
            return ""
        return Bindings.modifiers[spec.modifier].key
    }

    static HoldPress(spec, state) {
        if (state.baseDown)
            return
        state.baseDown := true
        if Bindings._Preempted(spec)
            return
        state.active := true
        Bindings._Begin(spec, () => Bindings.HoldEnd(spec, state))
        ActionRegistry.SafeInvoke(spec.action, spec.args)
    }

    ; Windows doesn't show the keyboard hook a key's release while the session
    ; is locked or the PC sleeps. A modifier held at that moment, such as the
    ; CapsLock of Caps+Win+L or of a power.sleep binding, would otherwise stay
    ; down for Hotkit after you return, so its bindings fire on plain keys.
    ; AutoHotkey resets its own record only for a plain Win+L that no hotkey
    ; takes.
    static HeldKeyEvents := ["unlock", "resume"]

    ; Runs ForgetHeldKeys on HeldKeyEvents, before their schedules, then
    ; done(event, failure) with ForgetHeldKeys' result.
    static WatchHeldKeys(done := "") {
        for name in Bindings.HeldKeyEvents
            Schedules.On(name, (event) => Bindings._ForgetFor(event, done), true)
    }

    static _ForgetFor(event, done) {
        failure := Bindings.ForgetHeldKeys()
        if (done != "")
            done.Call(event, failure)
    }

    ; Forgets every key recorded as held, then ends holds and latches (whose
    ; actions may take a while: the stale keys are gone by then). Returns ""
    ; once AutoHotkey's record is reset, else why it couldn't be.
    static ForgetHeldKeys() {
        Bindings._winChordKeys := Map()
        SimulatedKeys.winDown := { L: 0, R: 0 }
        failure := RemoteSessions.ForgetKeys()
        Bindings.EndPending()
        return failure
    }

    ; Ends every active hold (running onRelease) and latch (running onNextKey)
    ; and forgets held keys, before another program gets the keyboard and
    ; their releases or next keys can't be seen.
    static EndPending() {
        Bindings.CancelDeferred()
        for spec in Bindings.specs {
            if spec.HasOwnProp("holdState") {
                spec.holdState.baseDown := false
                Bindings.HoldEnd(spec, spec.holdState)
            }
            if spec.HasOwnProp("latchState") {
                spec.latchState.baseDown := false
                Bindings.LatchEnd(spec, spec.latchState, spec.onNextKey)
            }
        }
        if (Bindings._rearmHook != "")
            try Bindings._rearmHook.Stop()
        Bindings._rearmHook := ""
        Bindings._rearmKey := ""
    }

    static HoldEnd(spec, state) {
        if (!state.active)
            return
        state.active := false
        Bindings._Finish(spec)
        ActionRegistry.SafeInvoke(spec.onRelease.action, spec.onRelease.args)
    }

    static LatchPress(spec, state) {
        if (state.baseDown)
            return
        state.baseDown := true
        if (state.active) {
            Bindings.LatchEnd(spec, state, spec.onNextKey)
            return
        }
        if Bindings._Preempted(spec)
            return
        state.active := true
        state.pending := Bindings._CaseMap()
        for key in Bindings.ChordKeys(spec)
            state.pending[key] := true
        Bindings._Begin(spec, () => Bindings.LatchEnd(spec, state, spec.onNextKey))
        Bindings._StartLatchHook(spec, state)
        ActionRegistry.SafeInvoke(spec.action, spec.args)
    }

    ; A key held since the chord was let go: its next press ends the latch.
    static LatchKeyReleased(state, key) {
        if !state.pending.Has(key)
            return
        state.pending.Delete(key)
        if (state.hook != "" && state.hook.InProgress && !Bindings.IsLatchIgnoredKey(key))
            state.hook.KeyOpt(Bindings.KeyOptKeys(key), "+ES")
    }

    static LatchHookEnded(spec, state, hook) {
        if (hook != state.hook)
            return
        state.hook := ""
        if (hook.EndReason != "EndKey")
            return
        Bindings.LatchEnd(spec, state, Bindings.LatchStopRef(spec, hook.EndKey), hook.EndKey)
    }

    ; Ends an active latch with `ref`. `endKey` is the key that ended it, if any.
    static LatchEnd(spec, state, ref, endKey := "") {
        if (!state.active)
            return
        state.active := false
        state.pending := Bindings._CaseMap()
        if (state.hook != "") {
            hook := state.hook
            state.hook := ""
            try hook.Stop()
        }
        Bindings._Finish(spec)
        if (endKey != "") {
            Bindings._rearmKey := endKey
            Bindings._SuppressUntilUp(endKey)
        }
        ActionRegistry.SafeInvoke(ref.action, ref.args)
    }

    ; A key for InputHook.KeyOpt by both virtual key and scan code: "{All}"
    ; sets both tables, and an option cleared in one is still set in the other.
    static KeyOptKeys(key) {
        vk := GetKeyVK(key), sc := GetKeySC(key)
        out := vk ? Format("{{}vk{:X}{}}", vk) : ""
        out .= sc ? Format("{{}sc{:X}{}}", sc) : ""
        return out != "" ? out : "{" key "}"
    }

    ; Pure: the keys held to press a binding that a latch must not treat as its
    ; next key until released: the key, the modifier key, and the prefix of a
    ; custom combination ("a & Space"). Ctrl/Shift/Alt/Win are ignored anyway.
    static ChordKeys(spec) {
        parsed := HotkeyText.Parse(spec.keys)
        keys := [parsed.key]
        modifierKey := Bindings.ModifierKey(spec)
        if (modifierKey != "")
            keys.Push(modifierKey)
        if InStr(spec.keys, " & ")
            keys.Push(parsed.mods[1])
        out := []
        for key in keys {
            if !Bindings._Includes(out, key)
                out.Push(key)
        }
        return out
    }

    ; True while the key that ended a latch is held, unless it is a modifier
    ; (its repeats never fire bindings): other bindings stay off so the
    ; key's auto-repeat can't fire one.
    static RearmGate() {
        if !Bindings._RearmPending()
            return false
        if Bindings.IsLatchIgnoredKey(Bindings._rearmKey)
            return false
        for name, modifier in Bindings.modifiers {
            if (modifier.key = Bindings._rearmKey)
                return false
        }
        return true
    }

    ; Win counts as down when the SimulatedKeys hook saw it, too (see
    ; WinSwallowed). With simulated, a key held by another program (logical
    ; state) counts as well.
    static AllPhysicallyDown(keys, simulated := false) {
        logicalDown := Bindings.LogicalKeyDown, physicalDown := Bindings.PhysicalKeyDown
        for key in keys {
            if (key = "Win")
                down := GetKeyState("LWin", "P") || GetKeyState("RWin", "P") || SimulatedKeys.WinHeld()
            else if (key = "LWin" || key = "RWin")
                down := GetKeyState(key, "P") || SimulatedKeys.WinHeld(SubStr(key, 1, 1))
            else
                down := physicalDown(key)
            if (!down && simulated)
                down := key = "Win" ? logicalDown("LWin") || logicalDown("RWin") : logicalDown(key)
            if !down
                return false
        }
        return true
    }

    ; True while a latch binding waits for its next key.
    static LatchWaiting() {
        for state in Bindings._latchStates {
            if (state.active && state.hook != "")
                return true
        }
        return false
    }

    static _HasLatch() {
        for spec in Bindings.specs {
            if (spec.kind = "latch")
                return true
        }
        return false
    }

    ; Pure: whether a key never ends a latch (a modifier on its own).
    static IsLatchIgnoredKey(key) {
        for name in ["Ctrl", "LCtrl", "RCtrl", "Shift", "LShift", "RShift", "Alt", "LAlt", "RAlt", "LWin", "RWin"] {
            if (key = name)
                return true
        }
        return false
    }

    ; Runs the callback of every watcher active right now (checked up front,
    ; since one callback can change another's state).
    static RunActiveWatchers(list) {
        due := []
        for w in list {
            if w.active.Call()
                due.Push(w)
        }
        for w in due
            w.run.Call()
    }

    static _AnyActive(list) {
        for w in list {
            if w.active.Call()
                return true
        }
        return false
    }

    ; Pure: the reference a latch runs when `endKey` ends it.
    static LatchStopRef(spec, endKey) {
        if (spec.onCancel != "" && (endKey = "Escape" || endKey = "Esc"))
            return spec.onCancel
        return spec.onNextKey
    }

    ; True when a hold/latch press must not start: a key that ended a latch is
    ; still down, or another binding with the same `exclusive` name is active
    ; (that one is stopped instead).
    static _Preempted(spec) {
        if Bindings._RearmPending()
            return true
        if (spec.exclusive != "" && Bindings._sessions.Has(spec.exclusive)) {
            Bindings._sessions[spec.exclusive].stop.Call()
            return true
        }
        return false
    }

    static _Begin(spec, stop) {
        if (spec.exclusive != "")
            Bindings._sessions[spec.exclusive] := { spec: spec, stop: stop }
    }

    static _Finish(spec) {
        if (spec.exclusive != "" && Bindings._sessions.Has(spec.exclusive)
            && Bindings._sessions[spec.exclusive].spec = spec)
            Bindings._sessions.Delete(spec.exclusive)
    }

    static _ParseGestures(raw) {
        if !(raw is Map)
            throw ValueError("'gestures' must be an object.")
        g := {
            tap: raw.Has("tap") ? ActionRegistry.ParseRef(raw["tap"]) : "",
            doubleTap: raw.Has("doubleTap") ? ActionRegistry.ParseRef(raw["doubleTap"]) : "",
            hold: raw.Has("hold") ? ActionRegistry.ParseRef(raw["hold"]) : "",
            holdMs: MapGet(raw, "holdMs", 500),
            doubleTapMs: MapGet(raw, "doubleTapMs", 250),
        }
        if (g.tap = "" && g.doubleTap = "" && g.hold = "")
            throw ValueError("'gestures' needs at least one of tap, doubleTap, hold.")
        return g
    }

    ; A name read from config, as text ("{…}" for objects, which match nothing).
    static _Name(value) => IsObject(value) ? "{…}" : String(value)

    static _Includes(list, value) {
        for item in list {
            if (item = value)
                return true
        }
        return false
    }

    static _Refs(spec) {
        refs := []
        if (spec.kind = "gestures") {
            for name in ["tap", "doubleTap", "hold"] {
                if (spec.gestures.%name% != "")
                    refs.Push(spec.gestures.%name%)
            }
            return refs
        }
        refs.Push({ action: spec.action, args: spec.args })
        for ref in [spec.onRelease, spec.onNextKey, spec.onCancel] {
            if (ref != "")
                refs.Push(ref)
        }
        return refs
    }

    static _DefaultDescription(spec) {
        if (spec.kind = "gestures") {
            parts := []
            for name in ["tap", "doubleTap", "hold"] {
                if (spec.gestures.%name% != "")
                    parts.Push(name ": " spec.gestures.%name%.action)
            }
            out := ""
            for i, p in parts
                out .= (i = 1 ? "" : ", ") p
            return out
        }
        desc := ""
        if ActionRegistry.Has(spec.action)
            desc := ActionRegistry.Get(spec.action).description
        if (desc = "")
            desc := spec.action
        if (spec.args.Length) {
            argText := ""
            for i, a in spec.args
                argText .= (i = 1 ? "" : ", ") (IsObject(a) ? "{…}" : a)
            desc .= " (" argText ")"
        }
        return desc
    }
}
