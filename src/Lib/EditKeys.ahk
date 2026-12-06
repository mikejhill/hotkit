#Requires AutoHotkey v2.0

; Ctrl+Backspace deletes the word before the caret in Hotkit's own text
; boxes. A plain Windows edit control types it as a box character (DEL,
; 0x7F) instead. Install() once; it covers every Edit control of the script.
class EditKeys {
    static Installed := false

    static Install() {
        if EditKeys.Installed
            return
        EditKeys.Installed := true
        OnMessage(0x0102, ObjBindMethod(EditKeys, "_OnChar")) ; WM_CHAR
    }

    ; Pure: where Ctrl+Backspace starts deleting, for a caret at pos (0-based,
    ; characters before it). Like Windows text boxes: spaces before the caret,
    ; then one run of word characters, or one run of other symbols.
    static WordStart(text, pos) {
        i := Min(pos, StrLen(text))
        while (i > 0 && EditKeys._Kind(SubStr(text, i, 1)) = 0)
            i--
        if (i = 0)
            return 0
        kind := EditKeys._Kind(SubStr(text, i, 1))
        while (i > 0 && EditKeys._Kind(SubStr(text, i, 1)) = kind)
            i--
        return i
    }

    ; 0 space, 1 word character, 2 anything else.
    ; Letters, marks, and digits of any script count as word characters.
    static _Kind(ch) => RegExMatch(ch, "^\s$") ? 0 : RegExMatch(ch, "^[\p{L}\p{M}\p{N}_]$") ? 1 : 2

    ; mutate: off (edits a live text box)
    static _OnChar(wParam, lParam, msg, hwnd) {
        if (wParam != 0x7F)
            return
        try {
            if (WinGetClass("ahk_id " hwnd) != "Edit")
                return
        } catch {
            return
        }
        start := 0, end := 0
        DllCall("SendMessage", "ptr", hwnd, "uint", 0xB0, "uint*", &start, "uint*", &end) ; EM_GETSEL
        if (start = end) {
            text := ControlGetText(hwnd)
            start := EditKeys.WordStart(text, end)
            DllCall("SendMessage", "ptr", hwnd, "uint", 0xB1, "ptr", start, "ptr", end) ; EM_SETSEL
        }
        DllCall("SendMessage", "ptr", hwnd, "uint", 0xC2, "ptr", true, "str", "") ; EM_REPLACESEL, undoable
        return 0
    }
    ; mutate: on
}
