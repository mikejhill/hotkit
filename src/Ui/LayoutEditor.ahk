#Requires AutoHotkey v2.0

; Window layout editor and the save dialog (tray › Window Layouts).
;
; Lists config and saved layouts. Saved layouts (layouts.json) can be updated
; from the open windows, renamed, deleted, restored, and have their windows
; reordered (front to back), removed, marked to open if missing, or marked as
; the window to focus. Layouts from config.json are shown read-only.
;
; The editing rules are pure static methods on the raw layouts.json data
; (booleans as JSON.True/JSON.False), unit tested; the GUI only calls them
; and writes the file through PlacementModule.WriteSaved.
class LayoutEditor {
    static Gui := ""
    static SaveGui := ""
    static Title := "Window Layouts"
    static Ids := []
    ; The selected layout's windows as listed, to catch layouts.json changing
    ; underneath (Edit File) before an edit by list position.
    static Shown := ""

    ; ---------------- Editing rules (pure)          ------------------------------

    ; The key of a saved layout, matched without case, or "".
    static FindKey(saved, id) {
        for key in saved {
            if (key = id)
                return key
        }
        return ""
    }

    static IsOn(v) => IsObject(v) ? v = JSON.True : (v = 1)

    static _Layout(saved, id) {
        key := LayoutEditor.FindKey(saved, id)
        if (key = "")
            throw ValueError("No saved layout named '" id "'.")
        layout := saved[key]
        if !(layout is Map) || !(MapGet(layout, "windows", "") is Array)
            throw ValueError("Saved layout '" id "' has no window list.")
        return layout
    }

    static _Entry(saved, id, index) {
        windows := LayoutEditor._Layout(saved, id)["windows"]
        if (index < 1 || index > windows.Length)
            throw ValueError("Select a window first.")
        return windows[index]
    }

    ; Renames a saved layout; returns the new name. configLayouts holds the
    ; names config.json defines, which a saved layout can't take.
    static Rename(saved, id, newId, configLayouts) {
        newId := Trim(newId)
        if (newId = "")
            throw ValueError("Type a new name first.")
        key := LayoutEditor.FindKey(saved, id)
        if (key = "")
            throw ValueError("No saved layout named '" id "'.")
        other := LayoutEditor.FindKey(saved, newId)
        if (other != "" && other != key)
            throw ValueError("A saved layout named '" other "' already exists.")
        if configLayouts.Has(newId)
            throw ValueError("config.json already defines a layout named '" newId "'.")
        if (newId = "$schema")
            throw ValueError("$schema is reserved in layouts.json.")
        layout := saved[key]
        saved.Delete(key)
        saved[newId] := layout
        return newId
    }

    static Remove(saved, id) {
        key := LayoutEditor.FindKey(saved, id)
        if (key = "")
            throw ValueError("No saved layout named '" id "'.")
        saved.Delete(key)
    }

    ; Moves a window up (delta -1, toward the front) or down; returns its new
    ; position, unchanged at either end.
    static MoveWindow(saved, id, index, delta) {
        windows := LayoutEditor._Layout(saved, id)["windows"]
        LayoutEditor._Entry(saved, id, index)
        to := index + delta
        if (to < 1 || to > windows.Length)
            return index
        entry := windows.RemoveAt(index)
        windows.InsertAt(to, entry)
        return to
    }

    static RemoveWindow(saved, id, index) {
        windows := LayoutEditor._Layout(saved, id)["windows"]
        LayoutEditor._Entry(saved, id, index)
        if (windows.Length = 1)
            throw ValueError("A layout needs at least one window; delete the layout instead.")
        windows.RemoveAt(index)
    }

    ; Flips launchIfMissing; returns the new value. effective (optional) is
    ; the entry as restore sees it, with launch and launchIfMissing from the
    ; rule it refers to.
    static ToggleOpenIfMissing(saved, id, index, effective := unset) {
        entry := LayoutEditor._Entry(saved, id, index)
        eff := IsSet(effective) ? effective : entry
        if (MapGet(eff, "launch", "") = "")
            throw ValueError("This window has no launch command, so it can't be opened.")
        on := !LayoutEditor.IsOn(MapGet(eff, "launchIfMissing", false))
        entry["launchIfMissing"] := on ? JSON.True : JSON.False
        return on
    }

    ; Makes a window the one focused on restore, or clears it if it already
    ; is (the frontmost window is focused then); returns whether it is now.
    ; Marking a window turns on the layout's activate if it was off.
    static ToggleFocus(saved, id, index) {
        entry := LayoutEditor._Entry(saved, id, index)
        layout := LayoutEditor._Layout(saved, id)
        on := !LayoutEditor.IsOn(MapGet(MapGet(entry, "placement", Map()), "activate", false))
        for e in LayoutEditor._Layout(saved, id)["windows"] {
            if (e is Map && MapGet(e, "placement", "") is Map && e["placement"].Has("activate"))
                e["placement"].Delete("activate")
        }
        if on {
            if layout.Has("activate")
                layout.Delete("activate")
            if !(MapGet(entry, "placement", "") is Map)
                entry["placement"] := Map()
            entry["placement"]["activate"] := JSON.True
        }
        return on
    }

    ; The list's columns for one entry (raw or resolved): window, app,
    ; monitor, state, position and size, open if missing, focus. effective
    ; (optional) supplies launch and launchIfMissing from a referenced rule.
    static Row(entry, effective := unset) {
        eff := IsSet(effective) ? effective : entry
        p := MapGet(entry, "placement", Map())
        p := p is Map ? p : Map()
        match := MapGet(entry, "match", "")
        app := match is Map ? MapGet(match, "exe", MapGet(match, "class", MapGet(match, "title", ""))) : match
        if (app = "" && MapGet(entry, "rule", "") != "")
            app := "rule " entry["rule"]
        name := MapGet(entry, "description", "")
        state := MapGet(p, "state", "")
        pos := ""
        if (state != "maximized" && state != "minimized") {
            if p.Has("snap")
                pos := "snap " p["snap"]
            else if p.Has("grid")
                pos := "grid"
            else if (p.Has("x") || p.Has("y") || p.Has("width") || p.Has("height"))
                pos := MapGet(p, "x", "·") ", " MapGet(p, "y", "·") "  " MapGet(p, "width", "·") " × " MapGet(p, "height", "·")
        }
        open := MapGet(eff, "launch", "") = "" ? "—" : LayoutEditor.IsOn(MapGet(eff, "launchIfMissing", false)) ? "Yes" : "No"
        return [name != "" ? name : app, app, MapGet(p, "monitor", ""), state, pos, open,
            LayoutEditor.IsOn(MapGet(p, "activate", false)) ? "Yes" : ""]
    }

    ; ---------------- Save dialog                   ------------------------------
    ; mutate: off (GUI; covered by e2e)

    static ShowSave() {
        EditKeys.Install()
        if IsObject(LayoutEditor.SaveGui)
            LayoutEditor.SaveGui.Destroy()
        g := Gui("+AlwaysOnTop -MinimizeBox", "Save Window Layout")
        g.SetFont("s10", "Segoe UI")
        g.MarginX := 12, g.MarginY := 12
        g.Add("Text", "w320", "Name for the open windows (an existing name is replaced):")
        names := []
        for id in PlacementModule.Saved
            names.Push(id)
        g.Add("ComboBox", "vName w320", names)
        SendMessage(0x1703, 0, StrPtr("Layout name"), g["Name"]) ; CB_SETCUEBANNER
        g.Add("Button", "vSave Default w100 x136", "&Save").OnEvent("Click", (*) => LayoutEditor._SaveFromDialog())
        g.Add("Button", "vCancel w100 x+8", "Cancel").OnEvent("Click", (*) => g.Destroy())
        g.OnEvent("Escape", (*) => g.Destroy())
        g.OnEvent("Close", (*) => g.Destroy())
        LayoutEditor.SaveGui := g
        g.Show()
        g["Name"].Focus()
    }

    static _SaveFromDialog() {
        g := LayoutEditor.SaveGui
        name := Trim(g["Name"].Text)
        if (name = "")
            return g["Name"].Focus()
        g.Destroy()
        LayoutEditor.SaveGui := ""
        ActionRegistry.SafeInvoke("layout.save", [name])
        LayoutEditor.Refresh(name)
    }

    ; ---------------- Editor window                 ------------------------------

    static IsOpen() {
        if !IsObject(LayoutEditor.Gui)
            return false
        try return DllCall("IsWindowVisible", "ptr", LayoutEditor.Gui.Hwnd)
        return false
    }

    static Show() {
        EditKeys.Install()
        if !IsObject(LayoutEditor.Gui)
            LayoutEditor._Build()
        LayoutEditor.Gui.Show()
        LayoutEditor.Refresh()
    }

    static Close() {
        if IsObject(LayoutEditor.Gui)
            LayoutEditor.Gui.Hide()
    }

    static _Build() {
        g := Gui("+Resize +MinSize912x420", LayoutEditor.Title)
        g.SetFont("s10", "Segoe UI")
        g.MarginX := 12, g.MarginY := 12
        g.Add("Text", "vLayoutsLabel x12 y12 w220", "Layouts")
        g.Add("ListBox", "vLayouts x12 y36 w220 h360")
        g["Layouts"].OnEvent("Change", (*) => LayoutEditor._OnSelectLayout())
        g.Add("Text", "vWindowsLabel x244 y12 w744", "Windows, Front to Back")
        g.Add("ListView", "vWindows x244 y36 w744 h360 -Multi Grid NoSortHdr",
            ["Window", "App", "Monitor", "State", "Position and Size", "Open If Missing", "Focus"])
        g["Windows"].OnEvent("ItemSelect", (*) => LayoutEditor._UpdateButtons())
        g.Add("Edit", "vName x12 y408 w220")
        SendMessage(0x1501, true, StrPtr("Layout name"), g["Name"]) ; EM_SETCUEBANNER
        g.Add("Button", "vSaveWindows x12 y442 w108", "&Save Windows").OnEvent("Click", (*) => LayoutEditor._Do("save"))
        g.Add("Button", "vRename x124 y442 w108", "Re&name").OnEvent("Click", (*) => LayoutEditor._Do("rename"))
        g.Add("Button", "vRestore x12 y476 w108", "&Restore").OnEvent("Click", (*) => LayoutEditor._Do("restore"))
        g.Add("Button", "vDelete x124 y476 w108", "&Delete").OnEvent("Click", (*) => LayoutEditor._Do("delete"))
        g.Add("Button", "vUp x244 y407 w96", "Move &Up").OnEvent("Click", (*) => LayoutEditor._Do("up"))
        g.Add("Button", "vDown x+6 w104", "Move Dow&n").OnEvent("Click", (*) => LayoutEditor._Do("down"))
        g.Add("Button", "vOpen x+6 w150", "Open If &Missing").OnEvent("Click", (*) => LayoutEditor._Do("open"))
        g.Add("Button", "vFocus x+6 w150", "&Focus on Restore").OnEvent("Click", (*) => LayoutEditor._Do("focus"))
        g.Add("Button", "vRemove x+6 w130", "Remove &Window").OnEvent("Click", (*) => LayoutEditor._Do("remove"))
        g.Add("Text", "vStatus x244 y446 w744 h22", "")
        g.Add("Button", "vEditFile x244 y476 w120", "Edit &File").OnEvent("Click", (*) => LayoutEditor._EditFile())
        g.Add("Button", "vClose x888 y476 w100", "Close").OnEvent("Click", (*) => LayoutEditor.Close())
        g.OnEvent("Escape", (*) => LayoutEditor.Close())
        g.OnEvent("Close", (*) => LayoutEditor.Close())
        g.OnEvent("Size", (gg, mm, w, h) => LayoutEditor._OnSize(gg, mm, w, h))
        LayoutEditor.Gui := g
    }

    static _OnSize(g, minMax, w, h) {
        if (minMax = -1)
            return
        listH := h - 156
        g["Layouts"].Move(, , , listH)
        g["Windows"].Move(, , w - 256, listH)
        g["WindowsLabel"].Move(, , w - 256)
        y := 36 + listH + 12
        g["Name"].Move(, y)
        for name in ["SaveWindows", "Rename"]
            g[name].Move(, y + 34)
        for name in ["Restore", "Delete", "EditFile"]
            g[name].Move(, y + 68)
        g["Close"].Move(w - 112, y + 68)
        for name in ["Up", "Down", "Open", "Focus", "Remove"]
            g[name].Move(, y - 1)
        g["Status"].Move(, y + 38, w - 256)
    }

    ; Fills the lists again, keeping (or moving to) the selected layout.
    static Refresh(select := "", windowIndex := 0) {
        if !LayoutEditor.IsOpen()
            return
        g := LayoutEditor.Gui
        if (select = "")
            select := LayoutEditor.SelectedId()
        LayoutEditor.Ids := PlacementModule.LayoutIds()
        items := []
        pick := 0
        for i, id in LayoutEditor.Ids {
            items.Push(id (PlacementModule.Layouts.Has(id) ? "  (config.json)" : ""))
            if (id = select)
                pick := i
        }
        g["Layouts"].Delete()
        g["Layouts"].Add(items)
        if (!pick && items.Length)
            pick := 1
        if pick
            g["Layouts"].Choose(pick)
        LayoutEditor._OnSelectLayout(windowIndex)
    }

    static SelectedId() {
        if !IsObject(LayoutEditor.Gui)
            return ""
        i := LayoutEditor.Gui["Layouts"].Value
        return (i && i <= LayoutEditor.Ids.Length) ? LayoutEditor.Ids[i] : ""
    }

    static IsSavedLayout(id) => id != "" && !PlacementModule.Layouts.Has(id) && PlacementModule.Saved.Has(id)

    static _OnSelectLayout(windowIndex := 0) {
        g := LayoutEditor.Gui
        id := LayoutEditor.SelectedId()
        g["Name"].Value := id
        lv := g["Windows"]
        lv.Opt("-Redraw")
        lv.Delete()
        status := ""
        if (id != "") {
            try {
                launches := []
                if LayoutEditor.IsSavedLayout(id) {
                    saved := PlacementModule.ReadSaved()
                    entries := LayoutEditor._Layout(saved, id)["windows"]
                    LayoutEditor.Shown := JSON.Stringify(entries)
                    for entry in entries
                        launches.Push(LayoutEditor._Effective(entry))
                    status := "Saved in layouts.json" (PlacementModule.Saved[id].Has("savedAt") ? ", " PlacementModule.Saved[id]["savedAt"] : "") "."
                } else {
                    entries := []
                    for rule in PlacementModule.LayoutEntries(id).entries {
                        entries.Push(rule)
                        launches.Push(rule)
                    }
                    status := "Defined in config.json: edit it there (Edit Config in the tray menu)."
                }
                for i, entry in entries
                    lv.Add(, LayoutEditor.Row(entry, launches[i])*)
            } catch as e {
                status := e.Message
            }
        } else {
            status := "No layouts yet: type a name and choose Save Windows."
        }
        loop 7
            lv.ModifyCol(A_Index, "AutoHdr")
        lv.Opt("+Redraw")
        if (windowIndex && windowIndex <= lv.GetCount())
            lv.Modify(windowIndex, "Select Focus Vis")
        g["Status"].Value := status
        LayoutEditor._UpdateButtons()
    }

    ; An entry as restore sees it (the rule it refers to merged in), or the
    ; entry itself when it doesn't resolve.
    static _Effective(entry) {
        try return PlacementModule.Resolve(Config.Normalize(entry), "entry")
        return entry
    }

    static _UpdateButtons() {
        g := LayoutEditor.Gui
        id := LayoutEditor.SelectedId()
        editable := LayoutEditor.IsSavedLayout(id)
        row := g["Windows"].GetNext()
        for name in ["Rename", "Delete"]
            g[name].Enabled := editable
        g["Restore"].Enabled := id != ""
        for name in ["Up", "Down", "Open", "Focus", "Remove"]
            g[name].Enabled := editable && row
    }

    ; Runs one editor command and shows what happened in the status line.
    static _Do(command) {
        g := LayoutEditor.Gui
        id := LayoutEditor.SelectedId()
        row := g["Windows"].GetNext()
        try {
            switch command {
                case "save":
                    name := Trim(g["Name"].Value)
                    if (name = "")
                        throw ValueError("Type a layout name first.")
                    PlacementModule.Save(name)
                    LayoutEditor.Refresh(name)
                    g["Status"].Value := "Saved the open windows as '" name "'."
                    return
                case "restore":
                    ActionRegistry.SafeInvoke("layout.restore", [id])
                    return
                case "delete":
                    if (MsgBox("Delete the saved layout '" id "'? This can't be undone.", "Delete Layout",
                            "YesNo Icon! Default2 Owner" g.Hwnd) != "Yes")
                        return
            }
            saved := PlacementModule.ReadSaved()
            if (command != "rename" && command != "delete"
                    && JSON.Stringify(LayoutEditor._Layout(saved, id)["windows"]) !== LayoutEditor.Shown) {
                LayoutEditor.Refresh(id)
                throw ValueError("layouts.json changed since it was listed; select the window again.")
            }
            message := ""
            switch command {
                case "rename":
                    newId := LayoutEditor.Rename(saved, id, g["Name"].Value, PlacementModule.Layouts)
                    message := "Renamed to '" newId "'.", id := newId
                case "delete":
                    LayoutEditor.Remove(saved, id)
                    message := "Deleted '" id "'.", id := ""
                case "up", "down":
                    row := LayoutEditor.MoveWindow(saved, id, row, command = "up" ? -1 : 1)
                case "open":
                    entry := LayoutEditor._Entry(saved, id, row)
                    message := LayoutEditor.ToggleOpenIfMissing(saved, id, row, LayoutEditor._Effective(entry))
                        ? "Opens this window when it's missing." : "Leaves this window out when it's missing."
                case "focus":
                    message := LayoutEditor.ToggleFocus(saved, id, row)
                        ? "Focuses this window after restoring." : "Focuses the frontmost window after restoring."
                case "remove":
                    LayoutEditor.RemoveWindow(saved, id, row)
                    row := Min(row, LayoutEditor._Layout(saved, id)["windows"].Length)
            }
            PlacementModule.WriteSaved(saved)
            LayoutEditor.Refresh(id, row)
            if (message != "")
                g["Status"].Value := message
        } catch as e {
            g["Status"].Value := e.Message
        }
    }

    static _EditFile() {
        path := PlacementModule.SavedPath
        if !FileExist(path)
            return LayoutEditor.Gui["Status"].Value := "No layouts.json yet: save a layout first."
        try {
            Run('"' path '"')
        } catch {
            Run('notepad.exe "' path '"')
        }
    }
    ; mutate: on
}
