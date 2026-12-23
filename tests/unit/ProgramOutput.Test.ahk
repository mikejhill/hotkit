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
        Assert.Equal("whole", ProgramOutput.Tail("rest of a line`nwhole", true).text, "already cut")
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

    static Test_RunFreesOutputItWontKeep() {
        saved := ProgramOutput.TrimBytes
        ProgramOutput.TrimBytes := 1048576
        try {
            r := ProgramOutput.Run("powershell.exe -NoProfile -Command `"$s = 'y' * 1000000; 1..8 | % { $s; Start-Sleep -Milliseconds 60 }; 'end'`"", "Hide")
        } finally {
            ProgramOutput.TrimBytes := saved
        }
        Assert.True(r.cut)
        Assert.Equal("end", r.output)
    }

    static Test_RunWaitActionOffersCapture() {
        AppsModule.Register(Config.FromText("{}"))
        info := ActionRegistry.Get("run.wait")
        r := info.capture.Call("%ComSpec% /c cd", "Hide", "%WINDIR%")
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
