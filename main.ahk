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
global InsertMode     := IniRead(CfgFile, "General", "InsertMode",     "paste")  ; "paste" | "type"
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

; Ensure the Python recorder never outlives this script (Exit / reload / crash),
; otherwise it keeps holding the microphone as an orphan process.
OnExit(ShutdownStream)

; A leftover recorder from a previous hard crash would still hold the mic.
; Only one AHK instance runs (#SingleInstance Force), so any existing
; recorder here is necessarily an orphan — clear it on startup.
KillOrphanRecorders()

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
    global StreamOutFile, StreamStopFile
    global StreamStatusFile, StreamIconState
    global Lang, PauseThreshold, EnergyLevel, BufferSec
    global TimeoutSec, PhraseLimit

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

    SetTimer(StreamPoll, 120)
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

; ── Kill any stray recorder process from a previous crash ────────
KillOrphanRecorders() {
    try {
        query := "SELECT ProcessId, CommandLine FROM Win32_Process "
               . "WHERE Name='pythonw.exe' OR Name='python.exe'"
        for proc in ComObjGet("winmgmts:").ExecQuery(query) {
            cmd := proc.CommandLine
            if (cmd && InStr(cmd, "dictation_stream.py"))
                try ProcessClose(proc.ProcessId)
        }
    }
}

; ── Guarantee the Python recorder dies with this script ──────────
ShutdownStream(*) {
    global StreamPID, StreamStopFile

    ; Ask Python to exit cleanly (releases the microphone)
    try FileAppend("stop", StreamStopFile)

    if StreamPID {
        loop 15 {                 ; up to ~1.5 s for a graceful exit
            if !ProcessExist(StreamPID)
                return
            Sleep(100)
        }
        try ProcessClose(StreamPID)   ; force-kill if it ignored the stop flag
    }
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
    global StreamActive, StreamOutFile, StreamLinesDone, StreamPID, InsertMode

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

    ; Paste into whichever window currently has focus, so dictation follows
    ; the user across applications instead of snapping back to the original.

    ; Insert each new phrase using the configured method.
    for line in newLines {
        if !line
            continue
        if (InsertMode = "type") {
            ; Direct Unicode typing — never touches the clipboard.
            BlockInput("SendAndMouse")
            SendText(line " ")
            BlockInput("Off")
            Sleep(25)
        } else {
            ; Clipboard paste — most reliable across apps (handles RTL well).
            A_Clipboard := line " "
            ClipWait(1)
            BlockInput("SendAndMouse")
            Send("^v")
            Sleep(40)
            BlockInput("Off")
            Sleep(15)
        }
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

    ; Compact single-line rows: short label on the right, small field on the
    ; left. Full help text shows on hover (see HoverCheck), keeping the window
    ; short and uncluttered.

    ; Running y-cursor: each control advances yy, so inserting a field later
    ; doesn't require recomputing every coordinate below it.
    yy := 12

    ; ── Header ──
    g.SetFont("s13 bold c127C71", "Segoe UI")
    g.Add("Text", "x14 y" yy " w392 Center", "Voice-to-Text")
    g.SetFont("s9 norm c888888", "Segoe UI")
    g.Add("Text", "x14 y" (yy + 28) " w392 Center", "تنظیمات تبدیل گفتار به متن")
    g.SetFont("s10 norm c222222", "Segoe UI")
    yy += 60

    ; ── Section: Language ──
    SectionHead(g, "زبان", yy)
    yy += 28
    ddl := g.Add("DropDownList", "x14 y" yy " w392 vLangDDL", LangNames)
    for i, code in LangCodes {
        if (code = Lang) {
            ddl.Choose(i)
            break
        }
    }
    if (ddl.Value = 0)
        ddl.Choose(1)
    yy += 38
    SettingsDivider(g, yy)
    yy += 16

    ; ── Section: Text insertion method ──
    SectionHead(g, "روش درج متن", yy)
    yy += 28
    insDdl := g.Add("DropDownList", "x14 y" yy " w392 vInsertModeDDL", ["کپی/پیست (مطمئن‌تر)", "تایپ مستقیم (بدون درگیری کلیپ‌بورد)"])
    insDdl.Choose((InsertMode = "type") ? 2 : 1)
    yy += 38
    SettingsDivider(g, yy)
    yy += 16

    ; ── Section: Speech timing ──
    SectionHead(g, "زمان‌بندی گفتار", yy)
    yy += 28
    SettingsRow(g, "TimeoutEdit", "TimeoutLbl", "زمان انتظار شروع صحبت  (۰ = نامحدود)", TimeoutSec, yy)
    yy += 32
    SettingsRow(g, "PhraseEdit", "PhraseLbl", "حداکثر مدت یک جمله (ثانیه)", PhraseLimit, yy)
    yy += 32
    SettingsRow(g, "PauseEdit", "PauseLbl", "مکث = پایان جمله (ثانیه)", PauseThreshold, yy)
    yy += 32
    SettingsDivider(g, yy)
    yy += 16

    ; ── Section: Audio ──
    SectionHead(g, "صدا و میکروفون", yy)
    yy += 28
    SettingsRow(g, "BufferEdit", "BufferLbl", "بافر صوتی (ثانیه)", BufferSec, yy)
    yy += 32
    g.Add("Edit", "x14 y" yy " w90 Right vEnergyEdit", EnergyLevel)
    g.Add("Button", "x110 y" (yy - 1) " w56 h25 vTestBtn", "تست").OnEvent("Click", TestMic)
    g.Add("Text", "x176 y" (yy + 4) " w230 Right vEnergyLbl", "حساسیت میکروفون")
    yy += 36
    SettingsDivider(g, yy)
    yy += 16

    ; ── Section: Browser exclusions ──
    SectionHead(g, "غیرفعال کردن Alt + Q در مرورگرها", yy)
    yy += 30
    g.Add("CheckBox", "x14 y" yy " w70 vExcludeChromeChk", "Chrome").Value := (ExcludeChrome = "1") ? 1 : 0
    g.Add("CheckBox", "x+6 yp w58 vExcludeEdgeChk", "Edge").Value := (ExcludeEdge = "1") ? 1 : 0
    g.Add("CheckBox", "x+6 yp w70 vExcludeFirefoxChk", "Firefox").Value := (ExcludeFirefox = "1") ? 1 : 0
    g.Add("CheckBox", "x+6 yp w62 vExcludeBraveChk", "Brave").Value := (ExcludeBrave = "1") ? 1 : 0
    g.Add("CheckBox", "x+6 yp w62 vExcludeOperaChk", "Opera").Value := (ExcludeOpera = "1") ? 1 : 0
    yy += 36

    ; ── Footer ──
    g.SetFont("s8 italic c999999", "Segoe UI")
    g.Add("Text", "x14 y" yy " w392 Center", "Alt + Q  برای شروع / توقف دیکته")
    g.SetFont("s10 norm cDefault", "Segoe UI")
    yy += 24
    g.Add("Button", "x14 y" yy " w392 h34 Default", "ذخیره").OnEvent("Click", SaveSettings)

    ; Start hover-tooltip timer
    HoverActive := true
    HoverLast   := ""
    SetTimer(HoverCheck, 120)

    g.OnEvent("Close", (*) => CloseSettings(g))
    g.Show()
}

; ── Settings layout helpers ─────────────────────────────────────
SectionHead(g, text, y) {
    g.SetFont("s10 bold c127C71", "Segoe UI")
    g.Add("Text", "x14 y" y " w392 Right", text)
    g.SetFont("s10 norm c222222", "Segoe UI")
}

SettingsDivider(g, y) {
    g.Add("Text", "x14 y" y " w392 h1 +0x10")
}

SettingsRow(g, editName, lblName, labelText, value, y) {
    g.Add("Edit", "x14 y" y " w90 Right v" editName, value)
    g.Add("Text", "x112 y" (y + 4) " w294 Right v" lblName, labelText)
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

    MouseGetPos(,, &wHwnd, &cHwnd, 2)   ; flag 2 → cHwnd is the control's HWND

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
        "InsertModeDDL", "روش درج متنِ تشخیص‌داده‌شده در برنامهٔ فعال.`n`n- کپی/پیست: متن از طریق کلیپ‌بورد (Ctrl+V) چسبانده می‌شود. مطمئن‌تر و سریع‌تر و سازگار با اکثر برنامه‌ها، ولی محتوای کلیپ‌بورد شما را بازنویسی می‌کند.`n- تایپ مستقیم: متن کاراکتر‌به‌کاراکتر تایپ می‌شود و کلیپ‌بورد دست‌نخورده می‌ماند، ولی ممکن است در بعضی برنامه‌ها یا با حروف چسبانِ فارسی دقت کمتری داشته باشد.`n`nاگر مشکلی دیدید به حالت کپی/پیست برگردید.",
        "TimeoutEdit", "حداکثر زمانی (به ثانیه) که برنامه پس از فعال شدن (Alt+Q) منتظر می‌ماند تا شما شروع به صحبت کنید.`nاگر در این مدت هیچ صدایی دریافت نشود، ضبط خودکار متوقف می‌شود تا منابع سیستم مصرف نشوند.`nپیشنهاد: ۵ تا ۱۰ ثانیه.",
        "PhraseEdit",  "حداکثر مدت زمان ضبط مداوم یک جمله (به ثانیه).`nبرنامه قبل از رسیدن به این محدودیت، صحبت‌های شما را پردازش و تایپ کرده و سپس بدون وقفه جمله جدیدی را آغاز می‌کند.`nپیشنهاد: ۳۰ ثانیه.",
        "PauseEdit",   "میزان مکث و سکوت شما (به ثانیه) که برنامه آن را به عنوان پایان جمله تلقی می‌کند.`nپس از این مکث، جمله بلافاصله تایپ می‌شود.`n- مقادیر کمتر (مثلا ۱.۰): درج سریع‌تر متن.`n- مقادیر بیشتر (مثلا ۲.۰): فرصت بیشتر برای مکث‌های طبیعی حین صحبت.`nپیشنهاد: ۱.۵ تا ۲.۵ ثانیه.",
        "BufferEdit",  "میزان صوتی (به ثانیه) که از قبل و بعد از شروع گفتار در حافظه نگه داشته می‌شود.`nاین قابلیت از قطع شدن حروف یا کلمات اول (مثل «ب» یا «پ») و کلمات پایانی جملات پیشگیری می‌کند.`nاگر ابتدا یا انتهای جملاتتان ناقص تایپ می‌شود، این مقدار را افزایش دهید.`nپیشنهاد: ۰.۵ تا ۱.۰ ثانیه.",
        "EnergyEdit",  "حداقل آستانه انرژی صدا برای شروع ضبط گفتار.`nصداهای ضعیف‌تر از این مقدار به عنوان نویز محیط نادیده گرفته می‌شوند.`n- مقادیر کمتر: حساسیت بالاتر (مناسب برای محیط ساکت).`n- مقادیر بیشتر: حساسیت کمتر (مناسب برای محیط شلوغ).`nبرای پیدا کردن مقدار ایده آل از دکمه «تست» استفاده کنید.",
        "TestBtn",     "میکروفون را به مدت ۳ ثانیه تست می‌کند و میزان نویز محیط و قدرت صدای شما را نمایش داده و مقدار مناسب حساسیت را پیشنهاد می‌دهد."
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
    global PauseThreshold, EnergyLevel, CfgFile, LangCodes, InsertMode
    global ExcludeChrome, ExcludeEdge, ExcludeFirefox, ExcludeBrave, ExcludeOpera

    g := btn.Gui

    ; Read DDL indexes before Submit hides the controls
    idx := g["LangDDL"].Value
    if (idx > 0 && idx <= LangCodes.Length)
        Lang := LangCodes[idx]
    InsertMode := (g["InsertModeDDL"].Value = 2) ? "type" : "paste"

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
    IniWrite(InsertMode,     CfgFile, "General", "InsertMode")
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
