#Requires AutoHotkey v2.0

; The update window: one small window that follows an update from checking to
; installing, changing in place. Updates decides what happens and calls
; UpdateWindow.Show with what to say; the buttons call back into Updates.
class UpdateWindow {
    static Gui := ""
    static Title := "Hotkit Update"
    static Width := 380
    static MaxLines := 12           ; longer text scrolls
    static State := ""
    static _view := ""
    static _lineHeight := 0

    ; Pure: what the window says in each state: { heading, text, primary,
    ; secondary, busy }. primary is the main button's label and secondary the
    ; dismissing one's; "" hides the button. current is the running version,
    ; and detail an error or, for the other states, the new version.
    static View(state, current, detail := "", hasPage := false) {
        view := (heading, text, primary, secondary, busy := false) =>
            { heading: heading, text: text, primary: primary, secondary: secondary, busy: busy }
        switch state {
            case "checking":
                return view("Checking for Updates…", "Looking for the latest release on GitHub.", "", "Close", true)
            case "current":
                return view("Hotkit Is Up to Date", "You have " current ". There is no newer release.", "", "OK")
            case "available":
                return view("Hotkit " detail " Is Available",
                    "You have " current ". Hotkit restarts when the update is done.", "&Install Now", "&Later")
            case "installing":
                return view("Updating to v" detail "…", "Hotkit restarts when the update is done.", "", "", true)
            case "installed":
                return view("Updated to v" detail, "Hotkit restarts once you're idle, or right away with Restart Now.", "&Restart Now", "&Later")
            case "checkFailed":
                return view("Couldn't Check for Updates", detail, "&Try Again", "Close")
            case "installFailed":
                return view("Couldn't Update Hotkit", detail "`n`nYou still have " current ".",
                    hasPage ? "&Open Release Page" : "&Try Again", "Close")
        }
        throw ValueError("Unknown update window state: " state)
    }

    ; ---------------- Window                        ------------------------------
    ; mutate: off (GUI)

    static IsOpen() {
        if !IsObject(UpdateWindow.Gui)
            return false
        try return !!DllCall("IsWindowVisible", "ptr", UpdateWindow.Gui.Hwnd)
        return false
    }

    ; Shows a state. activate: bring the window to the front (something the
    ; user just did); otherwise it never takes focus from another window.
    static Show(state, view, activate := false, options := "Center") {
        if !IsObject(UpdateWindow.Gui)
            UpdateWindow._Build()
        g := UpdateWindow.Gui
        wasOpen := UpdateWindow.IsOpen()
        UpdateWindow.State := state
        UpdateWindow._view := view
        UpdateWindow._Fill(view)
        ; Tab reaches the text only when there is an error to copy.
        g["Text"].Opt((state = "checkFailed" || state = "installFailed" ? "+" : "-") "TabStop")
        g.Show("AutoSize " (wasOpen ? "" : options " ") (activate ? "" : "NoActivate"))
        if WinActive(g.Hwnd)
            UpdateWindow._Focus()
    }

    ; Hides the window and tells Updates that it was dismissed.
    static Close() {
        if !UpdateWindow.IsOpen()
            return
        UpdateWindow.Gui.Hide()
        Updates.OnWindowClosed(UpdateWindow.State)
    }

    static _Build() {
        w := UpdateWindow.Width
        g := Gui("-MinimizeBox -MaximizeBox", UpdateWindow.Title)
        g.MarginX := 20, g.MarginY := 16
        g.SetFont("s12 w600", "Segoe UI")
        g.Add("Text", "vHeading w" w, "")
        g.SetFont("s10 w400")
        ; A read-only box, so that an error (or a command in it) can be copied.
        g.Add("Edit", "vText y+8 w" w " r2 ReadOnly -E0x200 -VScroll -TabStop", "")
        SendMessage(0xD3, 3, 0, g["Text"])  ; EM_SETMARGINS: line up with the heading
        g.Add("Progress", "vBusy y+12 w" w " h4 -Smooth +0x8")  ; PBS_MARQUEE
        g.Add("Button", "vPrimary y+16 w150 h30", "").OnEvent("Click", (*) => Updates.OnWindowAction(UpdateWindow.State))
        g.Add("Button", "vSecondary yp w100 h30", "").OnEvent("Click", (*) => UpdateWindow.Close())
        g.OnEvent("Escape", (*) => UpdateWindow.Close())
        g.OnEvent("Close", (*) => UpdateWindow.Close())
        probe := g.Add("Text", "Hidden xm ym r1", "Ag")
        probe.GetPos(, , , &lineHeight)
        UpdateWindow._lineHeight := lineHeight
        UpdateWindow.Gui := g
    }

    ; Sets the texts and stacks the visible controls below each other.
    static _Fill(view) {
        g := UpdateWindow.Gui
        w := UpdateWindow.Width
        g["Heading"].Value := view.heading
        text := g["Text"]
        text.Value := StrReplace(view.text, "`n", "`r`n")
        lines := SendMessage(0xBA, 0, 0, text)  ; EM_GETLINECOUNT, wrapped lines included
        DllCall("ShowScrollBar", "ptr", text.Hwnd, "int", 1, "int", lines > UpdateWindow.MaxLines)  ; SB_VERT
        lines := Min(lines, UpdateWindow.MaxLines)
        text.GetPos(, &y)
        height := lines * UpdateWindow._lineHeight + 4
        text.Move(, , , height)
        y += height + 14
        busy := g["Busy"]
        SendMessage(0x40A, view.busy, 30, busy)  ; PBM_SETMARQUEE
        busy.Move(, y)
        busy.Visible := view.busy
        if (view.busy)
            y += 4 + 14
        right := g.MarginX + w
        for name in ["Secondary", "Primary"] {
            button := g[name]
            label := view.%name%
            button.Visible := label != ""
            if (label = "")
                continue
            button.Text := label
            button.GetPos(, , &bw)
            button.Move(right - bw, y)
            right -= bw + 8
        }
        g[view.primary != "" ? "Primary" : "Secondary"].Opt("+Default")
        for name in ["Heading", "Text", "Primary", "Secondary"]
            g[name].Redraw()
    }

    static _Focus() {
        view := UpdateWindow._view
        name := view.primary != "" ? "Primary" : view.secondary != "" ? "Secondary" : ""
        if (name != "")
            UpdateWindow.Gui[name].Focus()
    }
}
