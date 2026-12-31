#Requires AutoHotkey v2.0
#SingleInstance Off
#Warn All, StdOut
#NoTrayIcon

; Report errors raised before TestRunner.Run (such as in a class's static
; initializers) on stdout instead of in a dialog.
OnError((err, *) => (FileAppend("Bail out! " err.Message " (" err.File ":" err.Line ")`n", "*"), ExitApp(2)))

; Unit test entry point. Usage: AutoHotkey64.exe /ErrorStdOut tests\unit\RunUnit.ahk [--filter=Name]
; Every *.Test.ahk in this folder must be included below (enforced by tools/lint.py).

#Include %A_ScriptDir%\..\lib\TestRunner.ahk
#Include %A_ScriptDir%\..\..\src\Lib\Debugger.ahk
#Include %A_ScriptDir%\..\..\src\Lib\Toast.ahk
#Include %A_ScriptDir%\..\..\src\Lib\JSON.ahk
#Include %A_ScriptDir%\..\..\src\Lib\ProgramOutput.ahk
#Include %A_ScriptDir%\..\..\src\Lib\HotkeyText.ahk
#Include %A_ScriptDir%\..\..\src\Lib\AppUtil.ahk
#Include %A_ScriptDir%\..\..\src\Lib\Cron.ahk
#Include %A_ScriptDir%\..\..\src\Lib\EditKeys.ahk
#Include %A_ScriptDir%\..\..\src\Core\Paths.ahk
#Include %A_ScriptDir%\..\..\src\Core\StatusLog.ahk
#Include %A_ScriptDir%\..\..\src\Core\Config.ahk
#Include %A_ScriptDir%\..\..\src\Core\ActionRegistry.ahk
#Include %A_ScriptDir%\..\..\src\Core\Bindings.ahk
#Include %A_ScriptDir%\..\..\src\Core\Schedules.ahk
#Include %A_ScriptDir%\..\..\src\Core\Plugins.ahk
#Include %A_ScriptDir%\..\..\src\Core\Tray.ahk
#Include %A_ScriptDir%\..\..\src\Core\Updates.ahk
#Include %A_ScriptDir%\..\..\src\Ui\ShortcutOsd.ahk
#Include %A_ScriptDir%\..\..\src\Ui\ScheduleManager.ahk
#Include %A_ScriptDir%\..\..\src\Ui\UpdateWindow.ahk
#Include %A_ScriptDir%\..\..\src\Modules\Apps.ahk
#Include %A_ScriptDir%\..\..\src\Modules\QuickWindows.ahk
#Include %A_ScriptDir%\..\..\src\Modules\Placement.ahk
#Include %A_ScriptDir%\..\..\src\Modules\Windows.ahk
#Include %A_ScriptDir%\..\..\src\Modules\Desktop.ahk
#Include %A_ScriptDir%\..\..\src\Modules\Display.ahk
#Include %A_ScriptDir%\..\..\src\Modules\Power.ahk
#Include %A_ScriptDir%\..\..\examples\plugins\BreakReminder\BreakSchedule.ahk
#Include %A_ScriptDir%\..\..\examples\plugins\QuickNote\NoteFormat.ahk
#Include %A_ScriptDir%\..\..\examples\plugins\Stopwatch\StopwatchClock.ahk

#Include %A_ScriptDir%\ActionRegistry.Test.ahk
#Include %A_ScriptDir%\Bindings.Test.ahk
#Include %A_ScriptDir%\Config.Test.ahk
#Include %A_ScriptDir%\Cron.Test.ahk
#Include %A_ScriptDir%\DisplayMath.Test.ahk
#Include %A_ScriptDir%\ExamplePlugins.Test.ahk
#Include %A_ScriptDir%\HotkeyText.Test.ahk
#Include %A_ScriptDir%\JSON.Test.ahk
#Include %A_ScriptDir%\Modules.Test.ahk
#Include %A_ScriptDir%\Paths.Test.ahk
#Include %A_ScriptDir%\Plugins.Test.ahk
#Include %A_ScriptDir%\Placement.Test.ahk
#Include %A_ScriptDir%\Power.Test.ahk
#Include %A_ScriptDir%\ProgramOutput.Test.ahk
#Include %A_ScriptDir%\ScheduleManager.Test.ahk
#Include %A_ScriptDir%\Schedules.Test.ahk
#Include %A_ScriptDir%\StatusLog.Test.ahk
#Include %A_ScriptDir%\Tray.Test.ahk
#Include %A_ScriptDir%\Updates.Test.ahk
#Include %A_ScriptDir%\WindowMatcher.Test.ahk
#Include %A_ScriptDir%\WindowPlacement.Test.ahk

TestRunner.Run()
