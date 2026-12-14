#Requires AutoHotkey v2.0

#Include %A_LineFile%\..\..\Lib\JSON.ahk

; Resolves where user-owned files live. Everything personal (config, plugins,
; private libraries) sits in one directory outside the repository.
;
; Resolution order for the config directory:
;   1. Paths.Override (set from the --config-dir command-line flag)
;   2. %HOTKIT_CONFIG_DIR%
;   3. %XDG_CONFIG_HOME%\hotkit
;   4. %USERPROFILE%\.config\hotkit
class Paths {
    static AppName := "hotkit"
    static Override := ""

    static ConfigDir() {
        if (Paths.Override != "")
            return Paths.Normalize(Paths.Override)
        envDir := EnvGet("HOTKIT_CONFIG_DIR")
        if (envDir != "")
            return Paths.Normalize(envDir)
        xdg := EnvGet("XDG_CONFIG_HOME")
        if (xdg != "")
            return Paths.Normalize(xdg "\" Paths.AppName)
        return Paths.Normalize(EnvGet("USERPROFILE") "\.config\" Paths.AppName)
    }

    ; True when `title` is the main window title of an AutoHotkey process
    ; running `scriptPath` ("<path> - AutoHotkey v2.x"), ignoring case.
    static IsInstanceTitle(title, scriptPath) {
        prefix := scriptPath " - AutoHotkey"
        return scriptPath != "" && SubStr(title, 1, StrLen(prefix)) = prefix
    }

    static ConfigFile() => Paths.ConfigDir() "\config.json"
    static PluginDir() => Paths.ConfigDir() "\plugins"

    ; Status log. Machine-local (%LOCALAPPDATA%\hotkit) so a config directory
    ; shared between machines (e.g. a synced folder) never has two writers.
    ; With --config-dir (tests, one-off checks) it stays next to that config.
    static LogFile() {
        appData := EnvGet("LOCALAPPDATA")
        if (Paths.Override != "" || appData = "")
            return Paths.ConfigDir() "\hotkit.log"
        return Paths.Normalize(appData "\" Paths.AppName "\hotkit.log")
    }

    ; Machine-local runtime state (e.g. the active layer), kept beside the log
    ; for the same reason.
    static StateFile() {
        SplitPath(Paths.LogFile(), , &dir)
        return dir "\state.json"
    }

    ; Machine-local schedule run history and paused schedules.
    static SchedulesFile() {
        SplitPath(Paths.LogFile(), , &dir)
        return dir "\schedules.json"
    }

    ; Repository root (parent of src\).
    static RepoRoot() => Paths.Normalize(A_LineFile "\..\..\..")
    static ExampleConfig() => Paths.RepoRoot() "\config\config.example.json"
    static Schema() => Paths.RepoRoot() "\config\config.schema.json"
    static LayoutsSchema() => Paths.RepoRoot() "\config\layouts.schema.json"

    ; Whether a file is a copy of a hotkit schema (any version): its top-level
    ; title, not a nested one in a schema that embeds it.
    static IsHotkitSchema(path, title := "hotkit configuration") {
        try {
            schema := JSON.Parse(FileRead(path, "UTF-8"))
            return schema is Map && schema.Has("title") && schema["title"] = title
        }
        return false
    }

    ; Copies source over target only when target is missing or differs.
    ; Returns whether it wrote.
    static SyncCopy(source, target) {
        wanted := FileRead(source, "UTF-8")
        if (FileExist(target) && FileRead(target, "UTF-8") == wanted)
            return false
        FileCopy(source, target, true)
        return true
    }
    ; Git-ignored directory for machine-local generated files.
    static LocalDir() => Paths.RepoRoot() "\local"
    static PluginStub() => Paths.LocalDir() "\plugins.generated.ahk"

    ; Expands %VAR% references and resolves "." / ".." segments.
    static Expand(path) {
        out := path
        pos := 1
        while (RegExMatch(out, "%([A-Za-z_][A-Za-z0-9_()]*)%", &m, pos)) {
            value := EnvGet(m[1])
            out := SubStr(out, 1, m.Pos - 1) value SubStr(out, m.Pos + m.Len)
            pos := m.Pos + StrLen(value)
        }
        if (SubStr(out, 1, 2) = "~\" || SubStr(out, 1, 2) = "~/" || out = "~")
            out := EnvGet("USERPROFILE") SubStr(out, 2)
        return out
    }

    ; Final path of an existing file or folder, with junctions, symlinks,
    ; subst drives, and 8.3 short names resolved; path unchanged on failure.
    static RealPath(path) {
        path := StrReplace(path, "/", "\")
        ; FILE_READ_ATTRIBUTES, share all, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS (folders)
        h := DllCall("CreateFileW", "Str", path, "UInt", 0x80, "UInt", 7, "Ptr", 0, "UInt", 3,
            "UInt", 0x02000000, "Ptr", 0, "Ptr")
        if (h = -1 || h = 0)
            return path
        buf := Buffer(65536, 0)
        n := DllCall("GetFinalPathNameByHandleW", "Ptr", h, "Ptr", buf, "UInt", 32767, "UInt", 0, "UInt")
        DllCall("CloseHandle", "Ptr", h)
        if (n = 0 || n >= 32767)
            return path
        out := StrGet(buf, n, "UTF-16")
        if (SubStr(out, 1, 8) = "\\?\UNC\")
            return "\\" SubStr(out, 9)
        if (SubStr(out, 1, 4) = "\\?\")
            return SubStr(out, 5)
        return out
    }

    static Normalize(path) {
        path := StrReplace(Paths.Expand(path), "/", "\")
        isUnc := SubStr(path, 1, 2) = "\\"
        parts := []
        for part in StrSplit(path, "\") {
            if (part = "" || part = ".")
                continue
            if (part = "..") {
                if (parts.Length && parts[parts.Length] != "..")
                    parts.Pop()
                else
                    parts.Push(part)
                continue
            }
            parts.Push(part)
        }
        out := ""
        for i, part in parts
            out .= (i = 1 ? "" : "\") part
        return (isUnc ? "\\" : "") out
    }
}
