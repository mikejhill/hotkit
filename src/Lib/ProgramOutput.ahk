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
    static _count := 0

    ; Like RunWait, plus the program's output (stdout and stderr together).
    ; What can't be started directly (a document, a "*RunAs" command, a
    ; program that needs elevation) is run by RunWait, with captured false.
    static Run(command, options := "", workingDir := "") {
        started := ProgramOutput._Start(command, ProgramOutput.ShowMode(options), workingDir)
        if !IsObject(started)
            return { exitCode: RunWait(command, workingDir, options), output: "", captured: false, cut: false }
        ; Sleep keeps hotkeys and timers going, as RunWait does.
        while (DllCall("WaitForSingleObject", "ptr", started.process, "uint", 0, "uint") = 0x102)
            Sleep(20)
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
        started.reader.Close()
        kept := ProgramOutput.Tail(ProgramOutput.Clean(ProgramOutput.Decode(data, length)), start > 0)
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

    ; Pure: bytes as text. UTF-16 and UTF-8 are recognized; anything else is
    ; read in the console's code page.
    static Decode(data, length) {
        if (length < 1)
            return ""
        first := NumGet(data, 0, "UChar")
        second := length > 1 ? NumGet(data, 1, "UChar") : 1
        if (first = 0xFF && second = 0xFE)
            return StrGet(data.Ptr + 2, (length - 2) // 2, "UTF-16")
        if (first != 0 && second = 0) ; UTF-16 without a mark, as wsl.exe prints
            return StrGet(data, length // 2, "UTF-16")
        ; The end of a longer output can start inside a character.
        skip := 0
        while (skip < 3 && skip < length && (NumGet(data, skip, "UChar") & 0xC0) = 0x80)
            skip++
        if (length - skip >= 3 && NumGet(data, skip, "UChar") = 0xEF && NumGet(data, skip + 1, "UChar") = 0xBB
            && NumGet(data, skip + 2, "UChar") = 0xBF)
            skip += 3
        if (length = skip)
            return ""
        ; MB_ERR_INVALID_CHARS: 0 when the bytes aren't UTF-8.
        if DllCall("MultiByteToWideChar", "uint", 65001, "uint", 8, "ptr", data.Ptr + skip, "int", length - skip, "ptr", 0, "int", 0)
            return StrGet(data.Ptr + skip, length - skip, "UTF-8")
        return StrGet(data, length, "CP" DllCall("GetOEMCP", "uint"))
    }

    ; Pure: text as a terminal would leave it: no color codes or control
    ; characters, only the last state of a progress line, `n line ends, and
    ; no blank lines around it.
    static Clean(text) {
        esc := Chr(27)
        text := RegExReplace(text, esc "\][^\x07\x1B]*(\x07|" esc "\\)?") ; window titles and links
        text := RegExReplace(text, esc "(\[[0-?]*[ -/]*[@-~]|[@-Z\\^_])") ; colors and cursor moves
        text := RegExReplace(text, "\r+\n", "`n")
        text := RegExReplace(text, "m)^[^\n]*\r(?=[^\r\n])")
        text := RegExReplace(text, "[\x00-\x08\x0B-\x1F\x7F]")
        text := RegExReplace(text, "m)[ \t]+$")
        return Trim(text, "`n")
    }

    ; Pure: the end of text within MaxLines and MaxChars, starting at a line
    ; start when there is one; cut says whether anything was left out (or
    ; already had been).
    static Tail(text, cut := false) {
        if (StrLen(text) > ProgramOutput.MaxChars) {
            cut := true
            text := SubStr(text, -ProgramOutput.MaxChars)
        }
        if (cut && (pos := InStr(text, "`n")))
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
    ; { process, reader }, or "" when Windows can't start it directly.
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
            reader := FileOpen(path, "r")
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
                started := { process: NumGet(pi, 0, "ptr"), reader: reader }
            }
        }
        DllCall("CloseHandle", "ptr", out)
        return started
    }
    ; mutate: on
}
