#Requires AutoHotkey v2.0
#SingleInstance Force
Persistent
SendMode("Input")
#ClipboardTimeout 150

; Ensure necessary directories exist
if !DirExist(A_ScriptDir "\data")
    DirCreate(A_ScriptDir "\data")

; ══════════════════════════════════════════════════════════════════
;  Configuration  (persisted in settings.ini next to this script)
; ══════════════════════════════════════════════════════════════════
global CfgFile        := A_ScriptDir "\settings.ini"
global Lang           := IniRead(CfgFile, "General", "Language",       "fa-IR")
global OfflineMode    := IniRead(CfgFile, "General", "OfflineMode",    "0")
global SmartMode      := IniRead(CfgFile, "General", "SmartMode",      "1")
global ShowHud        := IniRead(CfgFile, "General", "ShowHud",        "1")
global LockTarget     := IniRead(CfgFile, "General", "LockTarget",     "1")
global TerminalExes   := IniRead(CfgFile, "General", "TerminalExes",   "WindowsTerminal.exe,wezterm-gui.exe,alacritty.exe,mintty.exe,hyper.exe,tabby.exe")
global TimeoutSec     := IniRead(CfgFile, "General", "Timeout",        "8")
global IdleTimeoutSec := IniRead(CfgFile, "General", "IdleTimeout",    "0")
global PhraseLimit    := IniRead(CfgFile, "General", "PhraseLimit",    "30")
global VoiceFilter    := IniRead(CfgFile, "General", "VoiceFilter",    "0")
global PauseThreshold := IniRead(CfgFile, "General", "PauseThreshold", "1.5")
global EnergyLevel    := IniRead(CfgFile, "General", "EnergyLevel",    "200")
global BufferSec      := IniRead(CfgFile, "General", "Buffer",         "1.0")
global InsertMode     := IniRead(CfgFile, "General", "InsertMode",     "paste")  ; "paste" | "type"
global ExcludeChrome  := IniRead(CfgFile, "General", "ExcludeChrome",  "0")
global ExcludeEdge    := IniRead(CfgFile, "General", "ExcludeEdge",    "0")
global ExcludeFirefox := IniRead(CfgFile, "General", "ExcludeFirefox", "0")
global ExcludeBrave   := IniRead(CfgFile, "General", "ExcludeBrave",   "0")
global ExcludeOpera   := IniRead(CfgFile, "General", "ExcludeOpera",   "0")
global SettingsWin    := ""
global HoverActive    := false
global HoverLast      := ""

; ── Streaming state ──────────────────────────────────────────────
global StreamActive    := false
global StreamPID       := 0
global StreamLinesDone := 0
global StreamOutFile   := A_Temp "\vtt_stream_out.txt"
global StreamStopFile  := A_Temp "\vtt_stream_stop.txt"
global StreamStatusFile := A_Temp "\vtt_stream_status.txt"
global StreamIconState := ""
global StreamStartTime := 0

; ── Safe async clipboard restore state ───────────────────────────
global OrigClipBackup     := ""
global ClipRestorePending := false
global ClipRestoreRetries := 0
global ClipSeqExpected    := 0
global StreamStopping     := false
global StreamOneShot      := true
global StreamAutoStopped  := false
global StreamReady        := false
global StreamTargetHwnd   := 0
global RetryActive        := false

; ── Minimal non-focus-stealing HUD state ─────────────────────────
global HudWin           := ""
global HudDot           := ""
global HudText          := ""
global HudLastKey       := ""
global HudErrorShown    := false
global StreamLastStatus := ""

global LangNames := ["فارسی",    "English",  "عربی",    "Turkish",
                     "German",   "French",   "Spanish", "Russian",
                     "Japanese", "Chinese",  "Korean",  "Hindi"]
global LangCodes := ["fa-IR",    "en-US",    "ar-SA",   "tr-TR",
                     "de-DE",    "fr-FR",    "es-ES",   "ru-RU",
                     "ja-JP",    "zh-CN",    "ko-KR",   "hi-IN"]


; ══════════════════════════════════════════════════════════════════
;  Tray icon & menu
; ══════════════════════════════════════════════════════════════════
A_IconTip := "Voice-to-Text  (Alt+Q تک‌جمله‌ای | Alt+Shift+Q مداوم)"

iconPath := A_ScriptDir "\assets\icon-off.ico"
if FileExist(iconPath)
    TraySetIcon(iconPath)

A_TrayMenu.Delete()
A_TrayMenu.Add("تمیزکاری هوشمند (Smart)", ToggleSmartMode)
if (SmartMode = "1")
    A_TrayMenu.Check("تمیزکاری هوشمند (Smart)")
A_TrayMenu.Add("بازچسباندن آخرین متن", RepasteLast)
A_TrayMenu.Add("تلاش مجدد صوت ناموفق", RetryLastFailedAudio)
A_TrayMenu.Add("ویرایش واژگان کدنویسی (vocab.txt)", OpenVocabFile)
A_TrayMenu.Add()
A_TrayMenu.Add("تنظیمات (Settings)", OpenSettings)
A_TrayMenu.Add("تاریخچه (History)", ShowHistory)
A_TrayMenu.Add()
A_TrayMenu.Add("خروج (Exit)", (*) => ExitApp())
A_TrayMenu.Default := "تاریخچه (History)"
A_TrayMenu.ClickCount := 1        ; single left-click opens History

; Ensure the Python recorder never outlives this script (Exit / reload / crash),
; otherwise it keeps holding the microphone as an orphan process.
OnExit(ShutdownStream)

; A leftover recorder from a previous hard crash would still hold the mic.
; Only one AHK instance runs (#SingleInstance Force), so any existing
; recorder here is necessarily an orphan — clear it on startup.
KillOrphanRecorders()

; ══════════════════════════════════════════════════════════════════
;  Hotkeys:  Alt + Q (One-shot)  |  Alt + Shift + Q (Continuous)
; ══════════════════════════════════════════════════════════════════
#HotIf StreamActive || ShouldEnableHotkey()
!vk51:: {
    global StreamActive, RetryActive
    Send("{Blind}{vkE8}")   ; suppress Windows Alt-menu
    if RetryActive {
        ShowHudState("thinking", "در حال تلاش مجدد...")
        return
    }
    if StreamActive
        StopStreaming()
    else
        StartStreaming(true)
}

!+vk51:: {
    global StreamActive, RetryActive
    Send("{Blind}{vkE8}")   ; suppress Windows Alt-menu
    if RetryActive {
        ShowHudState("thinking", "در حال تلاش مجدد...")
        return
    }
    if StreamActive
        StopStreaming()
    else
        StartStreaming(false)
}
#HotIf


ToggleSmartMode(*) {
    global SmartMode, CfgFile, StreamActive
    SmartMode := (SmartMode = "1") ? "0" : "1"
    try IniWrite(SmartMode, CfgFile, "General", "SmartMode")
    if (SmartMode = "1") {
        A_TrayMenu.Check("تمیزکاری هوشمند (Smart)")
        if !StreamActive
            ShowHudState("idle", "حالت هوشمند فعال شد", 1800)
    } else {
        A_TrayMenu.Uncheck("تمیزکاری هوشمند (Smart)")
        if !StreamActive
            ShowHudState("idle", "حالت کلمه‌به‌کلمه فعال شد", 1800)
    }
}

OpenVocabFile(*) {
    vocabPath := A_ScriptDir "\vocab.txt"
    if !FileExist(vocabPath) {
        try FileAppend("# واژگان فنی و نام فایل‌های پروژه (در هر خط یک مورد)`n", vocabPath, "UTF-8-RAW")
    }
    try Run('notepad.exe "' vocabPath '"')
}

IsTaskbarFocused() {
    cls := ""
    try cls := WinGetClass("A")
    catch
        return true
    return (cls = "" || cls = "Shell_TrayWnd" || cls = "Shell_SecondaryTrayWnd" || cls = "NotifyIconOverflowWindow")
}

CopyOrPasteFromMenu(text, pastedMsg) {
    global ClipRestorePending, OrigClipBackup
    if IsTaskbarFocused() {
        SetTimer(RestoreClipboardSafe, 0)
        ClipRestorePending := false
        OrigClipBackup := ""
        try A_Clipboard := text
        ShowHudState("idle", "در کلیپ‌بورد کپی شد (Ctrl+V)", 2500)
    } else {
        PasteTextSafely(text)
        if pastedMsg
            ShowHudState("idle", pastedMsg, 2000)
    }
}

RepasteLast(*) {
    historyFile := A_ScriptDir "\data\history.txt"
    if !FileExist(historyFile) {
        ShowHudState("error", "تاریخچه‌ای برای چسباندن نیست", 2500)
        return
    }
    raw := ""
    try raw := Trim(FileRead(historyFile, "UTF-8"))
    catch {
        ShowHudState("error", "خطا در خواندن تاریخچه", 2500)
        return
    }
    lines := StrSplit(raw, "`n", "`r")
    if (lines.Length = 0 || !lines[1]) {
        ShowHudState("error", "تاریخچه‌ای برای چسباندن نیست", 2500)
        return
    }
    CopyOrPasteFromMenu(lines[1], "")
}

RetryLastFailedAudio(*) {
    global Lang, SmartMode, StreamActive, RetryActive
    if StreamActive || RetryActive {
        ShowHudState("error", "ابتدا عملیات فعلی را متوقف کنید", 2500)
        return
    }
    latestRef := A_ScriptDir "\data\failed\latest.txt"
    if !FileExist(latestRef) {
        ShowHudState("error", "صوت ناموفقی برای تلاش مجدد نیست", 2500)
        return
    }
    wavPath := ""
    try wavPath := Trim(FileRead(latestRef, "UTF-8"), " `t`r`n")
    catch {
        ShowHudState("error", "خطا در خواندن فایل صوت ناموفق", 2500)
        return
    }
    if (wavPath && !InStr(wavPath, "\") && !InStr(wavPath, "/"))
        wavPath := A_ScriptDir "\data\failed\" wavPath
    if !wavPath || !FileExist(wavPath) {
        ShowHudState("error", "فایل صوت ناموفق پیدا نشد", 2500)
        return
    }

    RetryActive := true
    try {
        retryOut := A_Temp "\vtt_retry_out.txt"
        try FileDelete(retryOut)
        ShowHudState("thinking", "در حال تلاش مجدد...")

        exitCode := 1
        try {
            exitCode := RunWait(
                'pythonw "' A_ScriptDir '\src\dictation_stream.py"'
                . ' --output "'     retryOut  '"'
                . ' --lang "'       Lang      '"'
                . ' --smart-mode '  SmartMode
                . ' --retry-wav "'  wavPath   '"',
                A_ScriptDir, "Hide")
        } catch {
            ShowHudState("error", "پایتون برای تلاش مجدد پیدا نشد", 3500)
            return
        }

        text := ""
        if FileExist(retryOut) {
            try text := Trim(FileRead(retryOut, "UTF-8"), " `t`r`n")
        }

        if (exitCode = 0 && text != "") {
            AppendHistory(text)
            CopyOrPasteFromMenu(text, "متن بازیابی و تایپ شد")
        } else {
            ShowHudState("error", "تلاش مجدد ناموفق بود", 3500)
        }
    } finally {
        RetryActive := false
    }
}

; ══════════════════════════════════════════════════════════════════
;  Minimal Non-Focus-Stealing Floating HUD Pill
; ══════════════════════════════════════════════════════════════════
EnsureHud() {
    global HudWin, HudDot, HudText
    if HudWin
        return

    ; WS_EX_NOACTIVATE (0x08000000) + WS_EX_TRANSPARENT (0x20):
    ; Click-through and guaranteed never to steal focus from IDEs or terminals.
    g := Gui("+AlwaysOnTop -Caption +ToolWindow +E0x08000000 +E0x20")
    g.MarginX := 0
    g.MarginY := 0
    g.BackColor := "1E242B"
    g.SetFont("s11 bold", "Segoe UI")
    HudDot := g.Add("Text", "x12 y7 w16 h20 Center c2DD4BF", "●")
    g.SetFont("s9 w600", "Segoe UI")
    HudText := g.Add("Text", "x30 y8 w194 h20 Right cF1F5F9", "در حال گوش دادن...")

    ; Realize DPI-scaled window dimensions once while hidden
    g.Show("Hide w236 h34")

    ; Windows 11 native rounded corners (DWMWA_WINDOW_CORNER_PREFERENCE = 33, DWMWCP_ROUND = 2)
    ; Gracefully ignored on Windows 10.
    try DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", g.Hwnd, "UInt", 33, "Int*", 2, "UInt", 4)
    try WinSetTransparent(235, g.Hwnd)

    HudWin := g
}

ShowHudState(state, label := "", autoHideMs := 0) {
    global ShowHud, HudWin, HudDot, HudText, HudLastKey, HudErrorShown
    if (ShowHud != "1")
        return

    SetTimer(HideHud, 0)
    EnsureHud()

    if (state = "active") {
        bg := "122921", dotCol := "22C55E", txt := label ? label : "در حال ضبط..."
    } else if (state = "thinking") {
        bg := "2B2212", dotCol := "F59E0B", txt := label ? label : "در حال پردازش..."
    } else if (state = "error") {
        bg := "2E1518", dotCol := "EF4444", txt := label ? label : "خطا در پردازش صدا"
        HudErrorShown := true
    } else {
        bg := "1E242B", dotCol := "2DD4BF", txt := label ? label : "در حال گوش دادن..."
    }

    key := state "|" txt
    if (key != HudLastKey) {
        HudWin.BackColor := bg
        HudDot.SetFont("c" dotCol)
        HudText.Text := txt
        HudLastKey := key
    }

    MonitorGetWorkArea(, &wLeft, &wTop, &wRight, &wBottom)
    actualW := Round(236 * A_ScreenDPI / 96)
    actualH := Round(34 * A_ScreenDPI / 96)
    try WinGetPos(, , &actualW, &actualH, HudWin.Hwnd)
    margin := Round(18 * A_ScreenDPI / 96)
    x := wRight - actualW - margin
    y := wBottom - actualH - margin
    HudWin.Show("NoActivate x" x " y" y)

    if (autoHideMs > 0)
        SetTimer(HideHud, -autoHideMs)
}

HideHud(*) {
    global HudWin, HudLastKey, HudErrorShown, StreamLastStatus
    SetTimer(HideHud, 0)
    HudLastKey := ""
    HudErrorShown := false
    StreamLastStatus := ""
    if HudWin {
        try HudWin.Hide()
    }
}

; ══════════════════════════════════════════════════════════════════
;  Safe Clipboard Paste (Async Sequence-Guarded Restore + Terminal Routing)
; ══════════════════════════════════════════════════════════════════
IsTerminalWindow() {
    global TerminalExes
    activeExe := ""
    try activeExe := StrLower(WinGetProcessName("A"))
    catch
        return false

    for item in StrSplit(TerminalExes, ",") {
        if (Trim(StrLower(item)) = activeExe && activeExe != "")
            return true
    }
    return false
}

PasteTextSafely(text) {
    global InsertMode, OrigClipBackup, ClipRestorePending, ClipRestoreRetries, ClipSeqExpected

    if !text
        return

    if (InsertMode = "type") {
        SendText(text " ")
        Sleep(20)
        return
    }

    ; Wait briefly if Alt is still physically held right after Alt+Q (before touching clipboard)
    KeyWait("Alt", "T0.2")

    ; Save the user's real clipboard ONLY once while a restore is pending,
    ; so back-to-back phrases never overwrite OrigClipBackup with dictated text.
    SetTimer(RestoreClipboardSafe, 0)
    if !ClipRestorePending {
        try {
            OrigClipBackup := ClipboardAll()
            ClipRestorePending := true
            ClipRestoreRetries := 0
        } catch {
            OrigClipBackup := ""
            ClipRestorePending := false
        }
    }

    clipSet := false
    loop 3 {
        try {
            A_Clipboard := text " "
            clipSet := true
            break
        } catch {
            Sleep(30)
        }
    }
    if !clipSet {
        if ClipRestorePending
            SetTimer(RestoreClipboardSafe, -150)
        return
    }

    ClipSeqExpected := DllCall("User32\GetClipboardSequenceNumber", "UInt")

    ; Virtual-key vk56 ('V') works identically on both EN and Persian (FA) layouts.
    if IsTerminalWindow()
        Send("^+{vk56}")   ; Ctrl+Shift+V for Windows Terminal / modern terminals
    else
        Send("^{vk56}")    ; Ctrl+V for VS Code / Cursor / JetBrains / GUI apps

    ; Async 280ms restore gives Electron/Chromium IDEs time to read >200-char text
    ; without blocking dictation or racing the paste.
    if ClipRestorePending
        SetTimer(RestoreClipboardSafe, -280)
}

RestoreClipboardSafe(*) {
    global OrigClipBackup, ClipRestorePending, ClipRestoreRetries, ClipSeqExpected
    if !ClipRestorePending
        return

    ; Only restore if the user did not copy something new in the meantime.
    curSeq := DllCall("User32\GetClipboardSequenceNumber", "UInt")
    if (curSeq = ClipSeqExpected) {
        try {
            A_Clipboard := OrigClipBackup
        } catch {
            if (ClipRestoreRetries < 3) {
                ClipRestoreRetries += 1
                SetTimer(RestoreClipboardSafe, -150)
                return
            }
        }
    }
    OrigClipBackup := ""
    ClipRestorePending := false
    ClipRestoreRetries := 0
}


PasteToLockedTarget(text, restoreFocus := false) {
    global LockTarget, StreamTargetHwnd
    if !text
        return

    if (LockTarget = "1" && StreamTargetHwnd && WinExist("ahk_id " StreamTargetHwnd)) {
        curHwnd := 0
        try curHwnd := WinExist("A")

        if (curHwnd != StreamTargetHwnd) {
            activated := 0
            try {
                if (WinGetMinMax("ahk_id " StreamTargetHwnd) = -1)
                    WinRestore("ahk_id " StreamTargetHwnd)
                WinActivate("ahk_id " StreamTargetHwnd)
                activated := WinWaitActive("ahk_id " StreamTargetHwnd, , 0.5)
            }
            if !activated {
                ; Windows blocked focus switch (e.g. elevated window active): never paste into wrong app.
                try A_Clipboard := text
                ShowHudState("idle", "در کلیپ‌بورد کپی شد (Ctrl+V)", 2500)
                return
            }
            Sleep(30)
            PasteTextSafely(text)
            if (restoreFocus && curHwnd && curHwnd != StreamTargetHwnd && WinExist("ahk_id " curHwnd)) {
                Sleep(140)
                try WinActivate("ahk_id " curHwnd)
            }
            return
        }
    }

    PasteTextSafely(text)
}

StartStreaming(oneShot := true) {
    global StreamActive, StreamPID, StreamLinesDone, StreamStartTime
    global StreamOutFile, StreamStopFile
    global StreamStatusFile, StreamIconState, HudErrorShown, StreamLastStatus, StreamStopping
    global StreamOneShot, StreamAutoStopped, StreamReady, StreamTargetHwnd, LockTarget
    global Lang, PauseThreshold, EnergyLevel, BufferSec
    global TimeoutSec, IdleTimeoutSec, PhraseLimit, VoiceFilter, OfflineMode, SmartMode

    ; Clean slate
    try FileDelete(StreamOutFile)
    try FileDelete(StreamStopFile)
    try FileDelete(StreamStatusFile)
    StreamLinesDone := 0
    StreamStartTime := A_TickCount
    HudErrorShown := false
    StreamLastStatus := ""
    StreamStopping := false
    StreamOneShot := oneShot
    StreamAutoStopped := false
    StreamReady := false
    StreamTargetHwnd := 0
    if (LockTarget = "1" && !IsTaskbarFocused()) {
        try StreamTargetHwnd := WinExist("A")
    }

    ; Launch Python streaming process
    try {
        Run(
            'pythonw "' A_ScriptDir '\src\dictation_stream.py"'
            . ' --output "'          StreamOutFile   '"'
            . ' --stop-flag "'       StreamStopFile  '"'
            . ' --status-flag "'     StreamStatusFile '"'
            . ' --lang "'            Lang            '"'
            . ' --pause-threshold '  PauseThreshold
            . ' --energy-threshold ' EnergyLevel
            . ' --buffer '           BufferSec
            . ' --timeout '          TimeoutSec
            . ' --idle-timeout '     IdleTimeoutSec
            . ' --phrase-limit '     PhraseLimit
            . ' --voice-filter '     VoiceFilter
            . ' --offline-mode '     OfflineMode
            . ' --smart-mode '       SmartMode
            . ' --one-shot '         (oneShot ? 1 : 0),
            A_ScriptDir, "Hide", &StreamPID)
    } catch Error {
        MsgBox("خطا: پایتون (pythonw) در سیستم شما پیدا نشد.`nلطفاً مطمئن شوید که پایتون نصب است و تیک 'Add to PATH' را در هنگام نصب زده‌اید.", "خطای پیش‌نیاز", "IconX")
        return
    }

    StreamActive := true
    A_IconTip := oneShot
        ? "در حال ضبط تک‌جمله‌ای...  (Alt+Q برای لغو)"
        : "در حال ضبط مداوم...  (Alt+Q برای توقف)"
    StreamIconState := "idle"
    iconIdlePath := A_ScriptDir "\assets\icon-idle.ico"
    if FileExist(iconIdlePath)
        TraySetIcon(iconIdlePath, , true)
    ShowHudState("thinking", "در حال آماده‌سازی میکروفون...")

    SetTimer(StreamPoll, 120)
    SetTimer(StreamIconPoll, 80)
}

StopStreaming(autoStop := false) {
    global StreamStopFile, StreamIconState, StreamStopping, StreamAutoStopped

    ; Signal Python to stop capturing audio and start shutting down.
    ; Python will process the remaining queue (up to 15s) and then exit natively.
    try FileAppend("stop", StreamStopFile)

    StreamStopping := true
    StreamIconState := "idle"
    iconIdlePath := A_ScriptDir "\assets\icon-idle.ico"
    if FileExist(iconIdlePath)
        TraySetIcon(iconIdlePath, , true)

    if autoStop {
        StreamAutoStopped := true
        A_IconTip := "Voice-to-Text  (Alt+Q تک‌جمله‌ای | Alt+Shift+Q مداوم)"
        ShowHudState("idle", "متن درج شد ✓", 1200)
        SoundBeep(520, 90)
    } else {
        A_IconTip := "در حال پردازش جملات آخر..."
        ShowHudState("thinking", "در حال پردازش...")
        SoundBeep(1000, 150)
    }

    ; Do NOT set StreamActive = false or kill timers here.
    ; StreamPoll will detect when Python exits and cleanly turn everything off.
}

; ── Kill any stray recorder process from a previous crash ────────
KillOrphanRecorders() {
    try {
        query := "SELECT ProcessId, CommandLine FROM Win32_Process "
               . "WHERE Name='pythonw.exe' OR Name='python.exe'"
        for proc in ComObjGet("winmgmts:").ExecQuery(query) {
            cmd := proc.CommandLine
            if (cmd && InStr(cmd, "dictation_stream.py") && InStr(cmd, A_ScriptDir))
                try ProcessClose(proc.ProcessId)
        }
    }
}

; ── Guarantee the Python recorder dies with this script ──────────
ShutdownStream(*) {
    global StreamPID, StreamStopFile, HudWin

    HideHud()
    if HudWin {
        try HudWin.Destroy()
        HudWin := ""
    }

    ; Ask Python to exit cleanly (releases the microphone)
    try FileAppend("stop", StreamStopFile)

    if (StreamPID && ProcessExist(StreamPID)) {
        loop 15 {                 ; up to ~1.5 s for a graceful exit
            if !ProcessExist(StreamPID) {
                StreamPID := 0
                return
            }
            Sleep(100)
        }
        if ProcessExist(StreamPID) {
            procName := ""
            try procName := StrLower(ProcessGetName(StreamPID))
            if (procName = "pythonw.exe" || procName = "python.exe")
                try ProcessClose(StreamPID)
        }
    }
    StreamPID := 0
}

; ── Tray icon & HUD reflect live speech / processing / error ─────
StreamIconPoll() {
    global StreamActive, StreamStatusFile, StreamIconState, StreamLastStatus, StreamStopping, StreamOneShot, StreamReady
    if !StreamActive || !FileExist(StreamStatusFile)
        return

    status := ""
    try status := Trim(FileRead(StreamStatusFile, "UTF-8"), " `t`r`n")
    catch
        return
    if (status = "")
        return

    if (status != StreamLastStatus) {
        StreamLastStatus := status
        if (SubStr(status, 1, 2) = "E:") {
            errMsg := SubStr(status, 3)
            ShowHudState("error", errMsg, 4000)
        } else if !StreamStopping {
            justReady := false
            if !StreamReady {
                StreamReady := true
                justReady := true
            }
            if (status = "1") {
                ShowHudState("active", StreamOneShot ? "در حال ضبط..." : "در حال ضبط (مداوم)...")
            } else if (status = "2") {
                ShowHudState("thinking", "در حال پردازش...")
            } else {
                ShowHudState("idle", StreamOneShot ? "در حال گوش دادن..." : "در حال گوش دادن (مداوم)...")
            }
            if justReady {
                if StreamOneShot {
                    SoundBeep(750, 160)
                } else {
                    SoundBeep(750, 95)
                    SoundBeep(960, 105)
                }
            }
        }
    }

    desired := (status = "1") ? "active" : "idle"
    if (desired = StreamIconState)
        return

    StreamIconState := desired
    iconFile := A_ScriptDir "\assets\icon-" desired ".ico"
    if FileExist(iconFile)
        TraySetIcon(iconFile, , true)
}

StreamPoll(force := false) {
    global StreamActive, StreamOutFile, StreamLinesDone, StreamPID, HudErrorShown, StreamStopping
    global StreamOneShot, StreamAutoStopped, StreamReady, StreamTargetHwnd, LockTarget

    if !StreamActive && !force
        return

    ; Python died naturally (finished queue) or unexpectedly?
    if !force && (!StreamPID || !ProcessExist(StreamPID)) {
        StreamPoll(true) ; Read any final text before shutting down
        StreamIconPoll() ; Capture any final E:<msg> written right before exit

        global StreamIconState, StreamStartTime
        quickCrash := (A_TickCount - StreamStartTime < 1500) && (StreamLinesDone = 0) && !StreamStopping

        oneShotDone := (StreamOneShot && StreamLinesDone > 0 && !StreamAutoStopped && !HudErrorShown)
        StreamActive := false
        StreamStopping := false
        StreamPID := 0
        SetTimer(StreamPoll, 0)
        SetTimer(StreamIconPoll, 0)

        A_IconTip := "Voice-to-Text  (Alt+Q تک‌جمله‌ای | Alt+Shift+Q مداوم)"
        StreamIconState := ""
        iconOffPath := A_ScriptDir "\assets\icon-off.ico"
        if FileExist(iconOffPath)
            TraySetIcon(iconOffPath, , true)

        if oneShotDone {
            ShowHudState("idle", "متن درج شد ✓", 1200)
            SoundBeep(520, 90)
        } else if !HudErrorShown && !StreamAutoStopped {
            HideHud()
        }
        StreamAutoStopped := false
        StreamReady := false
        StreamTargetHwnd := 0

        if quickCrash {
            MsgBox("خطا: برنامه فوراً بسته شد.`nممکن است میکروفون متصل نباشد، دسترسی آن در ویندوز بسته باشد، یا خطای داخلی در پایتون رخ داده باشد.", "خطای دسترسی میکروفون", "IconX")
        }

        return
    }

    ; Read output file
    content := ""
    try content := FileRead(StreamOutFile, "UTF-8")
    if !content
        return

    ; Split into lines
    lines := StrSplit(content, "`n", "`r")

    ; IMPORTANT: The last element is whatever follows the final `\n`.
    ; If it's empty, the file ended cleanly. If not, it's an incomplete line being written.
    ; In either case, we pop it to ONLY process fully completed lines, avoiding data loss.
    if (lines.Length > 0 && (!force || lines[lines.Length] = ""))
        lines.Pop()

    if lines.Length <= StreamLinesDone
        return

    ; Collect new phrases
    newLines := []
    loop lines.Length - StreamLinesDone
        newLines.Push(lines[StreamLinesDone + A_Index])
    StreamLinesDone := lines.Length

    ; Combine batch into one clean atomic paste first, then record history safely
    combined := ""
    for line in newLines {
        if !line
            continue
        combined := combined ? (combined " " line) : line
    }
    if combined
        PasteToLockedTarget(combined, !StreamOneShot)
    for line in newLines {
        if line
            AppendHistory(line)
    }
    if (!force && StreamOneShot && !StreamStopping && combined != "")
        StopStreaming(true)
}

; ══════════════════════════════════════════════════════════════════
;  Settings GUI
; ══════════════════════════════════════════════════════════════════
OpenSettings(*) {
    global SettingsWin, HoverActive, HoverLast, StreamActive, OfflineMode, SmartMode, ShowHud, LockTarget

    if StreamActive {
        MsgBox("لطفاً ابتدا ضبط صدا را متوقف کنید (با زدن کلید میانبر Alt+Q)، سپس وارد تنظیمات شوید.", "توجه", "Iconi")
        return
    }

    ; If already open, just bring it forward
    if SettingsWin {
        try {
            SettingsWin.Show()
            return
        }
    }

    g := Gui("+AlwaysOnTop", "Voice-to-Text — تنظیمات")
    g.SetFont("s10", "Segoe UI")
    SettingsWin := g

    ; ── Two compact tabs so Save is always visible on any screen/DPI ──
    tabs := g.Add("Tab3", "x12 y12 w416 h410", ["عمومی", "صدا و زمان‌بندی"])

    ; ══════════════════════════════════════════════════════════════
    ; Tab 1: عمومی
    ; ══════════════════════════════════════════════════════════════
    tabs.UseTab(1)
    yy := 52

    ; ── Section: Language & modes ──
    SectionHead(g, "زبان و حالت تشخیص گفتار", yy, 24, 392)
    yy += 26
    ddl := g.Add("DropDownList", "x24 y" yy " w226 vLangDDL", LangNames)
    for i, code in LangCodes {
        if (code = Lang) {
            ddl.Choose(i)
            break
        }
    }
    if (ddl.Value = 0)
        ddl.Choose(1)
    g.SetFont("s10 norm cDefault", "Segoe UI")
    OfflineChk := g.Add("Checkbox", "x260 y" (yy + 2) " w156 Right +E0x2000 vOfflineChk", "حالت آفلاین (فارسی)")
    OfflineChk.Value := (OfflineMode = "1") ? 1 : 0
    yy += 34
    SmartChk := g.Add("Checkbox", "x24 y" yy " w192 Right +E0x2000 vSmartChk", "تمیزکاری هوشمند (Smart)")
    SmartChk.Value := (SmartMode = "1") ? 1 : 0
    HudChk   := g.Add("Checkbox", "x224 y" yy " w192 Right +E0x2000 vHudChk", "نشانگر شناور گوشه صفحه")
    HudChk.Value := (ShowHud = "1") ? 1 : 0
    yy += 30
    VocabBtn := g.Add("Button", "x24 y" yy " w392 h26 +E0x2000 vVocabBtn", "ویرایش واژگان اختصاصی (vocab.txt)")
    VocabBtn.OnEvent("Click", OpenVocabFile)
    g.SetFont("s10 norm c222222", "Segoe UI")
    yy += 36
    SettingsDivider(g, yy, 24, 392)
    yy += 16

    ; ── Section: Text insertion method ──
    SectionHead(g, "روش درج متن", yy, 24, 392)
    yy += 26
    insDdl := g.Add("DropDownList", "x24 y" yy " w392 vInsertModeDDL", ["کپی/پیست (مطمئن‌تر)", "تایپ مستقیم (بدون درگیری کلیپ‌بورد)"])
    insDdl.Choose((InsertMode = "type") ? 2 : 1)
    yy += 30
    g.SetFont("s10 norm cDefault", "Segoe UI")
    LockTargetChk := g.Add("Checkbox", "x24 y" yy " w392 Right +E0x2000 vLockTargetChk", "درج متن در پنجرهٔ شروع (قفل مقصد)")
    LockTargetChk.Value := (LockTarget = "1") ? 1 : 0
    g.SetFont("s10 norm c222222", "Segoe UI")
    yy += 32
    SettingsDivider(g, yy, 24, 392)
    yy += 16

    ; ── Section: Browser exclusions ──
    SectionHead(g, "غیرفعال کردن Alt + Q در مرورگرها", yy, 24, 392)
    yy += 28
    g.SetFont("s10 norm cDefault", "Segoe UI")
    g.Add("CheckBox", "x24 y" yy " w70 vExcludeChromeChk", "Chrome").Value := (ExcludeChrome = "1") ? 1 : 0
    g.Add("CheckBox", "x+6 yp w58 vExcludeEdgeChk", "Edge").Value := (ExcludeEdge = "1") ? 1 : 0
    g.Add("CheckBox", "x+6 yp w70 vExcludeFirefoxChk", "Firefox").Value := (ExcludeFirefox = "1") ? 1 : 0
    g.Add("CheckBox", "x+6 yp w62 vExcludeBraveChk", "Brave").Value := (ExcludeBrave = "1") ? 1 : 0
    g.Add("CheckBox", "x+6 yp w62 vExcludeOperaChk", "Opera").Value := (ExcludeOpera = "1") ? 1 : 0

    ; ══════════════════════════════════════════════════════════════
    ; Tab 2: صدا و زمان‌بندی
    ; ══════════════════════════════════════════════════════════════
    tabs.UseTab(2)
    yy := 52

    ; ── Section: Auto-stop ──
    SectionHead(g, "خاموش شدن خودکار", yy, 24, 392)
    yy += 24
    SettingsRow(g, "TimeoutEdit", "TimeoutLbl", "توقف خودکار در سکوت اولیه (ثانیه)", TimeoutSec, yy, 24)
    yy += 30
    SettingsRow(g, "IdleTimeoutEdit", "IdleTimeoutLbl", "توقف خودکار در مکث طولانی (ثانیه)", IdleTimeoutSec, yy, 24)
    yy += 34
    SettingsDivider(g, yy, 24, 392)
    yy += 12

    ; ── Section: Phrase timing ──
    SectionHead(g, "زمان‌بندی جملات", yy, 24, 392)
    yy += 24
    SettingsRow(g, "PhraseEdit", "PhraseLbl", "حداکثر مدت یک جمله (ثانیه)", PhraseLimit, yy, 24)
    yy += 30
    SettingsRow(g, "PauseEdit", "PauseLbl", "مکث = پایان جمله (ثانیه)", PauseThreshold, yy, 24)
    yy += 34
    SettingsDivider(g, yy, 24, 392)
    yy += 12

    ; ── Section: Audio & mic ──
    SectionHead(g, "صدا و میکروفون", yy, 24, 392)
    yy += 24
    SettingsRow(g, "BufferEdit", "BufferLbl", "بافر صوتی (ثانیه)", BufferSec, yy, 24)
    yy += 30
    g.Add("Edit", "x24 y" yy " w90 Right vEnergyEdit", EnergyLevel)
    g.Add("Button", "x120 y" (yy - 1) " w56 h25 vTestBtn", "تست").OnEvent("Click", TestMic)
    g.Add("Text", "x184 y" (yy + 4) " w232 Right +E0x2000 vEnergyLbl", "حساسیت میکروفون")
    yy += 34
    SettingsDivider(g, yy, 24, 392)
    yy += 12

    ; ── Section: Voiceprint ──
    SectionHead(g, "فیلتر هوشمند صدا (Voiceprint)", yy, 24, 392)
    yy += 24
    TrainBtn := g.Add("Button", "x24 y" yy " w90 h24", "آموزش صدا")
    TrainBtn.OnEvent("Click", TrainVoiceProfile)
    TestVoiceBtn := g.Add("Button", "x120 y" yy " w90 h24", "تست فیلتر")
    TestVoiceBtn.OnEvent("Click", TestVoiceProfile)
    g.SetFont("s10 norm cDefault", "Segoe UI")
    VoiceFilterChk := g.Add("Checkbox", "x218 y" (yy + 2) " w198 Right +E0x2000 vVoiceFilterChk", "فقط صدای من را بشناس")
    VoiceFilterChk.Value := (VoiceFilter = "1") ? 1 : 0

    ; ══════════════════════════════════════════════════════════════
    ; Pinned Footer (always visible below tabs)
    ; ══════════════════════════════════════════════════════════════
    tabs.UseTab()
    g.SetFont("s8 italic c666666", "Segoe UI")
    g.Add("Text", "x12 y428 w416 Center +E0x2000", "تک‌جمله‌ای: Alt + Q   |   مداوم: Alt + Shift + Q")
    g.SetFont("s10 bold cDefault", "Segoe UI")
    g.Add("Button", "x12 y448 w416 h34 Default", "ذخیره").OnEvent("Click", SaveSettings)

    ; Start hover-tooltip timer
    HoverActive := true
    HoverLast   := ""
    SetTimer(HoverCheck, 120)

    g.OnEvent("Close", (*) => CloseSettings(g))
    g.OnEvent("Escape", (*) => CloseSettings(g))
    g.Show("w440 h496")
}

; ── Settings layout helpers ─────────────────────────────────────
SectionHead(g, text, y, x := 14, w := 392) {
    g.SetFont("s10 bold c127C71", "Segoe UI")
    g.Add("Text", "x" x " y" y " w" w " Right +E0x2000", text)
    g.SetFont("s10 norm c222222", "Segoe UI")
}

SettingsDivider(g, y, x := 14, w := 392) {
    g.Add("Text", "x" x " y" y " w" w " h1 +0x10")
}

SettingsRow(g, editName, lblName, labelText, value, y, x := 14) {
    g.Add("Edit", "x" x " y" y " w90 Right v" editName, value)
    g.Add("Text", "x" (x + 98) " y" (y + 4) " w294 Right +E0x2000 v" lblName, labelText)
}

CloseSettings(g) {
    global SettingsWin, HoverActive, HoverLast
    HoverActive := false
    HoverLast   := ""
    SetTimer(HoverCheck, 0)
    ToolTip()
    SettingsWin := ""
    g.Destroy()
}

; ── Hover tooltip pump ──────────────────────────────────────────
HoverCheck(*) {
    global SettingsWin, HoverActive, HoverLast
    if !HoverActive
        return

    MouseGetPos(, , &wHwnd, &cHwnd, 2)   ; flag 2 → cHwnd is the control's HWND

    try winObj := GuiFromHwnd(wHwnd)
    catch
        winObj := ""

    if (!winObj || winObj != SettingsWin) {
        if HoverLast != "" {
            ToolTip()
            HoverLast := ""
        }
        return
    }

    try ctrl := GuiCtrlFromHwnd(cHwnd)
    catch
        ctrl := ""

    name := ctrl ? ctrl.Name : ""

    if (name = HoverLast)
        return          ; tooltip already showing, nothing to do

    HoverLast := name

    tips := Map(
        "LangDDL",       "زبان گفتاری که می‌خواهید به متن تبدیل شود را انتخاب کنید.`nپشتیبانی از زبان‌های مختلف از جمله فارسی (fa-IR)، انگلیسی (en-US)، عربی و غیره.`nانتخاب زبان صحیح، دقت تشخیص را به شدت افزایش می‌دهد.",
        "SmartChk",      "تپق‌ها، مکث‌های اضافی و اصلاحات وسط جمله را در همان یک درخواست به Gemini تمیز می‌کند و اصطلاحات انگلیسی کدنویسی را دقیق نگه می‌دارد.",
        "HudChk",        "یک نوار خیلی کوچک و غیرمزاحم در گوشه پایین صفحه نشان می‌دهد که برنامه الان در حال شنیدن، ضبط، پردازش یا خطا است (بدون دزدیدن فوکوس پنجره کدنویسی).",
        "VocabBtn",      "فایل واژگان اختصاصی را باز می‌کند. فقط کلمات یا نام‌های خاصی که مدل اشتباه می‌نویسد را هر خط یک مورد اضافه کنید.",
        "LockTargetChk", "اگر پس از زدن میانبر با Alt+Tab به پنجرهٔ دیگری بروید، متن همچنان در همان پنجرهٔ شروع درج می‌شود.`n- در حالت تک‌جمله‌ای (Alt+Q): روی پنجرهٔ شروع می‌ماند.`n- در حالت مداوم (Alt+Shift+Q): سریع برمی‌گردد به صفحه‌ای که داشتید می‌دیدید.",
        "InsertModeDDL", "روش درج متنِ تشخیص‌داده‌شده در برنامهٔ فعال.`n`n- کپی/پیست: متن از طریق کلیپ‌بورد (Ctrl+V و در ترمینال Ctrl+Shift+V) چسبانده می‌شود و سپس کلیپ‌بورد قبلی شما به‌صورت امن برمی‌گردد.`n- تایپ مستقیم: متن کاراکتر‌به‌کاراکتر تایپ می‌شود و کلیپ‌بورد دست‌نخورده می‌ماند.",
        "TimeoutEdit",   "مخصوص لحظه روشن کردن:`nوقتی با میانبر Alt+Q میکروفون را روشن می‌کنید، اگر تا این مدت (به ثانیه) اصلاً حرفی نزنید میکروفون خاموش می‌شود تا منابع سیستم هدر نرود.`n(برای غیرفعال کردن عدد 0 را وارد کنید)`nپیشنهاد: 5 تا 8 ثانیه",
        "IdleTimeoutEdit", "مخصوص حین کار:`nوقتی در حال تایپ صوتیِ یک متن هستید، اگر برای فکر کردن بیش از این مدت (به ثانیه) کاملاً سکوت کنید، میکروفون خاموش می‌شود.`n(برای غیرفعال کردن عدد 0 را وارد کنید)`nپیشنهاد: 0 (خاموش) یا 20 تا 30 ثانیه",
        "PhraseEdit",    "حداکثر مدت زمان ضبط مداوم یک جمله (به ثانیه).`nبرنامه قبل از رسیدن به این محدودیت، صحبت‌های شما را پردازش و تایپ کرده و سپس بدون وقفه جمله جدیدی را آغاز می‌کند.`nپیشنهاد: ۳۰ ثانیه.",
        "PauseEdit",     "میزان مکث و سکوت شما (به ثانیه) که برنامه آن را به عنوان پایان جمله تلقی می‌کند.`nپس از این مکث، جمله بلافاصله تایپ می‌شود.`n- مقادیر کمتر (مثلا ۱.۰): درج سریع‌تر متن.`n- مقادیر بیشتر (مثلا ۲.۰): فرصت بیشتر برای مکث‌های طبیعی حین صحبت.`nپیشنهاد: ۱.۵ تا ۲.۵ ثانیه.",
        "BufferEdit",    "میزان صوتی (به ثانیه) که از قبل و بعد از شروع گفتار در حافظه نگه داشته می‌شود.`nاین قابلیت از قطع شدن حروف یا کلمات اول (مثل «ب» یا «پ») و کلمات پایانی جملات پیشگیری می‌کند.`nپیشنهاد: ۰.۵ تا ۱.۰ ثانیه.",
        "EnergyEdit",    "حداقل آستانه انرژی صدا برای شروع ضبط گفتار.`nصداهای ضعیف‌تر از این مقدار به عنوان نویز محیط نادیده گرفته می‌شوند.`nبرای پیدا کردن مقدار ایده آل از دکمه «تست» استفاده کنید.",
        "TestBtn",       "میکروفون را به مدت ۳ ثانیه تست می‌کند و میزان نویز محیط و قدرت صدای شما را نمایش داده و مقدار مناسب حساسیت را پیشنهاد می‌دهد."
    )

    ; Labels share their field's tip (PauseLbl → PauseEdit, …)
    key := name
    if (StrLen(key) > 3 && SubStr(key, -3) = "Lbl")
        key := SubStr(key, 1, StrLen(key) - 3) "Edit"

    if tips.Has(key)
        ToolTip(tips[key])
    else
        ToolTip()
}

; ── Microphone energy test ──────────────────────────────────────
TestMic(btn, *) {
    global SettingsWin
    SettingsWin.Opt("+Disabled")
    g := btn.Gui
    g.Opt("+OwnDialogs")
    g["TestBtn"].Enabled := false
    g["TestBtn"].Text := "..."

    tempFile := A_Temp "\vtt_energy_test.txt"
    try FileDelete(tempFile)
    if FileExist(tempFile) {
        MsgBox("خطا: فایل تست قفل شده است. لطفاً کمی صبر کنید یا برنامه را ری‌استارت کنید.", "خطا", "Icon!")
        g["TestBtn"].Enabled := true
        g["TestBtn"].Text := "تست"
        SettingsWin.Opt("-Disabled")
        return
    }

    RunWait(
        A_ComSpec ' /c ""python" "' A_ScriptDir '\scripts\test_energy.py" > "' tempFile '" 2>&1"',
        A_ScriptDir, "Hide")

    result := ""
    try result := Trim(FileRead(tempFile, "UTF-8"))
    catch
        result := ""

    g["TestBtn"].Enabled := true
    g["TestBtn"].Text := "تست"
    SettingsWin.Opt("-Disabled")

    if !result {
        MsgBox("خطا: نتیجه‌ای دریافت نشد. مطمئن شوید PyAudio نصب است.", "تست میکروفون", "Icon!")
        return
    }
    if !RegExMatch(result, "min:\d+") {
        MsgBox("خطا در تست میکروفون. خروجی پایتون:`n`n" result, "تست میکروفون", "Icon!")
        return
    }

    ; Parse  min:N|avg:N|max:N|ambient:N
    minV := RegExMatch(result, "min:(\d+)", &m) ? m[1] : "?"
    avgV := RegExMatch(result, "avg:(\d+)", &m) ? m[1] : "?"
    maxV := RegExMatch(result, "max:(\d+)", &m) ? m[1] : "?"
    ambV := RegExMatch(result, "ambient:(\d+)", &m) ? m[1] : "?"

    suggest := IsNumber(maxV) ? Round(maxV * 0.6) : ""
    suggestLine := suggest ? "`n`n💡 پیشنهاد: مقدار حساسیت را روی " suggest " تنظیم کنید." : ""

    msg := "نتیجه تست میکروفون (۳ ثانیه):`n`n"
        . "   سکوت محیط (ambient) : " ambV "`n"
        . "   کمترین انرژی        : " minV "`n"
        . "   میانگین انرژی       : " avgV "`n"
        . "   بیشترین انرژی       : " maxV
        . suggestLine
        . "`n`nعدد حساسیت باید بین سکوت و صدای شما باشد."

    MsgBox(msg, "تست میکروفون", "Iconi")
}

TrainVoiceProfile(ctrl, *) {
    global EnergyLevel, SettingsWin

    SettingsWin.Opt("+Disabled")
    SettingsWin.Opt("+OwnDialogs")
    ctrl.Enabled := false

    TrainPID := 0
    cancelled := false

    trainGui := Gui("+AlwaysOnTop -MaximizeBox -MinimizeBox +Owner" SettingsWin.Hwnd, "آموزش صدای شما")
    trainGui.SetFont("s10", "Segoe UI")

    trainGui.Add("Text", "w280 Center x10 y15", "لطفاً در میکروفون صحبت کنید (مثلاً متنی را بخوانید).")
    lblTime := trainGui.Add("Text", "w280 Center cBlue y+15 x10", "در حال آماده‌سازی میکروفون...")
    lblTime.SetFont("s11 bold")

    trainGui.Add("Text", "w280 x10 y+20", "میزان بلندی صدا:")
    prog := trainGui.Add("Progress", "w280 h20 c00A2ED BackgroundE6E6E6 x10 y+5", 0)

    trainGui.OnEvent("Close", (*) => (cancelled := true, (TrainPID ? ProcessClose(TrainPID) : "")))
    trainGui.Show("w300 h150")

    tempFile := A_Temp "\vtt_train_out.txt"
    try FileDelete(tempFile)

    cmd := A_ComSpec ' /c ""python" "' A_ScriptDir '\scripts\train_voice.py" --energy-threshold ' EnergyLevel ' > "' tempFile '" 2>&1"'
    try {
        Run(cmd, A_ScriptDir, "Hide", &TrainPID)
    } catch {
        SettingsWin.Opt("-Disabled")
        ctrl.Enabled := true
        trainGui.Destroy()
        MsgBox("خطا در اجرای پایتون برای آموزش صدا.", "خطا", "IconX")
        return
    }

    success := false
    errMsg := ""
    started := false
    fileObj := ""

    try {
        loop 30 {
            if cancelled
                break
            try fileObj := FileOpen(tempFile, "r-d", "UTF-8")
            if fileObj
                break
            Sleep(100)
        }

        if fileObj {
            while !cancelled && (ProcessExist(TrainPID) || !fileObj.AtEOF) {
                line := Trim(fileObj.ReadLine())
                if !line {
                    Sleep(40)
                    continue
                }

                if RegExMatch(line, "STATUS:(\d+),(\d+)", &m) {
                    energy := Integer(m[1])
                    remain := Integer(m[2])
                    if !started {
                        started := true
                        lblTime.SetFont("cRed")
                    }
                    lblTime.Text := "زمان باقی‌مانده: " remain " ثانیه"
                    val := energy / 20
                    prog.Value := (val > 100) ? 100 : val
                } else if InStr(line, "SUCCESS:") {
                    success := true
                } else if InStr(line, "در حال ساخت مدل") {
                    lblTime.Text := "در حال پردازش هوش مصنوعی..."
                    lblTime.SetFont("cBlue")
                    prog.Value := 100
                } else if InStr(line, "خطا") || InStr(line, "Error") {
                    errMsg .= line "`n"
                } else if !InStr(line, "START_RECORDING") && !InStr(line, "در حال آماده‌سازی میکروفون") {
                    errMsg .= line "`n"
                }
            }
            try fileObj.Close()
        } else if !cancelled {
            errMsg := "خطا در باز کردن فایل موقت."
        }
    } finally {
        SettingsWin.Opt("-Disabled")
        ctrl.Enabled := true
        try trainGui.Destroy()
    }

    if cancelled
        return

    if success {
        MsgBox("آموزش با موفقیت انجام شد!`nپروفایل صوتی شما برای فیلتر کردن سایر صداها ایجاد شد.", "موفقیت", "Iconi")
    } else {
        if !errMsg
            errMsg := "خطای ناشناخته در اجرای پایتون."
        MsgBox("خطا در آموزش صدا:`n`n" errMsg, "خطا", "IconX")
    }
}

TestVoiceProfile(ctrl, *) {
    global SettingsWin, EnergyLevel
    SettingsWin.Opt("+OwnDialogs")

    if !FileExist(A_ScriptDir "\data\voice_profile.pkl") {
        MsgBox("پروفایل صوتی پیدا نشد! لطفاً ابتدا روی دکمه «آموزش صدا» کلیک کنید.", "خطا", "IconX")
        return
    }

    SettingsWin.Opt("+Disabled")
    ctrl.Enabled := false

    TestPID := 0
    cancelled := false

    testGui := Gui("+AlwaysOnTop -MaximizeBox -MinimizeBox +Owner" SettingsWin.Hwnd, "تست فیلتر هوشمند")
    testGui.SetFont("s10", "Segoe UI")
    testGui.Add("Text", "w280 Center x10 y15", "لطفاً چند ثانیه صحبت کنید تا تطابق آن بررسی شود.")
    lblTime := testGui.Add("Text", "w280 Center cBlue y+15 x10", "در حال آماده‌سازی میکروفون...")
    lblTime.SetFont("s11 bold")

    testGui.Add("Text", "w280 x10 y+20", "میزان بلندی صدا:")
    prog := testGui.Add("Progress", "w280 h20 c00A2ED BackgroundE6E6E6 x10 y+5", 0)

    testGui.OnEvent("Close", (*) => (cancelled := true, (TestPID ? ProcessClose(TestPID) : "")))
    testGui.Show("w300 h150")

    tempFile := A_Temp "\vtt_test_voice_out.txt"
    try FileDelete(tempFile)

    cmd := A_ComSpec ' /c ""python" "' A_ScriptDir '\scripts\test_voice.py" --energy-threshold ' EnergyLevel ' > "' tempFile '" 2>&1"'
    try {
        Run(cmd, A_ScriptDir, "Hide", &TestPID)
    } catch {
        SettingsWin.Opt("-Disabled")
        ctrl.Enabled := true
        testGui.Destroy()
        MsgBox("خطا در اجرای پایتون برای تست صدا.", "تست صدا", "IconX")
        return
    }

    result := ""
    started := false
    fileObj := ""

    try {
        loop 30 {
            if cancelled
                break
            try fileObj := FileOpen(tempFile, "r-d", "UTF-8")
            if fileObj
                break
            Sleep(100)
        }

        if fileObj {
            while !cancelled && (ProcessExist(TestPID) || !fileObj.AtEOF) {
                line := Trim(fileObj.ReadLine())
                if !line {
                    Sleep(40)
                    continue
                }

                if RegExMatch(line, "STATUS:(\d+),(\d+)", &m) {
                    energy := Integer(m[1])
                    remain := Integer(m[2])
                    if !started {
                        started := true
                        lblTime.SetFont("cRed")
                    }
                    lblTime.Text := "زمان باقی‌مانده: " remain " ثانیه"
                    val := energy / 20
                    prog.Value := (val > 100) ? 100 : val
                } else if (line = "ANALYZING") {
                    lblTime.Text := "در حال بررسی تطابق صدا..."
                    lblTime.SetFont("cBlue")
                    prog.Value := 100
                } else if !InStr(line, "START_RECORDING") && !InStr(line, "در حال آماده‌سازی میکروفون") {
                    result .= line "`n"
                }
            }
            try fileObj.Close()
        }
    } finally {
        SettingsWin.Opt("-Disabled")
        ctrl.Enabled := true
        try testGui.Destroy()
    }

    if cancelled
        return

    if !result && FileExist(tempFile) {
        try result := FileRead(tempFile, "UTF-8")
    }

    if !result {
        MsgBox("خطا در اجرای اسکریپت پایتون.", "تست صدا", "IconX")
        return
    }

    if InStr(result, "خطا:") || InStr(result, "Error") {
        MsgBox(result, "تست صدا", "IconX")
        return
    }

    score := Float(RegExMatch(result, "SCORE:([\-\d\.]+)", &m) ? m[1] : 0)
    threshold := Float(RegExMatch(result, "THRESHOLD:([\-\d\.]+)", &m) ? m[1] : 0)
    match := RegExMatch(result, "MATCH:(\d)", &m) ? m[1] : "?"

    if match == "?" {
        MsgBox("خطای ناشناخته در بررسی خروجی پایتون.`n`n" result, "تست صدا", "IconX")
        return
    }

    percent := Round(((score - (threshold - 15)) / 30) * 100)
    if percent > 100
        percent := 100
    if percent < 0
        percent := 0

    resGui := Gui("+AlwaysOnTop -MaximizeBox -MinimizeBox +Owner" SettingsWin.Hwnd, "نتیجه تست فیلتر صدا")
    resGui.BackColor := "FFFFFF"

    if match = "1" {
        resGui.SetFont("s14 bold c00A000", "Segoe UI")
        resGui.Add("Text", "x10 w280 Center y20", "تأیید شد ✅")
        resGui.SetFont("s11 norm c00A000", "Segoe UI")
        resGui.Add("Text", "x10 w280 Center y+5", "سیستم صدای شما را با موفقیت تشخیص داد.")
        barColor := "00A000"
    } else {
        resGui.SetFont("s14 bold cD00000", "Segoe UI")
        resGui.Add("Text", "x10 w280 Center y20", "رد شد ❌")
        resGui.SetFont("s10 norm cD00000", "Segoe UI")
        resGui.Add("Text", "x10 w280 Center y+5", "این صدا متعلق به شما نیست (یا بسیار ضعیف است).")
        barColor := "D00000"
    }

    resGui.SetFont("s10 norm c000000", "Segoe UI")
    resGui.Add("Text", "x10 w280 Center y+25", "میزان شباهت به صدای شما:")
    resGui.Add("Progress", "x20 w260 h22 y+5 c" barColor " BackgroundE6E6E6 -Smooth", percent)

    resGui.SetFont("s10 bold c" barColor, "Segoe UI")
    resGui.Add("Text", "x10 w280 Center y+10", "امتیاز شما: " percent " ٪")

    resGui.SetFont("s9 norm c777777", "Segoe UI")
    resGui.Add("Text", "x10 w280 Center y+2", "(حداقل مجاز برای تأیید: ۵۰٪)")

    resGui.SetFont("s10 norm c000000", "Segoe UI")
    btn := resGui.Add("Button", "x100 w100 h30 y+20", "بستن")
    btn.OnEvent("Click", (*) => resGui.Destroy())

    resGui.Show("w300 h260")
}

; ══════════════════════════════════════════════════════════════════
;  Save Settings
; ══════════════════════════════════════════════════════════════════
SaveSettings(btn, *) {
    global SettingsWin, Lang, TimeoutSec, IdleTimeoutSec, PhraseLimit, BufferSec, OfflineMode
    global SmartMode, ShowHud, LockTarget
    global PauseThreshold, EnergyLevel, CfgFile, LangCodes, InsertMode, VoiceFilter
    global ExcludeChrome, ExcludeEdge, ExcludeFirefox, ExcludeBrave, ExcludeOpera

    g := btn.Gui
    g.Opt("+OwnDialogs")
    idx := g["LangDDL"].Value
    if (idx > 0 && idx <= LangCodes.Length)
        Lang := LangCodes[idx]
    InsertMode := (g["InsertModeDDL"].Value = 2) ? "type" : "paste"

    saved := g.Submit(false)

    OfflineMode    := saved.OfflineChk ? "1" : "0"
    SmartMode      := saved.SmartChk ? "1" : "0"
    ShowHud        := saved.HudChk ? "1" : "0"
    LockTarget     := saved.LockTargetChk ? "1" : "0"
    TimeoutSec     := saved.TimeoutEdit
    IdleTimeoutSec := saved.IdleTimeoutEdit
    PhraseLimit    := saved.PhraseEdit
    PauseThreshold := saved.PauseEdit
    BufferSec      := saved.BufferEdit
    EnergyLevel    := saved.EnergyEdit
    VoiceFilter    := saved.VoiceFilterChk ? "1" : "0"

    if (SmartMode = "1")
        A_TrayMenu.Check("تمیزکاری هوشمند (Smart)")
    else
        A_TrayMenu.Uncheck("تمیزکاری هوشمند (Smart)")

    if VoiceFilter == "1" && !FileExist(A_ScriptDir "\data\voice_profile.pkl") {
        MsgBox("شما فیلتر صدای مزاحم را فعال کرده‌اید اما هنوز سیستم صدای شما را نمی‌شناسد!`nلطفاً ابتدا روی دکمه «آموزش صدا» کلیک کنید.", "هشدار فیلتر صدا", "Icon!")
        VoiceFilter := "0"
    }

    ExcludeChrome  := saved.ExcludeChromeChk ? "1" : "0"
    ExcludeEdge    := saved.ExcludeEdgeChk   ? "1" : "0"
    ExcludeFirefox := saved.ExcludeFirefoxChk ? "1" : "0"
    ExcludeBrave   := saved.ExcludeBraveChk   ? "1" : "0"
    ExcludeOpera   := saved.ExcludeOperaChk   ? "1" : "0"

    ; Validate (fall back to defaults if non-numeric)
    if !IsNumber(TimeoutSec)
        TimeoutSec := 0
    if !IsNumber(IdleTimeoutSec)
        IdleTimeoutSec := 0
    if !IsNumber(PhraseLimit)
        PhraseLimit := "30"
    if !IsNumber(PauseThreshold)
        PauseThreshold := "2.0"
    if !IsNumber(BufferSec)
        BufferSec := "0.8"
    if !IsNumber(EnergyLevel)
        EnergyLevel := "300"

    ; Persist
    try {
        IniWrite(Lang,           CfgFile, "General", "Language")
        IniWrite(OfflineMode,    CfgFile, "General", "OfflineMode")
        IniWrite(SmartMode,      CfgFile, "General", "SmartMode")
        IniWrite(ShowHud,        CfgFile, "General", "ShowHud")
        IniWrite(LockTarget,     CfgFile, "General", "LockTarget")
        IniWrite(TimeoutSec,     CfgFile, "General", "Timeout")
        IniWrite(IdleTimeoutSec, CfgFile, "General", "IdleTimeout")
        IniWrite(PhraseLimit,    CfgFile, "General", "PhraseLimit")
        IniWrite(PauseThreshold, CfgFile, "General", "PauseThreshold")
        IniWrite(BufferSec,      CfgFile, "General", "Buffer")
        IniWrite(EnergyLevel,    CfgFile, "General", "EnergyLevel")
        IniWrite(InsertMode,     CfgFile, "General", "InsertMode")
        IniWrite(VoiceFilter,    CfgFile, "General", "VoiceFilter")
        IniWrite(ExcludeChrome,  CfgFile, "General", "ExcludeChrome")
        IniWrite(ExcludeEdge,    CfgFile, "General", "ExcludeEdge")
        IniWrite(ExcludeFirefox, CfgFile, "General", "ExcludeFirefox")
        IniWrite(ExcludeBrave,   CfgFile, "General", "ExcludeBrave")
        IniWrite(ExcludeOpera,   CfgFile, "General", "ExcludeOpera")
    } catch {
        MsgBox("خطا در ذخیره فایل تنظیمات (settings.ini).", "خطا", "IconX")
    }

    CloseSettings(g)

    ToolTip("تنظیمات ذخیره شد")
    SetTimer((*) => ToolTip(), -1500)
}

ShouldEnableHotkey() {
    activeProcess := ""
    try activeProcess := WinGetProcessName("A")
    catch
        return true

    if (activeProcess = "chrome.exe" && ExcludeChrome = "1")
        return false
    if (activeProcess = "msedge.exe" && ExcludeEdge = "1")
        return false
    if (activeProcess = "firefox.exe" && ExcludeFirefox = "1")
        return false
    if (activeProcess = "brave.exe" && ExcludeBrave = "1")
        return false
    if (activeProcess = "opera.exe" && ExcludeOpera = "1")
        return false

    return true
}

; ══════════════════════════════════════════════════════════════════
;  History
; ══════════════════════════════════════════════════════════════════
AppendHistory(text) {
    if !DirExist(A_ScriptDir "\data")
        try DirCreate(A_ScriptDir "\data")
    historyFile := A_ScriptDir "\data\history.txt"
    lines := []
    if FileExist(historyFile) {
        try lines := StrSplit(Trim(FileRead(historyFile, "UTF-8")), "`n", "`r")
    }

    lines.InsertAt(1, text)
    while lines.Length > 20
        lines.Pop()

    out := ""
    for l in lines
        out .= l "`n"

    try {
        f := FileOpen(historyFile, "w", "UTF-8")
        f.Write(Trim(out, "`n"))
        f.Close()
    }
}

ShowHistory(*) {
    global HistoryWin
    if IsSet(HistoryWin) && HistoryWin {
        try HistoryWin.Destroy()
        HistoryWin := ""
    }

    HistoryWin := Gui("+AlwaysOnTop -MaximizeBox -MinimizeBox", "۲۰ تایپ صوتی اخیر")
    HistoryWin.SetFont("s10", "Segoe UI")
    HistoryWin.BackColor := "FFFFFF"

    historyFile := A_ScriptDir "\data\history.txt"
    histText := ""
    if FileExist(historyFile) {
        try histText := Trim(FileRead(historyFile, "UTF-8"), "`n`r")
    }
    if histText = ""
        histText := "تاریخچه‌ای وجود ندارد."

    HistoryWin.Add("Edit", "w400 h300 ReadOnly Right", histText)
    HistoryWin.OnEvent("Close", (*) => (HistoryWin.Destroy(), HistoryWin := ""))
    HistoryWin.Show()
}
