#Requires AutoHotkey v2.0
#SingleInstance Force

; ── Global hotkey: Alt + Q ──────────────────────────────────────────
!q:: {
    ; 1) Start beep  (750 Hz, 200 ms)
    SoundBeep(750, 200)

    ; 2) Run dictation.py synchronously and wait for it to finish
    scriptDir := A_ScriptDir
    RunWait('pythonw "' scriptDir '\dictation.py"', scriptDir, "Hide")

    ; 3) Success beep (1000 Hz, 150 ms)
    SoundBeep(1000, 150)

    ; 4) Paste clipboard into the focused application
    Sleep(100)          ; tiny delay so the target app is ready
    Send("^v")
}
