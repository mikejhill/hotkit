#Requires AutoHotkey v2.0

; Runs a command line, waits for it, and keeps the end of what it printed.
;
;   r := ProgramOutput.Run("tool.exe sync", "Hide")
;   r.exitCode, r.output, r.captured, r.cut
;
; Output goes to a temporary file rather than a pipe, so a background process
; the program leaves running neither holds up the wait nor loses its output
; handle. Windows deletes the file when the last handle closes, even if Hotkit
; is stopped meanwhile.
class ProgramOutput {
    ; The most output kept, in characters and lines (the end of it).
    static MaxChars := 8000
    static MaxLines := 100
    ; The temporary file's start is kept to recognize its encoding, and its
    ; end for the log. What is between is freed whenever it reaches TrimBytes,
    ; so a program that prints without end can't fill the disk.
    static HeadBytes := 65536
    static TrimBytes := 16 * 1048576
    static _count := 0

    ; Like RunWait, plus the program's output (stdout and stderr together).
    ; What can't be started directly (a document, a "*RunAs" command, a
    ; program that needs elevation) is run by RunWait, with captured false.
    static Run(command, options := "", workingDir := "") {
        started := ProgramOutput._Start(command, ProgramOutput.ShowMode(options), workingDir)
        if !IsObject(started)
            return { exitCode: RunWait(command, workingDir, options), output: "", captured: false, cut: false }
        ; Sleep keeps hotkeys and timers going, as RunWait does.
        while (DllCall("WaitForSingleObject", "ptr", started.process, "uint", 0, "uint") = 0x102) {
            ProgramOutput._Trim(started)
            Sleep(20)
        }
        code := 0
        DllCall("GetExitCodeProcess", "ptr", started.process, "int*", &code)
        DllCall("CloseHandle", "ptr", started.process)
        ; A character takes at most 4 bytes, so this covers MaxChars.
        size := started.reader.Length
        length := Min(size, ProgramOutput.MaxChars * 4)
        ; Even offset: UTF-16 text stays aligned.
        start := size - length
        start += Mod(start, 2)
        started.reader.Pos := start
        data := Buffer(Max(length, 1), 0)
        length := started.reader.RawRead(data, length)
        head := Buffer(4096, 0)
        started.reader.Pos := 0
        utf16 := ProgramOutput.IsUtf16(head, started.reader.RawRead(head, head.Size))
        ProgramOutput._Release(started)
        text := ProgramOutput.Decode(data, length, utf16, start > 0)
        kept := ProgramOutput.Tail(ProgramOutput.Clean(text), start > 0)
        return { exitCode: code, output: kept.text, captured: true, cut: kept.cut }
    }

    ; Pure: the ShowWindow mode for RunWait's options (Hide, Min, Max).
    static ShowMode(options) {
        if RegExMatch(options, "i)\bHide\b")
            return 0
        if RegExMatch(options, "i)\bMax\b")
            return 3
        return RegExMatch(options, "i)\bMin\b") ? 7 : 1
    }

    ; Pure: bytes as text: UTF-16 when told so, UTF-8 when valid, otherwise
    ; the console's code page. With partial, the bytes start partway through
    ; the output, maybe inside a character.
    static Decode(data, length, utf16 := false, partial := false) {
        if (length < 1)
            return ""
        if (utf16)
            return LTrim(StrGet(data, length // 2, "UTF-16"), Chr(0xFEFF))
        skip := 0
        while (partial && skip < 3 && skip < length && (NumGet(data, skip, "UChar") & 0xC0) = 0x80)
            skip++
        if (length = skip)
            return ""
        ; MB_ERR_INVALID_CHARS: 0 when the bytes aren't UTF-8.
        if DllCall("MultiByteToWideChar", "uint", 65001, "uint", 8, "ptr", data.Ptr + skip, "int", length - skip, "ptr", 0, "int", 0)
            return LTrim(StrGet(data.Ptr + skip, length - skip, "UTF-8"), Chr(0xFEFF))
        return StrGet(data, length, "CP" DllCall("GetOEMCP", "uint"))
    }

    ; Pure: whether output that starts with these bytes is UTF-16: it has the
    ; UTF-16 mark, or zero bytes mostly where UTF-16 puts them for spaces,
    ; line ends, and Latin letters (wsl.exe prints it without a mark).
    static IsUtf16(data, length) {
        if (length >= 2 && NumGet(data, 0, "UShort") = 0xFEFF)
            return true
        high := 0, low := 0
        loop length // 2 {
            if !NumGet(data, A_Index * 2 - 2, "UChar")
                low++
            if !NumGet(data, A_Index * 2 - 1, "UChar")
                high++
        }
        return high > low
    }

    ; Pure: text as a terminal would leave it: no color codes or control
    ; characters, only the last state of a progress line, `n line ends, and
    ; no blank lines around it.
    static Clean(text) {
        esc := Chr(27)
        text := RegExReplace(text, esc "\][^\x07\x1B]*(\x07|" esc "\\)?") ; window titles and links
        text := RegExReplace(text, esc "(\[[0-?]*[ -/]*[@-~]|[@-Z\\^_])") ; colors and cursor moves
        text := RegExReplace(text, "(?<!\r)\r++\n", "`n")
        text := RegExReplace(text, "m`n)^[^\n]*\r(?=[^\r\n])")
        text := RegExReplace(text, "[\x00-\x08\x0B-\x1F\x7F]")
        text := RegExReplace(text, "m`n)(?<![ \t])[ \t]++$")
        return Trim(text, "`n")
    }

    ; Pure: the end of text within MaxLines and MaxChars, starting at a line
    ; start when there is one; cut says whether anything was left out (or
    ; already had been).
    static Tail(text, cut := false) {
        if (StrLen(text) > ProgramOutput.MaxChars) {
            ; The line break before the kept part, if there is one, means its
            ; first line is whole.
            partial := SubStr(text, -ProgramOutput.MaxChars - 1, 1) != "`n"
            cut := true
            text := SubStr(text, -ProgramOutput.MaxChars)
        } else {
            partial := cut
        }
        if (partial && (pos := InStr(text, "`n")))
            text := SubStr(text, pos + 1)
        lines := StrSplit(text, "`n")
        if (lines.Length > ProgramOutput.MaxLines) {
            cut := true
            text := ""
            loop ProgramOutput.MaxLines
                text .= (A_Index = 1 ? "" : "`n") lines[lines.Length - ProgramOutput.MaxLines + A_Index]
        }
        return { text: text, cut: cut }
    }

    ; Starts the command with its output going to a temporary file. Returns
    ; { process, reader, freed }, or "" when Windows can't start it directly.
    ; mutate: off (Win32 process creation)
    static _Start(command, showMode, workingDir) {
        path := A_Temp "\hotkit-output-" ProcessExist() "-" A_TickCount "-" (++ProgramOutput._count) ".txt"
        ; SECURITY_ATTRIBUTES with bInheritHandle.
        sa := Buffer(A_PtrSize * 3, 0)
        NumPut("uint", sa.Size, sa, 0)
        NumPut("int", 1, sa, A_PtrSize * 2)
        ; Read and write, shared for everything, CREATE_ALWAYS, TEMPORARY | DELETE_ON_CLOSE.
        out := DllCall("CreateFileW", "wstr", path, "uint", 0xC0000000, "uint", 7, "ptr", sa, "uint", 2,
            "uint", 0x04000100, "ptr", 0, "ptr")
        if (out = -1)
            return ""
        started := ""
        try {
            reader := FileOpen(path, "rw")
            ; Sparse, so _Trim can give disk space back (FSCTL_SET_SPARSE).
            DllCall("DeviceIoControl", "ptr", reader.Handle, "uint", 0x900C4, "ptr", 0, "uint", 0, "ptr", 0, "uint", 0, "uint*", 0, "ptr", 0)
            si := Buffer(A_PtrSize = 8 ? 104 : 68, 0)
            NumPut("uint", si.Size, si, 0)
            flags := A_PtrSize = 8 ? 60 : 44
            handles := A_PtrSize = 8 ? 80 : 56
            NumPut("uint", 0x101, si, flags) ; STARTF_USESHOWWINDOW | STARTF_USESTDHANDLES
            NumPut("ushort", showMode, si, flags + 4)
            ; No stdin handle: a console program gets its console's.
            NumPut("ptr", out, si, handles + A_PtrSize)
            NumPut("ptr", out, si, handles + A_PtrSize * 2)
            pi := Buffer(A_PtrSize * 2 + 8, 0)
            line := Buffer(StrPut(command, "UTF-16"), 0) ; CreateProcessW may write to it
            StrPut(command, line, "UTF-16")
            if DllCall("CreateProcessW", "ptr", 0, "ptr", line, "ptr", 0, "ptr", 0, "int", true, "uint", 0, "ptr", 0,
                "ptr", workingDir = "" ? 0 : StrPtr(workingDir), "ptr", si, "ptr", pi) {
                DllCall("CloseHandle", "ptr", NumGet(pi, A_PtrSize, "ptr"))
                started := { process: NumGet(pi, 0, "ptr"), reader: reader, freed: ProgramOutput.HeadBytes }
            }
        }
        DllCall("CloseHandle", "ptr", out)
        return started
    }

    ; Frees the disk space of output that won't be kept.
    static _Trim(started) {
        size := started.reader.Length
        if (size - started.freed < ProgramOutput.TrimBytes)
            return
        end := size - 1048576
        range := Buffer(16)
        NumPut("int64", started.freed, "int64", end, range)
        ; FSCTL_SET_ZERO_DATA
        DllCall("DeviceIoControl", "ptr", started.reader.Handle, "uint", 0x980C8, "ptr", range, "uint", 16, "ptr", 0, "uint", 0, "uint*", 0, "ptr", 0)
        started.freed := end
    }

    ; Closes the file, or keeps trimming it while a background process the
    ; program left behind still has it (then it isn't marked for deletion yet).
    static _Release(started) {
        info := Buffer(24, 0) ; FILE_STANDARD_INFO; DeletePending is at 20
        if (!DllCall("GetFileInformationByHandleEx", "ptr", started.reader.Handle, "int", 1, "ptr", info, "uint", info.Size)
            || NumGet(info, 20, "UChar"))
            return started.reader.Close()
        ProgramOutput._Trim(started)
        SetTimer(() => ProgramOutput._Release(started), -1000)
    }
    ; mutate: on
}
