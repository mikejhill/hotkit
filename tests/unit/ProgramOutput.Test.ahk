#Requires AutoHotkey v2.0

class ProgramOutput_Tests {
    static Bytes(values*) {
        data := Buffer(Max(values.Length, 1), 0)
        for i, value in values
            NumPut("UChar", value, data, i - 1)
        return data
    }

    static Decode(values*) => ProgramOutput.Decode(ProgramOutput_Tests.Bytes(values*), values.Length)

    static Test_ShowMode() {
        Assert.Equal(1, ProgramOutput.ShowMode(""))
        Assert.Equal(0, ProgramOutput.ShowMode("hide"))
        Assert.Equal(3, ProgramOutput.ShowMode("Max"))
        Assert.Equal(7, ProgramOutput.ShowMode("UseErrorLevel Min"))
    }

    static IsUtf16(values*) => ProgramOutput.IsUtf16(ProgramOutput_Tests.Bytes(values*), values.Length)

    static Test_DecodeUtf8() {
        Assert.Equal("", ProgramOutput_Tests.Decode())
        Assert.Equal("a", ProgramOutput_Tests.Decode(0x61))
        Assert.Equal("aé", ProgramOutput_Tests.Decode(0x61, 0xC3, 0xA9))
        Assert.Equal("ab", ProgramOutput_Tests.Decode(0xEF, 0xBB, 0xBF, 0x61, 0x62), "with a mark")
    }

    static Test_DecodeUtf16() {
        data := ProgramOutput_Tests.Bytes(0xFF, 0xFE, 0x61, 0, 0x2D, 0x4E)
        Assert.Equal("a" Chr(0x4E2D), ProgramOutput.Decode(data, 6, true))
    }

    static Test_IsUtf16() {
        Assert.True(ProgramOutput_Tests.IsUtf16(0xFF, 0xFE, 0x2D, 0x4E), "mark")
        Assert.True(ProgramOutput_Tests.IsUtf16(0x61, 0, 0x62, 0), "Latin letters")
        Assert.True(ProgramOutput_Tests.IsUtf16(0x2D, 0x4E, 0x87, 0x65, 0x0D, 0, 0x0A, 0), "only the line end has zeros")
        Assert.True(ProgramOutput_Tests.IsUtf16(0, 0x4E, 0, 0x4E, 0, 0x4E, 0x0A, 0), "zeros in low bytes too")
        Assert.False(ProgramOutput_Tests.IsUtf16(0x61, 0x62, 0x63, 0x64))
        Assert.False(ProgramOutput_Tests.IsUtf16(0, 0x61, 0, 0x62))
        Assert.False(ProgramOutput_Tests.IsUtf16())
    }

    static Test_DecodeSkipsAPartialCharacterOnlyWhenCut() {
        decode := (partial, values*) => ProgramOutput.Decode(ProgramOutput_Tests.Bytes(values*), values.Length, false, partial)
        Assert.Equal("ab", decode(true, 0xA9, 0x61, 0x62))
        Assert.Equal("ab", decode(true, 0x82, 0x82, 0xAC, 0x61, 0x62))
        Assert.Equal("", decode(true, 0x82, 0x82))
        expected := StrGet(ProgramOutput_Tests.Bytes(0x82, 0x61), 2, "CP" DllCall("GetOEMCP", "uint"))
        Assert.Equal(expected, decode(false, 0x82, 0x61), "a whole output starting with a console character")
    }

    static Test_DecodeFallsBackToTheConsoleCodePage() {
        expected := StrGet(ProgramOutput_Tests.Bytes(0x61, 0x82, 0x62), 3, "CP" DllCall("GetOEMCP", "uint"))
        Assert.Equal(expected, ProgramOutput_Tests.Decode(0x61, 0x82, 0x62))
    }

    static Test_CleanKeepsOnlyReadableText() {
        esc := Chr(27)
        Assert.Equal("one`ntwo", ProgramOutput.Clean("`r`none`r`ntwo  `r`n`r`n"))
        Assert.Equal("  indented", ProgramOutput.Clean("`n  indented`n"))
        Assert.Equal("red plain", ProgramOutput.Clean(esc "[1;31mred" esc "[0m plain"))
        Assert.Equal("text", ProgramOutput.Clean(esc "]0;window title" Chr(7) "text"))
        Assert.Equal("a`tbc", ProgramOutput.Clean("a`tb" Chr(0x08) "c"))
    }

    static Test_CleanIsFastOnLongRuns() {
        long := Format("{:32000}", "")
        start := A_TickCount
        Assert.Equal(long "x", ProgramOutput.Clean(long "x"))
        ProgramOutput.Clean(StrReplace(long, " ", "`r") "x")
        Assert.True(A_TickCount - start < 500, "took " (A_TickCount - start) " ms")
    }

    static Test_CleanKeepsTheLastStateOfAProgressLine() {
        Assert.Equal("start`n100%`ndone", ProgramOutput.Clean("start`n10%`r50%`r100%`r`ndone"))
    }

    static Test_TailKeepsShortOutputWhole() {
        r := ProgramOutput.Tail("a`nb")
        Assert.Equal("a`nb", r.text)
        Assert.False(r.cut)
    }

    static Test_TailLimitsLines() {
        text := ""
        loop ProgramOutput.MaxLines
            text .= (A_Index = 1 ? "" : "`n") A_Index
        Assert.False(ProgramOutput.Tail(text).cut, "exactly the limit")
        r := ProgramOutput.Tail("0`n" text)
        Assert.True(r.cut)
        Assert.Equal(text, r.text)
    }

    static Test_TailLimitsCharactersFromALineStart() {
        line := Format("{:0" (ProgramOutput.MaxChars - 10) "}", 0)
        r := ProgramOutput.Tail("a long first line`n" line)
        Assert.True(r.cut)
        Assert.Equal(line, r.text)
        fits := Format("{:0" (ProgramOutput.MaxChars - 2) "}", 0) "`nx"
        Assert.Equal(fits, ProgramOutput.Tail("before`n" fits).text, "a whole first line is kept")
        r := ProgramOutput.Tail(line line)
        Assert.Equal(ProgramOutput.MaxChars, StrLen(r.text), "one long line keeps its end")
        r := ProgramOutput.Tail("first`nlast", true)
        Assert.Equal("first`nlast", r.text, "already starts at a line")
        Assert.True(r.cut)
    }

    static Test_FromLineStart() {
        Assert.Equal("whole", ProgramOutput.FromLineStart("rest of a line`nwhole"))
        Assert.Equal("20%`rdone", ProgramOutput.FromLineStart("0%`r20%`rdone"))
        Assert.Equal("only", ProgramOutput.FromLineStart("only"))
    }

    static Test_RunCapturesBothStreamsAndTheExitCode() {
        r := ProgramOutput.Run(A_ComSpec ' /c "echo out& echo err 1>&2& exit 3"', "Hide")
        Assert.True(r.captured)
        Assert.Equal(3, r.exitCode)
        Assert.Equal("out`nerr", r.output)
        Assert.False(r.cut)
    }

    static Test_RunUsesTheWorkingFolder() {
        r := ProgramOutput.Run(A_ComSpec " /c cd", "Hide", A_WinDir)
        Assert.Equal(StrLower(A_WinDir), StrLower(r.output))
    }

    static Test_RunKeepsTheEndOfLongOutput() {
        r := ProgramOutput.Run(A_ComSpec ' /c "for /l %i in (1,1,5000) do @echo line %i"', "Hide")
        Assert.True(r.cut)
        lines := StrSplit(r.output, "`n")
        Assert.Equal(ProgramOutput.MaxLines, lines.Length)
        Assert.Equal("line 5000", lines[lines.Length])
    }

    static Test_RunReadsUtf16Output() {
        r := ProgramOutput.Run(A_ComSpec " /u /c echo " Chr(0x4E2D) Chr(0x6587), "Hide")
        Assert.Equal(Chr(0x4E2D) Chr(0x6587), r.output)
    }

    static Test_TrimFreesDiskSpace() {
        saved := ProgramOutput.TrimBytes
        ProgramOutput.TrimBytes := 1048576
        try {
            started := ProgramOutput._Start("powershell.exe -NoProfile -Command `"$s = 'y' * 1000000; 1..12 | % { $s }`"", 0, "")
            DllCall("WaitForSingleObject", "ptr", started.process, "uint", 20000)
            DllCall("CloseHandle", "ptr", started.process)
            size := started.reader.Length
            ProgramOutput._Trim(started)
            allocated := ProgramOutput._Info(started).allocated
            started.done := true
            ProgramOutput._Tend(started)
        } finally {
            ProgramOutput.TrimBytes := saved
        }
        Assert.True(size > 12000000, "wrote " size)
        Assert.True(allocated < 3 * 1048576, "still uses " allocated)
        Assert.Equal("", started.timer, "closed")
    }

    static Test_RunKeepsALineAfterProgressStates() {
        r := ProgramOutput.Run("powershell.exe -NoProfile -Command `"[Console]::Out.Write(('1%' + [char]13) * 12000 + 'FAIL' + [char]10 + 'done')`"", "Hide")
        Assert.Equal("FAIL`ndone", r.output)
        Assert.True(r.cut)
    }

    static Test_InWorkingDir() {
        system := A_WinDir "\System32"
        Assert.Equal('"' system '\.\cmd.exe" /c x', ProgramOutput.InWorkingDir(".\cmd.exe /c x", system))
        Assert.Equal('"' system '\cmd.exe" /c x', ProgramOutput.InWorkingDir('"cmd" /c x', system "\"))
        Assert.Equal("", ProgramOutput.InWorkingDir("cmd.exe", ""))
        Assert.Equal("", ProgramOutput.InWorkingDir(system "\cmd.exe", system))
        Assert.Equal("", ProgramOutput.InWorkingDir("*RunAs cmd.exe", system))
        Assert.Equal("", ProgramOutput.InWorkingDir("no-such-program", system))
        r := ProgramOutput.Run(".\cmd.exe /c echo hi", "Hide", system)
        Assert.True(r.captured)
        Assert.Equal("hi", r.output)
    }

    ; Prints "first", then "second" about two seconds later.
    static SlowCommand := A_ComSpec ' /c "echo first& ping -n 3 127.0.0.1 >nul& echo second"'

    static Test_RunReportsOutputWhileTheProgramRuns() {
        seen := []
        r := ProgramOutput.Run(ProgramOutput_Tests.SlowCommand, "Hide", , (so) => seen.Push(so.output "|" so.ended))
        Assert.Equal("first`nsecond", r.output)
        Assert.True(seen.Length >= 1, "output is reported before the program ends")
        Assert.Contains(seen[seen.Length = 1 ? 1 : seen[1] = "|0" ? 2 : 1], "first|0")
    }

    ; A newer thread that waits holds up Run, not the reports.
    static Test_RunReportsWhileANewerThreadHoldsItUp() {
        seen := []
        SetTimer(() => Sleep(4000), -300)
        r := ProgramOutput.Run(ProgramOutput_Tests.SlowCommand, "Hide", , (so) => seen.Push(so.output "|" so.ended))
        Assert.Equal("first`nsecond", r.output)
        Assert.Equal("first`nsecond|1", seen[seen.Length])
    }

    static Test_RunWaitActionOffersCapture() {
        AppsModule.Register(Config.FromText("{}"))
        info := ActionRegistry.Get("run.wait")
        r := info.capture.Call("", "%ComSpec% /c cd", "Hide", "%WINDIR%")
        for item in ActionRegistry.List() {
            if (item.module = AppsModule.Name)
                ActionRegistry.Unregister(item.id)
        }
        Assert.Equal(StrLower(A_WinDir), StrLower(r.output))
    }

    static Test_RunReportsAProgramThatIsMissing() {
        Assert.Throws(() => ProgramOutput.Run("hotkit-no-such-program.exe", "Hide"), "launch")
    }
}

TestRunner.Add(ProgramOutput_Tests)
