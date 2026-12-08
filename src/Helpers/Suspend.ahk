#Requires AutoHotkey v2.0
#SingleInstance Off
#NoTrayIcon
#Warn All, OutputDebug

; Puts the PC to sleep (S1-S3) for power.sleep. SetSuspendState blocks its
; thread until the PC resumes, so hotkit runs it here with RunWait, which keeps
; hotkit's message loop free to run its own "sleep" schedules before Windows
; suspends.
;
; Usage: AutoHotkey64.exe Suspend.ahk
; Exit code: 0 once the PC has slept and resumed, otherwise the Windows error
; code from SetSuspendState (1 if it gave none, 2 on a script error).
; HOTKIT_SUSPEND_DRY_RUN=1 exits 0 without sleeping (tests).

OnError((*) => ExitApp(2))

if (EnvGet("HOTKIT_SUSPEND_DRY_RUN") = "1")
    ExitApp(0)
if DllCall("PowrProf\SetSuspendState", "UChar", 0, "UChar", 0, "UChar", 0, "UChar")
    ExitApp(0)
err := A_LastError
ExitApp(err ? err : 1)
