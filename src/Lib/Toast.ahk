#Requires AutoHotkey v2.0

class Toast {
    ; ==================== Toast Utilities ====================
    ;
    ; Lightweight, configurable toast notifications rendered at lower-center.
    ; Usage:
    ;   ShowToast({ text: "⏯", size: 24 }, { text: "Play/Pause", size: 14 })
    ; Each argument may be:
    ;   - String: rendered with defaults
    ;   - Object: keys: text, size, color, name, bold, italic, spacing, width, align
    ;
    ; Notes:
    ;   - Automatically destroys the previous toast to avoid overlap
    ;   - Requests rounded corners via DWM (safe no-op if unsupported)
    ;   - Fades out smoothly, then destroys
    ;   - options.onClick: fn() to call when the toast is clicked, which closes it
    static _click := { hwnd: 0, fn: "" }

    static ShowToast_Destroy(gui) {
        ; Safely destroy a GUI if it exists (ignore errors)
        try {
            if (IsObject(gui))
                gui.Destroy()
        }
    }

    static ShowToast_ApplyRoundedCorners(hwnd) {
        ; Ask DWM for rounded corners (Windows 11+). No-op if unsupported.
        DWMWCP_ROUND := 2 ; DWM_WINDOW_CORNER_PREFERENCE: round small
        try DllCall("dwmapi\DwmSetWindowAttribute", "ptr", hwnd, "int", 33, "int*", DWMWCP_ROUND, "int", 4)
    }

    static ShowToast_FadeOut(gui, startOpacity := 178, step := 30, interval := 25) {
        ; Begin fade-out lifecycle for a toast GUI
        try hwnd := gui.Hwnd
        catch
            return
        if !WinExist("ahk_id " hwnd)
            return

        gui.Opacity := startOpacity
        SetTimer(() => Toast.ShowToast_FadeStep(gui, step, interval), -interval)
    }

    static ShowToast_FadeStep(gui, step, interval, *) {
        ; Lower opacity and reschedule until destroyed
        try hwnd := gui.Hwnd
        catch
            return
        if !WinExist("ahk_id " hwnd)
            return

        gui.Opacity -= step
        if (gui.Opacity <= 0) {
            gui.Destroy()
            return
        }

        WinSetTransparent(gui.Opacity, hwnd)
        SetTimer(() => Toast.ShowToast_FadeStep(gui, step, interval), -interval)
    }

    ; Makes a click anywhere on the toast close it and call fn. Only the latest
    ; toast is on screen, so one entry is enough.
    static ShowToast_OnClick(gui, fn) {
        static handler := ObjBindMethod(Toast, "_OnMouseDown"), installed := false
        Toast._click := { hwnd: gui.Hwnd, gui: gui, fn: fn }
        if !installed
            OnMessage(0x0201, handler)  ; WM_LBUTTONDOWN
        installed := true
    }

    static _OnMouseDown(wParam, lParam, msg, hwnd) {
        target := Toast._click
        if (!target.hwnd || DllCall("GetAncestor", "ptr", hwnd, "uint", 2, "ptr") != target.hwnd)  ; GA_ROOT
            return
        Toast._click := { hwnd: 0, fn: "" }
        SetTimer(target.fn, -1)
        Toast.ShowToast_Destroy(target.gui)
        return 0
    }

    ; Pure: the shared width of a toast's lines: the measured width, at least
    ; minWidth, at most maxWidth (logical pixels), which wins over minWidth.
    static FitWidth(measured, minWidth, maxWidth) => Round(Max(1, Min(Max(minWidth, measured), maxWidth)))

    static ShowToast(options := unset, lines*) {
        ; Render a toast at lower-center with per-line configuration
        static LastToast := 0
        prev := LastToast
        Toast.ShowToast_Destroy(prev)

        newGui := Gui("+AlwaysOnTop +ToolWindow -Caption +DPIScale")
        ; Resolve defaults (allow overrides via defaultOpts)
        marginX := 16
        marginY := 16
        defaultSize := 12
        defaultColor := "E8E8E8"
        ; Lines are as wide as the longest one (at least minWidth), up to
        ; maxWidthPct of the screen, past which they wrap. A width option fixes it.
        defaultWidth := 0
        minWidth := 130
        maxWidthPct := 0.4
        defaultAlign := "Center"
        backColor := "2D2D2D"
        opacity := Round(255 * 0.9)
        bottomPct := 0.20  ; distance from bottom edge (0.20 = 20%)
        fadeDelay := 1500
        fadeStep := 30
        fadeInterval := 25

        if IsSet(options) && IsObject(options) {
            if options.HasProp("marginX")
                marginX := options.marginX
            if options.HasProp("marginY")
                marginY := options.marginY
            if options.HasProp("size")
                defaultSize := options.size
            if options.HasProp("color")
                defaultColor := options.color
            if options.HasProp("width")
                defaultWidth := options.width
            if options.HasProp("maxWidthPct")
                maxWidthPct := options.maxWidthPct
            if options.HasProp("align")
                defaultAlign := options.align
            if options.HasProp("backColor")
                backColor := options.backColor
            if options.HasProp("opacity")
                opacity := options.opacity
            if options.HasProp("bottomPct")
                bottomPct := options.bottomPct
            if options.HasProp("fadeDelay")
                fadeDelay := options.fadeDelay
            if options.HasProp("fadeStep")
                fadeStep := options.fadeStep
            if options.HasProp("fadeInterval")
                fadeInterval := options.fadeInterval
        }

        newGui.MarginX := marginX
        newGui.MarginY := marginY

        specs := []
        for idx, line in lines {
            text := ""
            size := defaultSize
            color := defaultColor
            width := defaultWidth
            align := defaultAlign
            spacing := idx > 1 ? 12 : 0
            name := ""
            bold := false
            italic := false

            if (Type(line) = "String") {
                text := line
            } else if IsObject(line) {
                if line.HasProp("text")
                    text := line.text
                if line.HasProp("size")
                    size := line.size
                if line.HasProp("color")
                    color := line.color
                if line.HasProp("width")
                    width := line.width
                if line.HasProp("align")
                    align := line.align
                if line.HasProp("spacing")
                    spacing := line.spacing
                if line.HasProp("name")
                    name := line.name
                if line.HasProp("bold")
                    bold := !!line.bold
                if line.HasProp("italic")
                    italic := !!line.italic
            }

            opt := "s" size " c" color
            if bold
                opt := opt " Bold"
            if italic
                opt := opt " Italic"

            specs.Push({ text: text, opt: opt, name: name, width: width, align: align, spacing: spacing })
        }

        ; Measure the lines that have no fixed width, unwrapped, in their font.
        autoWidth := minWidth
        measure := Gui("+DPIScale")
        for spec in specs {
            ; Fonts carry over from line to line, so every line sets it here too.
            if (spec.name != "")
                measure.SetFont(spec.opt, spec.name)
            else
                measure.SetFont(spec.opt)
            if spec.width
                continue
            measure.Add("Text", , spec.text).GetPos(, , &w)
            autoWidth := Max(autoWidth, w + 2)
        }
        measure.Destroy()
        autoWidth := Toast.FitWidth(autoWidth, minWidth, A_ScreenWidth * maxWidthPct * 96 / A_ScreenDPI - 2 * marginX)

        for spec in specs {
            if (spec.name != "")
                newGui.SetFont(spec.opt, spec.name)
            else
                newGui.SetFont(spec.opt)

            ctrlOpts := "w" (spec.width ? spec.width : autoWidth) " " spec.align
            if (spec.spacing && spec.spacing > 0)
                ctrlOpts := "y+" spec.spacing " " ctrlOpts

            newGui.Add("Text", ctrlOpts, spec.text)
        }

        Y := A_ScreenHeight - (A_ScreenHeight * bottomPct)
        newGui.BackColor := backColor
        newGui.Show("xCenter y" . Y . " NoActivate")

        Toast._click := { hwnd: 0, fn: "" }
        if (IsSet(options) && IsObject(options) && options.HasProp("onClick"))
            Toast.ShowToast_OnClick(newGui, options.onClick)
        Toast.ShowToast_ApplyRoundedCorners(newGui.Hwnd)
        WinSetTransparent(opacity, newGui.Hwnd)
        SetTimer(() => Toast.ShowToast_FadeOut(newGui, opacity, fadeStep, fadeInterval), -fadeDelay)
        LastToast := newGui
    }
}
