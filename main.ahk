#Requires AutoHotkey v2.0
#SingleInstance Force
Persistent

; ══════════════════════════════════════════════════════════════════
;  Configuration  (persisted in settings.ini next to this script)
; ══════════════════════════════════════════════════════════════════
global CfgFile        := A_ScriptDir "\settings.ini"
global Lang           := IniRead(CfgFile, "General", "Language",       "fa-IR")
global TimeoutSec     := IniRead(CfgFile, "General", "Timeout",        "8")
global PhraseLimit    := IniRead(CfgFile, "General", "PhraseLimit",    "30")
global PauseThreshold := IniRead(CfgFile, "General", "PauseThreshold", "2.0")
global EnergyLevel    := IniRead(CfgFile, "General", "EnergyLevel",    "300")
global BufferSec      := IniRead(CfgFile, "General", "Buffer",         "0.8")
global ExcludeChrome  := IniRead(CfgFile, "General", "ExcludeChrome",  "1")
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
global StreamHwnd      := 0
global StreamCtrl      := 0
global StreamOutFile   := A_Temp "\vtt_stream_out.txt"
global StreamStopFile  := A_Temp "\vtt_stream_stop.txt"
global StreamStatusFile := A_Temp "\vtt_stream_status.txt"
global StreamIconState := ""
global StreamStartTime := 0

global LangNames := ["فارسی",    "English",  "عربی",    "Turkish",
                     "German",   "French",   "Spanish", "Russian",
                     "Japanese", "Chinese",  "Korean",  "Hindi"]
global LangCodes := ["fa-IR",    "en-US",    "ar-SA",   "tr-TR",
                     "de-DE",    "fr-FR",    "es-ES",   "ru-RU",
                     "ja-JP",    "zh-CN",    "ko-KR",   "hi-IN"]



; ══════════════════════════════════════════════════════════════════
;  Tray icon & menu
; ══════════════════════════════════════════════════════════════════
A_IconTip := "Voice-to-Text  (Alt+Q)"

iconPath := A_ScriptDir "\icon-off.ico"
if FileExist(iconPath)
    TraySetIcon(iconPath)

A_TrayMenu.Delete()
A_TrayMenu.Add("Settings", OpenSettings)
A_TrayMenu.Add()
A_TrayMenu.Add("Exit", (*) => ExitApp())
A_TrayMenu.Default := "Settings"
A_TrayMenu.ClickCount := 1        ; single left-click opens Settings

; ══════════════════════════════════════════════════════════════════
;  Hotkey:  Alt + Q
; ══════════════════════════════════════════════════════════════════
#HotIf StreamActive || ShouldEnableHotkey()
!q:: {
    Send("{Blind}{vkE8}")   ; suppress Windows Alt-menu
    if StreamActive
        StopStreaming()
    else
        StartStreaming()
}
#HotIf


StartStreaming() {
    global StreamActive, StreamPID, StreamLinesDone, StreamStartTime
    global StreamHwnd, StreamCtrl, StreamOutFile, StreamStopFile
    global StreamStatusFile, StreamIconState
    global Lang, PauseThreshold, EnergyLevel, BufferSec
    global TimeoutSec, PhraseLimit

    ; Remember focused window and control
    StreamHwnd := 0
    StreamCtrl := 0
    try StreamHwnd := WinGetID("A")
    if StreamHwnd
        try StreamCtrl := ControlGetFocus("ahk_id " StreamHwnd)

    ; Clean slate
    try FileDelete(StreamOutFile)
    try FileDelete(StreamStopFile)
    try FileDelete(StreamStatusFile)
    StreamLinesDone := 0
    StreamStartTime := A_TickCount

    ; Launch Python streaming process
    Run(
        'pythonw "' A_ScriptDir '\dictation_stream.py"'
        . ' --output "'        StreamOutFile   '"'
        . ' --stop-flag "'     StreamStopFile  '"'
        . ' --status-flag "'   StreamStatusFile '"'
        . ' --lang "'          Lang            '"'
        . ' --pause-threshold '  PauseThreshold
        . ' --energy-threshold ' EnergyLevel
        . ' --buffer '           BufferSec
        . ' --timeout '          TimeoutSec
        . ' --phrase-limit '     PhraseLimit,
        A_ScriptDir, "Hide", &StreamPID)

    StreamActive := true
    A_IconTip := "در حال ضبط...  (Alt+Q برای توقف)"
    StreamIconState := "idle"
    iconIdlePath := A_ScriptDir "\icon-idle.ico"
    if FileExist(iconIdlePath)
        TraySetIcon(iconIdlePath, , true)
    SoundBeep(750, 200)

    SetTimer(StreamPoll, 300)
    SetTimer(StreamIconPoll, 120)
}

StopStreaming() {
    global StreamActive, StreamPID, StreamStopFile, StreamIconState
    StreamActive := false
    SetTimer(StreamPoll, 0)
    SetTimer(StreamIconPoll, 0)

    ; Signal Python to exit
    try FileAppend("stop", StreamStopFile)

    ; Give Python up to 2 s to exit cleanly
    loop 20 {
        if !ProcessExist(StreamPID)
            break
        Sleep(100)
    }

    ; Process any final text that Python transcribed before exiting
    StreamPoll(true)

    A_IconTip := "Voice-to-Text  (Alt+Q)"
    StreamIconState := ""
    iconOffPath := A_ScriptDir "\icon-off.ico"
    if FileExist(iconOffPath)
        TraySetIcon(iconOffPath, , true)
    SoundBeep(1000, 150)
}

; ── Tray icon reflects live speech detection ─────────────────────
StreamIconPoll() {
    global StreamActive, StreamStatusFile, StreamIconState
    if !StreamActive
        return

    status := "0"
    try status := Trim(FileRead(StreamStatusFile, "UTF-8"))

    desired := (status = "1") ? "active" : "idle"
    if (desired = StreamIconState)
        return

    StreamIconState := desired
    iconFile := A_ScriptDir "\icon-" desired ".ico"
    if FileExist(iconFile)
        TraySetIcon(iconFile, , true)
}

StreamPoll(force := false) {
    global StreamActive, StreamOutFile, StreamLinesDone
    global StreamHwnd, StreamCtrl, StreamPID

    if !StreamActive && !force
        return

    ; Python died unexpectedly?
    if !force && !ProcessExist(StreamPID) {
        StopStreaming()
        return
    }

    ; Read output file
    content := ""
    try content := FileRead(StreamOutFile, "UTF-8")
    if !content
        return

    ; Split into lines, drop trailing empty
    lines := StrSplit(content, "`n", "`r")
    while (lines.Length > 0 && lines[lines.Length] = "")
        lines.RemoveAt(lines.Length)

    if lines.Length <= StreamLinesDone
        return

    ; Collect new phrases
    newLines := []
    loop lines.Length - StreamLinesDone
        newLines.Push(lines[StreamLinesDone + A_Index])
    StreamLinesDone := lines.Length

    ; Restore focus to the original text field
    if StreamHwnd {
        try {
            DllCall("SetForegroundWindow", "Ptr", StreamHwnd)
            WinActivate("ahk_id " StreamHwnd)
            WinWaitActive("ahk_id " StreamHwnd,, 1)
            if StreamCtrl
                ControlFocus(StreamCtrl, "ahk_id " StreamHwnd)
        }
    }
    Sleep(60)

    ; Type each new phrase via clipboard (handles RTL correctly)
    for line in newLines {
        if !line
            continue
        A_Clipboard := line " "
        ClipWait(1)
        BlockInput("SendAndMouse")
        Send("^v")
        Sleep(60)
        BlockInput("Off")
        Sleep(30)
    }
}

; ══════════════════════════════════════════════════════════════════
;  Settings GUI
; ══════════════════════════════════════════════════════════════════
OpenSettings(*) {
    global SettingsWin, HoverActive, HoverLast

    ; If already open, just bring it forward
    if SettingsWin {
        try {
            SettingsWin.Show()
            return
        }
    }

    g := Gui("+AlwaysOnTop", "Voice-to-Text — تنظیمات")
    g.SetFont("s10", "Segoe UI")
    g.BackColor := "FFFFFF"
    SettingsWin := g

    ; ── Language ──
    g.Add("Text",, "زبان:")
    g.SetFont("s8 c666666")
    g.Add("Text", "w416 +Wrap", "زبان گفتار جهت پردازش دقیق (پیشنهاد: فارسی)")
    g.SetFont("s10 cDefault")
    ddl := g.Add("DropDownList", "w416 vLangDDL", LangNames)
    for i, code in LangCodes {
        if (code = Lang) {
            ddl.Choose(i)
            break
        }
    }
    if (ddl.Value = 0)
        ddl.Choose(1)

    ; ── Timeout ──
    g.Add("Text", "y+12", "زمان انتظار برای شروع صحبت (ثانیه):")
    g.SetFont("s8 c666666")
    g.Add("Text", "w416 +Wrap", "حداکثر زمان معطلی برای شروع صحبت قبل از لغو خودکار ضبط.`n۰ = نامحدود؛ تا فشردن دوبارهٔ Alt+Q مدام گوش می‌دهد.")
    g.SetFont("s10 cDefault")
    g.Add("Edit", "w416 vTimeoutEdit", TimeoutSec)

    ; ── Phrase limit ──
    g.Add("Text", "y+12", "حداکثر مدت ضبط یک جمله (ثانیه):")
    g.SetFont("s8 c666666")
    g.Add("Text", "w416 +Wrap", "جملات طولانی به بخش‌های کوچکتری با این طول شکسته و تایپ می‌شوند.")
    g.SetFont("s10 cDefault")
    g.Add("Edit", "w416 vPhraseEdit", PhraseLimit)

    ; ── Pause threshold ──
    g.Add("Text", "y+12", "مکث = پایان جمله (ثانیه):")
    g.SetFont("s8 c666666")
    g.Add("Text", "w416 +Wrap", "مدت زمان سکوت شما که به معنی اتمام جمله و درج فوری آن در متن است.")
    g.SetFont("s10 cDefault")
    g.Add("Edit", "w416 vPauseEdit", PauseThreshold)

    ; ── Buffer duration ──
    g.Add("Text", "y+12", "بافر صوتی (ثانیه):")
    g.SetFont("s8 c666666")
    g.Add("Text", "w416 +Wrap", "ذخیره صدا قبل/بعد گفتار جهت جلوگیری از قطع حروف ابتدایی و انتهایی.")
    g.SetFont("s10 cDefault")
    g.Add("Edit", "w416 vBufferEdit", BufferSec)

    ; ── Energy threshold ──
    g.Add("Text", "y+12", "حساسیت میکروفون:")
    g.SetFont("s8 c666666")
    g.Add("Text", "w416 +Wrap", "کمتر = حساس‌تر. مقادیر نویز محیط را فیلتر می‌کند (پیشنهاد با دکمه تست).")
    g.SetFont("s10 cDefault")
    g.Add("Edit", "xm w330 vEnergyEdit", EnergyLevel)
    g.Add("Button", "x+6 yp w80 vTestBtn", "تست").OnEvent("Click", TestMic)

    ; ── Browser exclusions ──
    g.Add("GroupBox", "y+12 w416 h60", "غیرفعال کردن میانبر (Alt + Q) در مرورگرهای:")
    g.Add("CheckBox", "xp+15 yp+22 w65 vExcludeChromeChk", "Chrome").Value := (ExcludeChrome = "1") ? 1 : 0
    g.Add("CheckBox", "x+5 w60 vExcludeEdgeChk", "Edge").Value := (ExcludeEdge = "1") ? 1 : 0
    g.Add("CheckBox", "x+5 w70 vExcludeFirefoxChk", "Firefox").Value := (ExcludeFirefox = "1") ? 1 : 0
    g.Add("CheckBox", "x+5 w60 vExcludeBraveChk", "Brave").Value := (ExcludeBrave = "1") ? 1 : 0
    g.Add("CheckBox", "x+5 w60 vExcludeOperaChk", "Opera").Value := (ExcludeOpera = "1") ? 1 : 0

    ; ── Hotkey reminder ──
    g.SetFont("s8 italic cGray")
    g.Add("Text", "xm y+20 w416 Center", "Alt + Q  برای دیکته")
    g.SetFont("s10 norm", "Segoe UI")

    ; ── Save button ──
    g.Add("Button", "xm y+12 w416 Default", "ذخیره").OnEvent("Click", SaveSettings)

    ; Start hover-tooltip timer
    HoverActive := true
    HoverLast   := ""
    SetTimer(HoverCheck, 120)

    g.OnEvent("Close", (*) => CloseSettings(g))
    g.Show()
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

    MouseGetPos(,, &wHwnd, &cHwnd)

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
        "LangDDL",     "زبان گفتاری که می‌خواهید به متن تبدیل شود را انتخاب کنید.`nپشتیبانی از زبان‌های مختلف از جمله فارسی (fa-IR)، انگلیسی (en-US)، عربی و غیره.`nانتخاب زبان صحیح، دقت تشخیص را به شدت افزایش می‌دهد.",
        "TimeoutEdit", "حداکثر زمانی (به ثانیه) که برنامه پس از فعال شدن (Alt+Q) منتظر می‌ماند تا شما شروع به صحبت کنید.`nاگر در این مدت هیچ صدایی دریافت نشود، ضبط خودکار متوقف می‌شود تا منابع سیستم مصرف نشوند.`nپیشنهاد: ۵ تا ۱۰ ثانیه.",
        "PhraseEdit",  "حداکثر مدت زمان ضبط مداوم یک جمله (به ثانیه).`nبرنامه قبل از رسیدن به این محدودیت، صحبت‌های شما را پردازش و تایپ کرده و سپس بدون وقفه جمله جدیدی را آغاز می‌کند.`nپیشنهاد: ۳۰ ثانیه.",
        "PauseEdit",   "میزان مکث و سکوت شما (به ثانیه) که برنامه آن را به عنوان پایان جمله تلقی می‌کند.`nپس از این مکث، جمله بلافاصله تایپ می‌شود.`n- مقادیر کمتر (مثلا ۱.۰): درج سریع‌تر متن.`n- مقادیر بیشتر (مثلا ۲.۰): فرصت بیشتر برای مکث‌های طبیعی حین صحبت.`nپیشنهاد: ۱.۵ تا ۲.۵ ثانیه.",
        "BufferEdit",  "میزان صوتی (به ثانیه) که از قبل و بعد از شروع گفتار در حافظه نگه داشته می‌شود.`nاین قابلیت از قطع شدن حروف یا کلمات اول (مثل «ب» یا «پ») و کلمات پایانی جملات پیشگیری می‌کند.`nاگر ابتدا یا انتهای جملاتتان ناقص تایپ می‌شود، این مقدار را افزایش دهید.`nپیشنهاد: ۰.۵ تا ۱.۰ ثانیه.",
        "EnergyEdit",  "حداقل آستانه انرژی صدا برای شروع ضبط گفتار.`nصداهای ضعیف‌تر از این مقدار به عنوان نویز محیط نادیده گرفته می‌شوند.`n- مقادیر کمتر: حساسیت بالاتر (مناسب برای محیط ساکت).`n- مقادیر بیشتر: حساسیت کمتر (مناسب برای محیط شلوغ).`nبرای پیدا کردن مقدار ایده آل از دکمه «تست» استفاده کنید.",
        "TestBtn",     "میکروفون را به مدت ۳ ثانیه تست می‌کند و میزان نویز محیط و قدرت صدای شما را نمایش داده و مقدار مناسب حساسیت را پیشنهاد می‌دهد."
    )

    if tips.Has(name)
        ToolTip(tips[name])
    else
        ToolTip()
}

; ── Microphone energy test ──────────────────────────────────────
TestMic(btn, *) {
    g := btn.Gui
    g.Opt("+OwnDialogs")
    g["TestBtn"].Enabled := false
    g["TestBtn"].Text := "..."

    tempFile := A_Temp "\vtt_energy_test.txt"
    try FileDelete(tempFile)

    RunWait(
        A_ComSpec ' /c ""python" "' A_ScriptDir '\test_energy.py" > "' tempFile '" 2>&1"',
        A_ScriptDir, "Hide")

    result := ""
    try result := Trim(FileRead(tempFile))

    g["TestBtn"].Enabled := true
    g["TestBtn"].Text := "تست"

    if !result {
        MsgBox("خطا: نتیجه‌ای دریافت نشد. مطمئن شوید PyAudio نصب است.", "تست میکروفون", "Icon!")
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

; ══════════════════════════════════════════════════════════════════
;  Save Settings
; ══════════════════════════════════════════════════════════════════
SaveSettings(btn, *) {
    global SettingsWin, Lang, TimeoutSec, PhraseLimit, BufferSec
    global PauseThreshold, EnergyLevel, CfgFile, LangCodes
    global ExcludeChrome, ExcludeEdge, ExcludeFirefox, ExcludeBrave, ExcludeOpera

    g := btn.Gui

    ; Read DDL index before Submit hides the controls
    idx := g["LangDDL"].Value
    if (idx > 0 && idx <= LangCodes.Length)
        Lang := LangCodes[idx]

    saved := g.Submit()

    TimeoutSec     := saved.TimeoutEdit
    PhraseLimit    := saved.PhraseEdit
    PauseThreshold := saved.PauseEdit
    BufferSec      := saved.BufferEdit
    EnergyLevel    := saved.EnergyEdit
    ExcludeChrome  := saved.ExcludeChromeChk ? "1" : "0"
    ExcludeEdge    := saved.ExcludeEdgeChk   ? "1" : "0"
    ExcludeFirefox := saved.ExcludeFirefoxChk ? "1" : "0"
    ExcludeBrave   := saved.ExcludeBraveChk   ? "1" : "0"
    ExcludeOpera   := saved.ExcludeOperaChk   ? "1" : "0"

    ; Validate (fall back to defaults if non-numeric)
    if !IsNumber(TimeoutSec)
        TimeoutSec := "8"
    if !IsNumber(PhraseLimit)
        PhraseLimit := "30"
    if !IsNumber(PauseThreshold)
        PauseThreshold := "2.0"
    if !IsNumber(BufferSec)
        BufferSec := "0.8"
    if !IsNumber(EnergyLevel)
        EnergyLevel := "300"

    ; Persist
    IniWrite(Lang,           CfgFile, "General", "Language")
    IniWrite(TimeoutSec,     CfgFile, "General", "Timeout")
    IniWrite(PhraseLimit,    CfgFile, "General", "PhraseLimit")
    IniWrite(PauseThreshold, CfgFile, "General", "PauseThreshold")
    IniWrite(BufferSec,      CfgFile, "General", "Buffer")
    IniWrite(EnergyLevel,    CfgFile, "General", "EnergyLevel")
    IniWrite(ExcludeChrome,  CfgFile, "General", "ExcludeChrome")
    IniWrite(ExcludeEdge,    CfgFile, "General", "ExcludeEdge")
    IniWrite(ExcludeFirefox, CfgFile, "General", "ExcludeFirefox")
    IniWrite(ExcludeBrave,   CfgFile, "General", "ExcludeBrave")
    IniWrite(ExcludeOpera,   CfgFile, "General", "ExcludeOpera")

    CloseSettings(g)

    ToolTip("تنظیمات ذخیره شد")
    SetTimer((*) => ToolTip(), -1500)
}

ShouldEnableHotkey() {
    try {
        activeProcess := WinGetProcessName("A")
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
    }
    return true
}
