#Requires AutoHotkey v2.0

class WindowPlacement_Tests {
    ; Monitor 1: primary 1920x1080 at 96 DPI with a 40 px taskbar.
    ; Monitor 2: 2560x1440 at 144 DPI to the right, no taskbar.
    static Ctx(win := unset, mouse := unset) {
        m1 := { index: 1, primary: true, left: 0, top: 0, right: 1920, bottom: 1080,
            work: { left: 0, top: 0, right: 1920, bottom: 1040 }, dpi: 96 }
        m2 := { index: 2, primary: false, left: 1920, top: 0, right: 4480, bottom: 1440,
            work: { left: 1920, top: 0, right: 4480, bottom: 1440 }, dpi: 144 }
        return { monitors: [m1, m2],
            mouse: IsSet(mouse) ? mouse : { x: 100, y: 100 },
            activeMonitor: 2,
            window: IsSet(win) ? win : { left: 100, top: 100, width: 800, height: 600, state: "normal", monitor: 1 } }
    }

    static Spec(pairs*) {
        m := Map()
        m.CaseSense := "Off"
        if pairs.Length
            m.Set(pairs*)
        return m
    }

    static Rect(r) => r.x "," r.y " " r.width "x" r.height

    static Test_EmptySpecKeepsWindow() {
        t := WindowPlacement.Resolve(Map(), WindowPlacement_Tests.Ctx())
        Assert.Equal("100,100 800x600", WindowPlacement_Tests.Rect(t))
        Assert.Equal(1, t.monitor)
        Assert.Equal("normal", t.state)
        Assert.False(t.geometric)
    }

    static Test_SnapLeftFillsHalfTheWorkArea() {
        t := WindowPlacement.Resolve(Map("snap", "left"), WindowPlacement_Tests.Ctx())
        Assert.Equal("0,0 960x1040", WindowPlacement_Tests.Rect(t))
        t := WindowPlacement.Resolve(Map("snap", "right", "monitor", 2), WindowPlacement_Tests.Ctx())
        Assert.Equal("3200,0 1280x1440", WindowPlacement_Tests.Rect(t))
    }

    static Test_SnapUsesFullMonitorWhenAsked() {
        t := WindowPlacement.Resolve(Map("snap", "bottom", "area", "monitor"), WindowPlacement_Tests.Ctx())
        Assert.Equal("0,540 1920x540", WindowPlacement_Tests.Rect(t))
    }

    static Test_ThirdsAndQuarters() {
        ctx := WindowPlacement_Tests.Ctx()
        Assert.Equal("640,0 640x1040", WindowPlacement_Tests.Rect(WindowPlacement.Resolve(Map("snap", "centerThird"), ctx)))
        Assert.Equal("640,0 1280x1040", WindowPlacement_Tests.Rect(WindowPlacement.Resolve(Map("snap", "rightTwoThirds"), ctx)))
        Assert.Equal("960,520 960x520", WindowPlacement_Tests.Rect(WindowPlacement.Resolve(Map("snap", "bottomRight"), ctx)))
        Assert.Equal("0,0 1920x1040", WindowPlacement_Tests.Rect(WindowPlacement.Resolve(Map("snap", "full"), ctx)))
    }

    static Test_MarginLeavesEqualGaps() {
        ; 10 logical px at 144 DPI is 15 px: 15 at the edges, 7.5 per side between zones.
        ctx := WindowPlacement_Tests.Ctx()
        l := WindowPlacement.Resolve(Map("snap", "left", "monitor", 2, "margin", 10), ctx)
        r := WindowPlacement.Resolve(Map("snap", "right", "monitor", 2, "margin", 10), ctx)
        Assert.Equal(1935, l.x)
        Assert.Equal(15, l.y)
        Assert.Equal(15, r.x + r.width <= 4480 ? 4480 - (r.x + r.width) : -1)
        Assert.Equal(15, r.x - (l.x + l.width))
    }

    static Test_GridCell() {
        g := Map("columns", 4, "rows", 2, "column", 2, "row", 2, "columnSpan", 2)
        t := WindowPlacement.Resolve(Map("grid", g), WindowPlacement_Tests.Ctx())
        Assert.Equal("480,520 960x520", WindowPlacement_Tests.Rect(t))
    }

    static Test_GridValidation() {
        Assert.Throws(() => WindowPlacement.GridFractions(Map("columns", 2, "rows", 1, "column", 2, "columnSpan", 2)), "outside the grid")
        Assert.Throws(() => WindowPlacement.GridFractions(Map("rows", 1)), "columns")
        Assert.Throws(() => WindowPlacement.GridFractions(Map("columns", 2, "rows", 1, "cols", 1)), "Unknown placement grid field")
        Assert.Throws(() => WindowPlacement.GridFractions(Map("columns", 0, "rows", 1)), "columns")
        Assert.Throws(() => WindowPlacement.GridFractions("x"), "must be an object")
        f := WindowPlacement.GridFractions(Map("columns", 3, "rows", 1))
        Assert.Near(1 / 3, f[3])
        Assert.Equal(1, f[4])
    }

    static Test_PercentSizeCenteredOnMouse() {
        ctx := WindowPlacement_Tests.Ctx(, { x: 960, y: 520 })
        t := WindowPlacement.Resolve(Map("at", "mouse", "width", "50%", "height", "50%"), ctx)
        Assert.Equal("480,260 960x520", WindowPlacement_Tests.Rect(t))
        Assert.Equal(1, t.monitor)
    }

    static Test_MouseNearEdgeIsKeptInside() {
        ctx := WindowPlacement_Tests.Ctx(, { x: 10, y: 1030 })
        t := WindowPlacement.Resolve(Map("at", "mouse", "width", "50%", "height", "50%"), ctx)
        Assert.Equal("0,520 960x520", WindowPlacement_Tests.Rect(t))
    }

    static Test_MouseOnSecondMonitorPicksIt() {
        ctx := WindowPlacement_Tests.Ctx(, { x: 3200, y: 720 })
        t := WindowPlacement.Resolve(Map("at", "mouse", "width", "50%", "height", "50%"), ctx)
        Assert.Equal(2, t.monitor)
        Assert.Equal("2560,360 1280x720", WindowPlacement_Tests.Rect(t))
    }

    static Test_FitToAreaOffAllowsOverhang() {
        ctx := WindowPlacement_Tests.Ctx(, { x: 10, y: 10 })
        t := WindowPlacement.Resolve(Map("at", "mouse", "width", 200, "height", 100, "fitToArea", false), ctx)
        Assert.Equal("-90,-40 200x100", WindowPlacement_Tests.Rect(t))
    }

    static Test_KeepInsideIsTheOldNameOfFitToArea() {
        ctx := WindowPlacement_Tests.Ctx(, { x: 10, y: 10 })
        spec := Map("at", "mouse", "width", 200, "height", 100, "keepInside", false)
        Assert.Equal("-90,-40 200x100", WindowPlacement_Tests.Rect(WindowPlacement.Resolve(spec, ctx)))
        spec["fitToArea"] := true
        Assert.Equal("0,0 200x100", WindowPlacement_Tests.Rect(WindowPlacement.Resolve(spec, ctx)), "fitToArea wins over keepInside")
    }

    static Test_PixelsScaleWithDpi() {
        t := WindowPlacement.Resolve(Map("monitor", 2, "at", "topLeft", "width", 800, "height", 600), WindowPlacement_Tests.Ctx())
        Assert.Equal("1920,0 1200x900", WindowPlacement_Tests.Rect(t))
    }

    static Test_AnchorAndOffsets() {
        ctx := WindowPlacement_Tests.Ctx()
        t := WindowPlacement.Resolve(Map("at", "bottomRight", "x", -20, "y", -20, "width", 400, "height", 300), ctx)
        Assert.Equal("1500,720 400x300", WindowPlacement_Tests.Rect(t))
        t := WindowPlacement.Resolve(Map("at", "center", "anchor", "topLeft", "width", 100, "height", 100), ctx)
        Assert.Equal("960,520 100x100", WindowPlacement_Tests.Rect(t))
        t := WindowPlacement.Resolve(Map("x", "10%", "y", "50%", "width", 100, "height", 100), ctx)
        Assert.Equal("192,520 100x100", WindowPlacement_Tests.Rect(t))
    }

    static Test_CenterKeepsSize() {
        t := WindowPlacement.Resolve(Map("snap", "center"), WindowPlacement_Tests.Ctx())
        Assert.Equal("560,220 800x600", WindowPlacement_Tests.Rect(t))
    }

    static Test_OversizedWindowShrinks() {
        win := { left: 0, top: 0, width: 3000, height: 2000, state: "normal", monitor: 1 }
        t := WindowPlacement.Resolve(Map("snap", "center"), WindowPlacement_Tests.Ctx(win))
        Assert.Equal("0,0 1920x1040", WindowPlacement_Tests.Rect(t))
    }

    static Test_MonitorChangeKeepsRelativeSpotAndLogicalSize() {
        ; Centered on monitor 1 -> centered on monitor 2, 1.5x larger for 144 DPI.
        win := { left: 560, top: 220, width: 800, height: 600, state: "normal", monitor: 1 }
        t := WindowPlacement.Resolve(Map("monitor", 2), WindowPlacement_Tests.Ctx(win))
        Assert.Equal("2600,270 1200x900", WindowPlacement_Tests.Rect(t))
        Assert.False(t.geometric)
    }

    static Test_NextAndPreviousWrap() {
        ctx := WindowPlacement_Tests.Ctx()
        Assert.Equal(2, WindowPlacement.Resolve(Map("monitor", "next"), ctx).monitor)
        Assert.Equal(2, WindowPlacement.Resolve(Map("monitor", "previous"), ctx).monitor)
        ctx.window.monitor := 2
        Assert.Equal(1, WindowPlacement.Resolve(Map("monitor", "next"), ctx).monitor)
    }

    static Test_NamedMonitors() {
        ctx := WindowPlacement_Tests.Ctx(, { x: 3000, y: 10 })
        Assert.Equal(1, WindowPlacement.Resolve(Map("monitor", "primary"), ctx).monitor)
        Assert.Equal(2, WindowPlacement.Resolve(Map("monitor", "mouse"), ctx).monitor)
        Assert.Equal(2, WindowPlacement.Resolve(Map("monitor", "active"), ctx).monitor)
        Assert.Equal(1, WindowPlacement.Resolve(Map("monitor", "window"), ctx).monitor)
    }

    static Test_MissingMonitorFallsBack() {
        ctx := WindowPlacement_Tests.Ctx()
        ctx.monitors[1].primary := false
        ctx.monitors[2].primary := true
        t := WindowPlacement.Resolve(Map("monitor", 3, "snap", "left"), ctx)
        Assert.Equal(2, t.monitor)
        Assert.Equal("", WindowPlacement.Resolve(Map("monitor", 3, "fallback", "skip"), ctx))
    }

    static Test_MouseOffEveryMonitorUsesPrimary() {
        ctx := WindowPlacement_Tests.Ctx(, { x: -500, y: -500 })
        Assert.Equal(1, WindowPlacement.Resolve(Map("monitor", "mouse"), ctx).monitor)
    }

    static Test_StateDefaults() {
        maxed := { left: 0, top: 0, width: 1920, height: 1040, state: "maximized", monitor: 1 }
        ctx := WindowPlacement_Tests.Ctx(maxed)
        Assert.Equal("maximized", WindowPlacement.Resolve(Map("monitor", 2), ctx).state)
        Assert.Equal("normal", WindowPlacement.Resolve(Map("snap", "left"), ctx).state)
        Assert.Equal("minimized", WindowPlacement.Resolve(Map("snap", "left", "state", "minimized"), ctx).state)
        Assert.True(WindowPlacement.Resolve(Map("width", 10), ctx).geometric)
    }

    static Test_ValidateAcceptsFullSpec() {
        spec := Map("monitor", 2, "fallback", "skip", "area", "monitor", "margin", 8, "width", "50%", "height", 400,
            "at", "mouse", "anchor", "topLeft", "x", -10, "y", "5%", "keepInside", false, "state", "maximized",
            "alwaysOnTop", true, "zOrder", "bottom", "activate", false)
        Assert.True(WindowPlacement.Validate(spec) == spec)
        Assert.True(WindowPlacement.Validate(Map("monitor", "next", "snap", "leftThird")) is Map)
    }

    static Test_ValidateRejectsBadFields() {
        v := (pairs*) => (*) => WindowPlacement.Validate(Map(pairs*))
        Assert.Throws(v("colour", 1), "Unknown placement field")
        Assert.Throws(v("monitor", 0), "monitor")
        Assert.Throws(v("monitor", "left"), "monitor")
        Assert.Throws(v("monitor", "2"), "monitor")
        Assert.Throws(v("snap", "middle"), "snap")
        Assert.Throws(v("snap", "left", "grid", Map("columns", 1, "rows", 1)), "both snap and grid")
        Assert.Throws(v("at", "nowhere"), "at must be")
        Assert.Throws(v("anchor", "mouse"), "anchor must be")
        Assert.Throws(v("width", "half"), "percentage")
        Assert.Throws(v("width", 0), "above 0")
        Assert.Throws(v("height", "-5%"), "above 0")
        Assert.Throws(v("x", "10"), "percentage")
        Assert.Throws(v("state", "hidden"), "state")
        Assert.Throws(v("area", 1), "area")
        Assert.Throws(v("zOrder", "front"), "zOrder")
        Assert.Throws(v("keepInside", "yes"), "true or false")
        Assert.Throws(v("activate", 2), "true or false")
        Assert.Throws(v("margin", -1), "margin")
        Assert.Throws(v("margin", "5"), "margin")
        Assert.Throws(() => WindowPlacement.Validate("left"), "must be an object")
    }

    static Test_ParseLength() {
        Assert.Equal(150, WindowPlacement.ParseLength(100, 1000, 1.5))
        Assert.Equal(250, WindowPlacement.ParseLength("25%", 1000, 1.5))
        Assert.Equal(-100, WindowPlacement.ParseLength(" -10 %", 1000, 1))
        Assert.Throws(() => WindowPlacement.ParseLength("abc%", 1, 1, "width"), "placement width")
    }

    static Test_OuterRectAddsInvisibleFrame() {
        o := WindowPlacement.OuterRect({ x: 0, y: 0, width: 960, height: 1040 }, { left: 7, top: 0, right: 7, bottom: 7 })
        Assert.Equal("-7,0 974x1047", WindowPlacement_Tests.Rect(o))
    }

    static Test_DescribeRoundTrips() {
        ctx := WindowPlacement_Tests.Ctx()
        win := { left: 2560, top: 360, width: 1280, height: 720, state: "normal" }
        spec := WindowPlacement.Describe(win, ctx.monitors[2])
        Assert.Equal("25%", spec["x"])
        Assert.Equal("50%", spec["width"])
        Assert.Equal(2, spec["monitor"])
        Assert.False(spec["fitToArea"])
        t := WindowPlacement.Resolve(spec, ctx)
        Assert.Equal("2560,360 1280x720", WindowPlacement_Tests.Rect(t))
        Assert.Equal("normal", t.state)
        Assert.True(WindowPlacement.Validate(spec) is Map)
    }

    static Test_DescribeMaximizedKeepsOnlyMonitorAndState() {
        ctx := WindowPlacement_Tests.Ctx()
        spec := WindowPlacement.Describe({ left: 0, top: 0, width: 1, height: 1, state: "maximized" }, ctx.monitors[1])
        Assert.Equal(2, spec.Count)
        Assert.Equal("maximized", spec["state"])
    }

    static Test_PercentFormatting() {
        Assert.Equal("33.33%", WindowPlacement.Percent(1 / 3))
        Assert.Equal("50%", WindowPlacement.Percent(0.5))
        Assert.Equal("12.5%", WindowPlacement.Percent(0.125))
        Assert.Equal("0%", WindowPlacement.Percent(0))
    }

    static Test_MergeLaterWins() {
        m := WindowPlacement.Merge(Map("monitor", 1, "snap", "left"), Map("Snap", "right"), "not a map")
        Assert.Equal(1, m["monitor"])
        Assert.Equal("right", m["snap"])
        Assert.Equal(2, m.Count)
    }
}
TestRunner.Add(WindowPlacement_Tests)
