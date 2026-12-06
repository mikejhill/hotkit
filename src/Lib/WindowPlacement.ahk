#Requires AutoHotkey v2.0

; Places a window from a declarative spec (a Map, usually from config):
;
;   WindowPlacement.Apply(hwnd, Map("monitor", 2, "snap", "left"))
;   WindowPlacement.Apply(hwnd, Map("at", "mouse", "width", "50%", "height", "50%"))
;
; Spec fields (all optional; omitted ones keep the window's current value):
;   monitor     1, 2, ... | "primary" | "mouse" | "active" | "window" | "next" | "previous"
;   fallback    "primary" (default) | "skip": what to do when the monitor doesn't exist
;   area        "work" (default, excludes the taskbar) | "monitor"
;   snap        a zone name (see Zones) or "center"
;   grid        { columns, rows, column, row, columnSpan, rowSpan }
;   margin      gap around a snap or grid zone
;   width, height, x, y   a number (logical pixels, scaled by the monitor's DPI) or "N%" of the area
;   at          a point of the area (see Points) or "mouse"; x and y offset from it
;   anchor      the point of the window placed on `at`
;   fitToArea   move and shrink the window so it fits inside the area (default
;               true); keepInside is the old name and still works
;   state       "normal" | "maximized" | "minimized"
;   alwaysOnTop true | false
;   zOrder      "top" | "bottom"
;   activate    true | false (default false here; callers choose)
;
; Rectangles are the window's visible bounds (DWM extended frame bounds), so
; zones sit flush against each other and the screen edges, like Windows Snap.
; Resolve() is pure and unit tested; Apply() and Context() are the Win32 side.
; Everything runs per-monitor DPI aware, in physical pixels.
class WindowPlacement {
    static Fields := ["monitor", "fallback", "area", "snap", "grid", "margin", "width", "height", "at",
        "anchor", "x", "y", "fitToArea", "keepInside", "state", "alwaysOnTop", "zOrder", "activate"]
    static MonitorNames := ["primary", "mouse", "active", "window", "next", "previous"]
    static States := ["normal", "maximized", "minimized"]
    static GridFields := ["columns", "rows", "column", "row", "columnSpan", "rowSpan"]
    static Points := WindowPlacement._Points()
    static Zones := WindowPlacement._Zones()

    static _Points() {
        m := Map()
        m.CaseSense := "Off"
        m.Set("topLeft", [0, 0], "top", [0.5, 0], "topRight", [1, 0], "left", [0, 0.5], "center", [0.5, 0.5],
            "right", [1, 0.5], "bottomLeft", [0, 1], "bottom", [0.5, 1], "bottomRight", [1, 1])
        return m
    }

    ; Zone name -> [left, top, right, bottom] as fractions of the area.
    static _Zones() {
        m := Map()
        m.CaseSense := "Off"
        m.Set("left", [0, 0, 1/2, 1], "right", [1/2, 0, 1, 1], "top", [0, 0, 1, 1/2], "bottom", [0, 1/2, 1, 1],
            "topLeft", [0, 0, 1/2, 1/2], "topRight", [1/2, 0, 1, 1/2],
            "bottomLeft", [0, 1/2, 1/2, 1], "bottomRight", [1/2, 1/2, 1, 1],
            "leftThird", [0, 0, 1/3, 1], "centerThird", [1/3, 0, 2/3, 1], "rightThird", [2/3, 0, 1, 1],
            "leftTwoThirds", [0, 0, 2/3, 1], "rightTwoThirds", [1/3, 0, 1, 1], "full", [0, 0, 1, 1])
        return m
    }

    ; ---------------- Validation                    ------------------------------

    ; Throws a ValueError naming the first bad field; returns the spec.
    static Validate(spec) {
        if !(spec is Map)
            throw ValueError("A placement must be an object.")
        for key, value in spec {
            if !WindowPlacement._In(WindowPlacement.Fields, key)
                throw ValueError("Unknown placement field: " key)
        }
        if spec.Has("monitor") {
            m := spec["monitor"]
            if !(WindowPlacement._IsInt(m) && m >= 1) && !(!IsNumber(m) && WindowPlacement._In(WindowPlacement.MonitorNames, m))
                throw ValueError("placement monitor must be a number from 1 or one of: " WindowPlacement._Join(WindowPlacement.MonitorNames))
        }
        WindowPlacement._Enum(spec, "fallback", ["primary", "skip"])
        WindowPlacement._Enum(spec, "area", ["work", "monitor"])
        WindowPlacement._Enum(spec, "state", WindowPlacement.States)
        WindowPlacement._Enum(spec, "zOrder", ["top", "bottom"])
        if spec.Has("snap") && spec["snap"] != "center" && !WindowPlacement.Zones.Has(spec["snap"])
            throw ValueError("placement snap must be center or one of: " WindowPlacement._Join(WindowPlacement._Keys(WindowPlacement.Zones)))
        if spec.Has("snap") && spec.Has("grid")
            throw ValueError("placement can't have both snap and grid.")
        if spec.Has("grid")
            WindowPlacement.GridFractions(spec["grid"])
        for f in ["at", "anchor"] {
            if spec.Has(f) && !WindowPlacement.Points.Has(spec[f]) && !(f = "at" && spec[f] = "mouse")
                throw ValueError("placement " f " must be " (f = "at" ? "mouse or " : "") "one of: " WindowPlacement._Join(WindowPlacement._Keys(WindowPlacement.Points)))
        }
        for f in ["width", "height"] {
            if spec.Has(f) && WindowPlacement.ParseLength(spec[f], 1000, 1, f) <= 0
                throw ValueError("placement " f " must be above 0.")
        }
        for f in ["x", "y"] {
            if spec.Has(f)
                WindowPlacement.ParseLength(spec[f], 1000, 1, f)
        }
        if spec.Has("margin") && !(IsNumber(spec["margin"]) && !(spec["margin"] is String) && spec["margin"] >= 0)
            throw ValueError("placement margin must be a number of pixels from 0.")
        for f in ["fitToArea", "keepInside", "alwaysOnTop", "activate"] {
            if spec.Has(f) && !WindowPlacement._IsBool(spec[f])
                throw ValueError("placement " f " must be true or false.")
        }
        return spec
    }

    static _Enum(spec, field, allowed) {
        if spec.Has(field) && (IsNumber(spec[field]) || !WindowPlacement._In(allowed, spec[field]))
            throw ValueError("placement " field " must be one of: " WindowPlacement._Join(allowed))
    }

    ; A number is logical pixels (times scale); "N%" is a share of total.
    static ParseLength(value, total, scale, field := "value") {
        if (value is String && SubStr(value, -1) = "%") {
            pct := Trim(SubStr(value, 1, -1))
            if IsNumber(pct)
                return total * pct / 100
        } else if (IsNumber(value) && !(value is String)) {
            return value * scale
        }
        throw ValueError("placement " field " must be a number of pixels or a percentage such as `"50%`".")
    }

    ; [left, top, right, bottom] fractions of a grid cell span; validates.
    static GridFractions(grid) {
        if !(grid is Map)
            throw ValueError("placement grid must be an object.")
        for key in grid {
            if !WindowPlacement._In(WindowPlacement.GridFields, key)
                throw ValueError("Unknown placement grid field: " key)
        }
        n := Map()
        for f in WindowPlacement.GridFields {
            v := grid.Has(f) ? grid[f] : (InStr(f, "Span") || f = "column" || f = "row" ? 1 : "")
            if (v = "" || !WindowPlacement._IsInt(v) || v < 1)
                throw ValueError("placement grid " f " must be a whole number from 1.")
            n[f] := v
        }
        if (n["column"] + n["columnSpan"] - 1 > n["columns"] || n["row"] + n["rowSpan"] - 1 > n["rows"])
            throw ValueError("placement grid cell is outside the grid.")
        return [(n["column"] - 1) / n["columns"], (n["row"] - 1) / n["rows"],
            (n["column"] - 1 + n["columnSpan"]) / n["columns"], (n["row"] - 1 + n["rowSpan"]) / n["rows"]]
    }

    ; ---------------- Resolution (pure)             ------------------------------

    ; ctx: {
    ;   monitors: [{ index, primary, left, top, right, bottom, work: {left, top, right, bottom}, dpi }],
    ;   mouse: { x, y }, activeMonitor: index,
    ;   window: { left, top, width, height, state, monitor }   (visible bounds; state normal/maximized/minimized)
    ; }
    ; Returns { monitor, x, y, width, height, state, geometric } (visible bounds),
    ; or "" when the monitor is missing and fallback is "skip".
    static Resolve(spec, ctx) {
        win := ctx.window
        at := MapGet(spec, "at", "")
        snap := MapGet(spec, "snap", "")
        mon := WindowPlacement.PickMonitor(MapGet(spec, "monitor", at = "mouse" ? "mouse" : "window"),
            MapGet(spec, "fallback", "primary"), ctx)
        if !IsObject(mon)
            return ""
        full := MapGet(spec, "area", "work") = "monitor"
        area := full ? mon : mon.work
        areaW := area.right - area.left, areaH := area.bottom - area.top
        scale := mon.dpi / 96
        src := WindowPlacement.MonitorByIndex(ctx.monitors, win.monitor)
        if !IsObject(src)
            src := mon
        srcArea := full ? src : src.work
        geometric := false
        for f in ["snap", "grid", "width", "height", "at", "x", "y"] {
            if spec.Has(f)
                geometric := true
        }
        margin := MapGet(spec, "margin", 0) * scale
        if (spec.Has("grid") || (snap != "" && snap != "center")) {
            r := WindowPlacement.ZoneRect(spec.Has("grid") ? WindowPlacement.GridFractions(spec["grid"]) : WindowPlacement.Zones[snap],
                area, margin)
        } else {
            ratio := mon.dpi / src.dpi
            w := spec.Has("width") ? WindowPlacement.ParseLength(spec["width"], areaW, scale, "width") : win.width * ratio
            h := spec.Has("height") ? WindowPlacement.ParseLength(spec["height"], areaH, scale, "height") : win.height * ratio
            if (snap = "center" && at = "")
                at := "center"
            if (at != "" || spec.Has("x") || spec.Has("y")) {
                if (at = "")
                    at := "topLeft"
                if (at = "mouse") {
                    refX := ctx.mouse.x, refY := ctx.mouse.y, anchor := "center"
                } else {
                    p := WindowPlacement.Points[at]
                    refX := area.left + p[1] * areaW, refY := area.top + p[2] * areaH, anchor := at
                }
                a := WindowPlacement.Points[MapGet(spec, "anchor", anchor)]
                x := refX + WindowPlacement.ParseLength(MapGet(spec, "x", 0), areaW, scale, "x") - a[1] * w
                y := refY + WindowPlacement.ParseLength(MapGet(spec, "y", 0), areaH, scale, "y") - a[2] * h
            } else if (mon.index != src.index) {
                ; Keep the window's center at the same relative spot of the new area.
                srcW := srcArea.right - srcArea.left, srcH := srcArea.bottom - srcArea.top
                x := area.left + (win.left + win.width / 2 - srcArea.left) / srcW * areaW - w / 2
                y := area.top + (win.top + win.height / 2 - srcArea.top) / srcH * areaH - h / 2
            } else {
                x := win.left, y := win.top
            }
            if (WindowPlacement.FitsToArea(spec)) {
                w := Min(w, areaW), h := Min(h, areaH)
                x := Max(area.left, Min(x, area.right - w))
                y := Max(area.top, Min(y, area.bottom - h))
            }
            r := { x: Round(x), y: Round(y), width: Round(w), height: Round(h) }
        }
        state := spec.Has("state") ? spec["state"] : (geometric ? "normal" : win.state)
        return { monitor: mon.index, x: r.x, y: r.y, width: r.width, height: r.height, state: state, geometric: geometric }
    }

    ; Whether to fit the window into the area: fitToArea, or its old name
    ; keepInside, else true.
    static FitsToArea(spec) => spec.Has("fitToArea") ? spec["fitToArea"] : MapGet(spec, "keepInside", true)

    ; Pixel rectangle of a fractional zone. margin insets outer edges fully and
    ; shared edges by half, so the gap between neighbors equals the gap at the edge.
    static ZoneRect(f, area, margin := 0) {
        w := area.right - area.left, h := area.bottom - area.top
        inset := (fraction) => (fraction = 0 || fraction = 1) ? margin : margin / 2
        left := Round(area.left + f[1] * w + inset(f[1]))
        top := Round(area.top + f[2] * h + inset(f[2]))
        right := Round(area.left + f[3] * w - inset(f[3]))
        bottom := Round(area.top + f[4] * h - inset(f[4]))
        return { x: left, y: top, width: Max(1, right - left), height: Max(1, bottom - top) }
    }

    ; The monitor a spec refers to, or "" to skip.
    static PickMonitor(ref, fallback, ctx) {
        mons := ctx.monitors
        primary := mons.Length ? mons[1] : ""
        for m in mons {
            if m.primary {
                primary := m
                break
            }
        }
        if WindowPlacement._IsInt(ref) {
            m := WindowPlacement.MonitorByIndex(mons, ref)
            if IsObject(m)
                return m
            return fallback = "skip" ? "" : primary
        }
        switch ref, "Off" {
            case "primary": return primary
            case "mouse":
                m := WindowPlacement.MonitorAt(mons, ctx.mouse.x, ctx.mouse.y)
            case "active":
                m := WindowPlacement.MonitorByIndex(mons, ctx.activeMonitor)
            case "next", "previous":
                m := WindowPlacement.MonitorByIndex(mons, ctx.window.monitor)
                if IsObject(m) {
                    pos := 0
                    for i, candidate in mons {
                        if (candidate.index = m.index)
                            pos := i
                    }
                    m := mons[Mod(pos - 1 + (ref = "next" ? 1 : mons.Length - 1), mons.Length) + 1]
                }
            default:
                m := WindowPlacement.MonitorByIndex(mons, ctx.window.monitor)
        }
        return IsObject(m) ? m : primary
    }

    static MonitorByIndex(mons, index) {
        for m in mons {
            if (m.index = index)
                return m
        }
        return ""
    }

    static MonitorAt(mons, x, y) {
        for m in mons {
            if (x >= m.left && x < m.right && y >= m.top && y < m.bottom)
                return m
        }
        return ""
    }

    ; Outer window rectangle for visible bounds r, given the invisible frame
    ; insets { left, top, right, bottom } of the window.
    static OuterRect(r, insets) => { x: r.x - insets.left, y: r.y - insets.top,
        width: r.width + insets.left + insets.right, height: r.height + insets.top + insets.bottom }

    ; Placement spec that reproduces a window: percentages of its monitor's work
    ; area, so it carries over to monitors of other sizes.
    static Describe(win, mon) {
        spec := Map("monitor", mon.index)
        if (win.state = "normal") {
            work := mon.work
            w := work.right - work.left, h := work.bottom - work.top
            spec["at"] := "topLeft"
            spec["x"] := WindowPlacement.Percent((win.left - work.left) / w)
            spec["y"] := WindowPlacement.Percent((win.top - work.top) / h)
            spec["width"] := WindowPlacement.Percent(win.width / w)
            spec["height"] := WindowPlacement.Percent(win.height / h)
            spec["fitToArea"] := false
        }
        spec["state"] := win.state
        return spec
    }

    static Percent(fraction) => RegExReplace(RegExReplace(Format("{:.2f}", fraction * 100), "(\.\d*?)0+$", "$1"), "\.$") "%"

    ; Field-by-field merge of placement specs; later ones win.
    static Merge(specs*) {
        out := Map()
        out.CaseSense := "Off"
        for s in specs {
            if (s is Map) {
                for k, v in s
                    out[k] := v
            }
        }
        return out
    }

    ; ---------------- Win32                         ------------------------------
    ; mutate: off (reads and moves live windows; covered by the end-to-end suite)

    ; Places hwnd. Returns the resolved target, or "" when skipped. Throws when
    ; Windows refuses the move (for example a window of an elevated app).
    static Apply(hwnd, spec) {
        old := WindowPlacement.EnterPerMonitorDpi()
        try {
            ctx := WindowPlacement.Context(hwnd)
            t := WindowPlacement.Resolve(spec, ctx)
            if !IsObject(t)
                return ""
            if (ctx.window.state != "normal" && (t.state = "normal" || t.geometric || t.monitor != ctx.window.monitor)) {
                DllCall("ShowWindow", "ptr", hwnd, "int", 4) ; SW_SHOWNOACTIVATE restores without focus
                start := A_TickCount
                while (WindowPlacement.State(hwnd) != "normal" && A_TickCount - start < 1000)
                    WindowPlacement.Nap(15, old)
                ; Measure the restored window, but keep the first answer's
                ; monitor and state: the restore changed what "next" or
                ; "keep the state" would mean.
                ctx := WindowPlacement.Context(hwnd)
                t := WindowPlacement.Resolve(WindowPlacement.Merge(spec, Map("monitor", t.monitor, "state", t.state)), ctx)
            }
            if (WindowPlacement.State(hwnd) = "normal")
                WindowPlacement.MoveVisible(hwnd, t, old)
            switch t.state {
                case "maximized":
                    ; Maximizes on the monitor the window now sits on. Windows has
                    ; no maximize that leaves focus alone, so focus goes back.
                    if (WindowPlacement.State(hwnd) != "maximized") {
                        prev := WinExist("A")
                        DllCall("ShowWindow", "ptr", hwnd, "int", 3) ; SW_MAXIMIZE
                        if (!MapGet(spec, "activate", false) && prev && prev != hwnd && WinExist("ahk_id " prev))
                            try WinActivate("ahk_id " prev)
                    }
                case "minimized":
                    if (WindowPlacement.State(hwnd) != "minimized")
                        DllCall("ShowWindow", "ptr", hwnd, "int", 7) ; SW_SHOWMINNOACTIVE
            }
            ; Restack first: sending a window to the bottom clears always-on-top.
            if (MapGet(spec, "zOrder", "") != "")
                DllCall("SetWindowPos", "ptr", hwnd, "ptr", spec["zOrder"] = "bottom" ? 1 : 0,
                    "int", 0, "int", 0, "int", 0, "int", 0, "uint", 0x13) ; NOSIZE|NOMOVE|NOACTIVATE
            if spec.Has("alwaysOnTop")
                WinSetAlwaysOnTop(!!spec["alwaysOnTop"], "ahk_id " hwnd)
            return t
        } finally {
            WindowPlacement.LeaveDpi(old)
        }
    }

    ; Moves a normal window back to an earlier result of Apply, for apps that
    ; move their window again just after it opens. Relative fields such as
    ; "next" or "mouse" are not evaluated again.
    static Reapply(hwnd, t) {
        if !IsObject(t) || t.state != "normal" || WindowPlacement.State(hwnd) != "normal"
            return
        old := WindowPlacement.EnterPerMonitorDpi()
        try WindowPlacement.MoveVisible(hwnd, t, old)
        finally WindowPlacement.LeaveDpi(old)
    }

    ; Moves a normal window so its visible bounds are t. A move to a monitor
    ; with another scale makes the app resize itself (WM_DPICHANGED), so the
    ; size is set again until it holds or three tries pass.
    static MoveVisible(hwnd, t, outer := 0) {
        loop 3 {
            cur := WindowPlacement.VisibleRect(hwnd)
            if (cur.x = t.x && cur.y = t.y && cur.width = t.width && cur.height = t.height)
                return
            o := WindowPlacement.OuterRect(t, WindowPlacement.FrameInsets(hwnd))
            if !DllCall("SetWindowPos", "ptr", hwnd, "ptr", 0, "int", o.x, "int", o.y, "int", o.width, "int", o.height,
                    "uint", 0x214) ; NOZORDER|NOACTIVATE|NOOWNERZORDER
                throw OSError(A_LastError, , "Windows refused to move the window (it may belong to an app running as administrator).")
            if (A_Index > 1)
                WindowPlacement.Nap(50, outer)
        }
    }

    static State(hwnd) => DllCall("IsIconic", "ptr", hwnd) ? "minimized" : DllCall("IsZoomed", "ptr", hwnd) ? "maximized" : "normal"

    static WindowRect(hwnd) {
        rc := Buffer(16, 0)
        DllCall("GetWindowRect", "ptr", hwnd, "ptr", rc)
        return WindowPlacement._Rect(rc)
    }

    static VisibleRect(hwnd) {
        rc := Buffer(16, 0)
        if DllCall("dwmapi\DwmGetWindowAttribute", "ptr", hwnd, "uint", 9, "ptr", rc, "uint", 16, "int") != 0
            return WindowPlacement.WindowRect(hwnd) ; DWMWA_EXTENDED_FRAME_BOUNDS unavailable
        return WindowPlacement._Rect(rc)
    }

    static FrameInsets(hwnd) {
        o := WindowPlacement.WindowRect(hwnd), v := WindowPlacement.VisibleRect(hwnd)
        return { left: v.x - o.x, top: v.y - o.y, right: (o.x + o.width) - (v.x + v.width),
            bottom: (o.y + o.height) - (v.y + v.height) }
    }

    static _Rect(rc) {
        l := NumGet(rc, 0, "int"), t := NumGet(rc, 4, "int")
        return { x: l, y: t, width: NumGet(rc, 8, "int") - l, height: NumGet(rc, 12, "int") - t }
    }

    ; Live context for Resolve. Call inside EnterPerMonitorDpi.
    static Context(hwnd := 0) {
        mons := WindowPlacement.Monitors()
        pt := Buffer(8, 0)
        DllCall("GetCursorPos", "ptr", pt)
        mouse := { x: NumGet(pt, 0, "int"), y: NumGet(pt, 4, "int") }
        win := { left: 0, top: 0, width: 0, height: 0, state: "normal", monitor: 0 }
        if hwnd {
            r := WindowPlacement.VisibleRect(hwnd)
            win := { left: r.x, top: r.y, width: r.width, height: r.height, state: WindowPlacement.State(hwnd),
                monitor: WindowPlacement.MonitorOfWindow(hwnd, mons) }
        }
        active := WinExist("A")
        return { monitors: mons, mouse: mouse, window: win,
            activeMonitor: active ? WindowPlacement.MonitorOfWindow(active, mons) : 0 }
    }

    static Monitors() {
        mons := []
        primary := MonitorGetPrimary()
        loop MonitorGetCount() {
            MonitorGet(A_Index, &l, &t, &r, &b)
            MonitorGetWorkArea(A_Index, &wl, &wt, &wr, &wb)
            dpi := 96
            try {
                pt := (((t + b) // 2) << 32) | (((l + r) // 2) & 0xFFFFFFFF)
                hmon := DllCall("MonitorFromPoint", "int64", pt, "uint", 2, "ptr")
                dx := 0, dy := 0
                if DllCall("shcore\GetDpiForMonitor", "ptr", hmon, "int", 0, "uint*", &dx, "uint*", &dy, "int") = 0 && dx
                    dpi := dx
            }
            mons.Push({ index: A_Index, primary: A_Index = primary, left: l, top: t, right: r, bottom: b,
                work: { left: wl, top: wt, right: wr, bottom: wb }, dpi: dpi })
        }
        return mons
    }

    ; Index of the monitor showing most of the window (its restored position
    ; when minimized), matched by rectangle.
    static MonitorOfWindow(hwnd, mons) {
        hmon := DllCall("MonitorFromWindow", "ptr", hwnd, "uint", 2, "ptr")
        info := Buffer(40, 0)
        NumPut("uint", 40, info)
        if !DllCall("GetMonitorInfoW", "ptr", hmon, "ptr", info)
            return 0
        l := NumGet(info, 4, "int"), t := NumGet(info, 8, "int")
        for m in mons {
            if (m.left = l && m.top = t)
                return m.index
        }
        return 0
    }

    ; DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 for this thread; returns the old one.
    static EnterPerMonitorDpi() {
        try return DllCall("SetThreadDpiAwarenessContext", "ptr", -4, "ptr")
        return 0
    }

    ; Sleeps in the caller's own DPI context: other threads may run meanwhile.
    static Nap(ms, outer) {
        inner := 0
        if outer
            try inner := DllCall("SetThreadDpiAwarenessContext", "ptr", outer, "ptr")
        Sleep(ms)
        WindowPlacement.LeaveDpi(inner)
    }

    static LeaveDpi(old) {
        if old
            try DllCall("SetThreadDpiAwarenessContext", "ptr", old, "ptr")
    }
    ; mutate: on

    ; ---------------- Helpers                       ------------------------------

    static _IsInt(v) => IsInteger(v) && !(v is String)
    static _IsBool(v) => !(v is String) && (v = 0 || v = 1)

    static _In(list, value) {
        for item in list {
            if (item = value)
                return true
        }
        return false
    }

    static _Keys(m) {
        out := []
        for k in m
            out.Push(k)
        return out
    }

    static _Join(list) {
        s := ""
        for i, v in list
            s .= (i = 1 ? "" : ", ") v
        return s
    }
}
