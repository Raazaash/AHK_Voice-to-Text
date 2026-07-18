#Requires AutoHotkey v2.0
#SingleInstance Force
Persistent

; Ensure necessary directories exist
if !DirExist(A_ScriptDir "\data")
    DirCreate(A_ScriptDir "\data")

; ══════════════════════════════════════════════════════════════════
;  Configuration  (persisted in settings.ini next to this script)
; ══════════════════════════════════════════════════════════════════
global CfgFile        := A_ScriptDir "\settings.ini"
global Lang           := IniRead(CfgFile, "General", "Language",       "fa-IR")
global OfflineMode    := IniRead(CfgFile, "General", "OfflineMode",    "0")
global TimeoutSec     := IniRead(CfgFile, "General", "Timeout",        "8")
global IdleTimeoutSec := IniRead(CfgFile, "General", "IdleTimeout",    "0")
global PhraseLimit    := IniRead(CfgFile, "General", "PhraseLimit",    "30")
global VoiceFilter    := IniRead(CfgFile, "General", "VoiceFilter",    "0")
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

iconPath := A_ScriptDir "\assets\icon-off.ico"
if FileExist(iconPath)
    TraySetIcon(iconPath)

A_TrayMenu.Delete()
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
    global TimeoutSec, PhraseLimit, OfflineMode

    ; Clean slate
    try FileDelete(StreamOutFile)
    try FileDelete(StreamStopFile)
    try FileDelete(StreamStatusFile)
    StreamLinesDone := 0
    StreamStartTime := A_TickCount

    ; Launch Python streaming process
    try {
        Run(
            'pythonw "' A_ScriptDir '\src\dictation_stream.py"'
            . ' --output "'        StreamOutFile   '"'
            . ' --stop-flag "'     StreamStopFile  '"'
            . ' --status-flag "'   StreamStatusFile '"'
            . ' --lang "'          Lang            '"'
            . ' --pause-threshold '  PauseThreshold
            . ' --energy-threshold ' EnergyLevel
            . ' --buffer '           BufferSec
            . ' --timeout '          TimeoutSec
            . ' --idle-timeout '     IdleTimeoutSec
            . ' --phrase-limit '     PhraseLimit
            . ' --voice-filter '     VoiceFilter
            . ' --offline-mode '     OfflineMode,
            A_ScriptDir, "Hide", &StreamPID)
    } catch Error {
        MsgBox("خطا: پایتون (pythonw) در سیستم شما پیدا نشد.`nلطفاً مطمئن شوید که پایتون نصب است و تیک 'Add to PATH' را در هنگام نصب زده‌اید.", "خطای پیش‌نیاز", "IconX")
        return
    }

    StreamActive := true
    A_IconTip := "در حال ضبط...  (Alt+Q برای توقف)"
    StreamIconState := "idle"
    iconIdlePath := A_ScriptDir "\assets\icon-idle.ico"
    if FileExist(iconIdlePath)
        TraySetIcon(iconIdlePath, , true)
    SoundBeep(750, 200)

    SetTimer(StreamPoll, 120)
    SetTimer(StreamIconPoll, 120)
}

StopStreaming() {
    global StreamStopFile, StreamIconState
    
    ; Signal Python to stop capturing audio and start shutting down.
    ; Python will process the remaining queue (up to 10s) and then exit natively.
    try FileAppend("stop", StreamStopFile)

    A_IconTip := "در حال پردازش جملات آخر..."
    StreamIconState := "stopping"
    iconIdlePath := A_ScriptDir "\assets\icon-idle.ico"
    if FileExist(iconIdlePath)
        TraySetIcon(iconIdlePath, , true)
    SoundBeep(1000, 150)
    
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
    iconFile := A_ScriptDir "\assets\icon-" desired ".ico"
    if FileExist(iconFile)
        TraySetIcon(iconFile, , true)
}

StreamPoll(force := false) {
    global StreamActive, StreamOutFile, StreamLinesDone, StreamPID, InsertMode

    if !StreamActive && !force
        return

    ; Python died naturally (finished queue) or unexpectedly?
    if !force && !ProcessExist(StreamPID) {
        StreamPoll(true) ; Read any final text before shutting down
        
        global StreamIconState, StreamStartTime
        
        if (A_TickCount - StreamStartTime < 1500) {
            MsgBox("خطا: برنامه فوراً بسته شد.`nممکن است میکروفون متصل نباشد، دسترسی آن در ویندوز بسته باشد، یا خطای داخلی در پایتون رخ داده باشد.", "خطای دسترسی میکروفون", "IconX")
        }
        
        StreamActive := false
        SetTimer(StreamPoll, 0)
        SetTimer(StreamIconPoll, 0)
        
        A_IconTip := "Voice-to-Text  (Alt+Q)"
        StreamIconState := ""
        iconOffPath := A_ScriptDir "\assets\icon-off.ico"
        if FileExist(iconOffPath)
            TraySetIcon(iconOffPath, , true)
            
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
    if lines.Length > 0
        lines.Pop()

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
            
        AppendHistory(line)
        
        if (InsertMode = "type") {
            ; Direct Unicode typing — never touches the clipboard.
            BlockInput("SendAndMouse")
            SendText(line " ")
            BlockInput("Off")
            Sleep(25)
        } else {
            ; Clipboard paste — most reliable across apps (handles RTL well).
            ClipBackup := ClipboardAll()
            A_Clipboard := ""
            A_Clipboard := line " "
            if ClipWait(1, 1) {
                BlockInput("SendAndMouse")
                Send("^{vk56}") ; vk56 is 'v'
                Sleep(40)
                BlockInput("Off")
                Sleep(15)
            }
            A_Clipboard := ClipBackup
            ClipBackup := ""
        }
    }
}

; ══════════════════════════════════════════════════════════════════
;  Settings GUI
; ══════════════════════════════════════════════════════════════════
OpenSettings(*) {
    global SettingsWin, HoverActive, HoverLast, StreamActive, OfflineMode
    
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
    SectionHead(g, "زبان و حالت تشخیص گفتار", yy)
    yy += 28
    ddl := g.Add("DropDownList", "x14 y" yy " w230 vLangDDL", LangNames)
    for i, code in LangCodes {
        if (code = Lang) {
            ddl.Choose(i)
            break
        }
    }
    if (ddl.Value = 0)
        ddl.Choose(1)
    OfflineChk := g.Add("Checkbox", "x254 y" (yy+2) " w152 Right vOfflineChk Checked" OfflineMode, "حالت آفلاین (فارسی)")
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
    SectionHead(g, "خاموش شدن خودکار", yy)
    yy += 28
    SettingsRow(g, "TimeoutEdit", "TimeoutLbl", "خاموش شدن میکروفون اگر در ابتدا حرفی نزنید (ثانیه)", TimeoutSec, yy)
    yy += 32
    SettingsRow(g, "IdleTimeoutEdit", "IdleTimeoutLbl", "خاموش شدن میکروفون در صورت مکث طولانی (ثانیه)", IdleTimeoutSec, yy)
    yy += 40
    
    SectionHead(g, "فیلتر هوشمند صدا (Voiceprint)", yy)
    yy += 28
    TrainBtn := g.Add("Button", "x14 y" yy " w90 h24", "آموزش صدا")
    TrainBtn.OnEvent("Click", TrainVoiceProfile)
    TestVoiceBtn := g.Add("Button", "x110 y" yy " w90 h24", "تست فیلتر")
    TestVoiceBtn.OnEvent("Click", TestVoiceProfile)
    VoiceFilterChk := g.Add("Checkbox", "x210 y" (yy+2) " w196 Right vVoiceFilterChk Checked" VoiceFilter, "فقط صدای من را بشناس")
    yy += 40
    
    SectionHead(g, "زمان‌بندی جملات", yy)
    yy += 28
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
        "TimeoutEdit", "مخصوص لحظه روشن کردن:`nوقتی با میانبر Alt+Q میکروفون را روشن می‌کنید، اگر تا این مدت (به ثانیه) اصلاً حرفی نزنید میکروفون خاموش می‌شود تا منابع سیستم هدر نرود.`n(برای غیرفعال کردن عدد 0 را وارد کنید)`nپیشنهاد: 5 تا 8 ثانیه",
        "IdleTimeoutEdit", "مخصوص حین کار:`nوقتی در حال تایپ صوتیِ یک متن هستید، اگر برای فکر کردن بیش از این مدت (به ثانیه) کاملاً سکوت کنید، میکروفون خاموش می‌شود.`n(برای غیرفعال کردن عدد 0 را وارد کنید)`nپیشنهاد: 20 تا 30 ثانیه",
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
    
    trainGui := Gui("+AlwaysOnTop -MaximizeBox -MinimizeBox +Owner" SettingsWin.Hwnd, "آموزش صدای شما")
    trainGui.SetFont("s10", "Segoe UI")
    
    trainGui.Add("Text", "w280 Center x10 y15", "لطفاً در میکروفون صحبت کنید (مثلاً متنی را بخوانید).")
    lblTime := trainGui.Add("Text", "w280 Center cRed y+15 x10", "زمان باقی‌مانده: 15 ثانیه")
    lblTime.SetFont("s11 bold")
    
    trainGui.Add("Text", "w280 x10 y+20", "میزان بلندی صدا:")
    prog := trainGui.Add("Progress", "w280 h20 c00A2ED BackgroundE6E6E6 x10 y+5", 0)
    
    trainGui.Show("w300 h150")
    
    tempFile := A_Temp "\vtt_train_out.txt"
    try FileDelete(tempFile)
    
    cmd := A_ComSpec ' /c ""python" "' A_ScriptDir '\scripts\train_voice.py" --energy-threshold ' EnergyLevel ' > "' tempFile '" 2>&1"'
    Run(cmd, A_ScriptDir, "Hide", &TrainPID)
    
    fileObj := ""
    loop 20 {
        try fileObj := FileOpen(tempFile, "r-d", "UTF-8")
        if fileObj
            break
        Sleep(100)
    }
    
    success := false
    errMsg := ""
    
    if fileObj {
        while ProcessExist(TrainPID) || !fileObj.AtEOF {
            line := Trim(fileObj.ReadLine())
            if !line {
                Sleep(50)
                continue
            }
            
            if RegExMatch(line, "STATUS:(\d+),(\d+)", &m) {
                energy := Integer(m[1])
                remain := Integer(m[2])
                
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
        fileObj.Close()
    } else {
        errMsg := "خطا در باز کردن فایل موقت."
    }
    
    trainGui.Destroy()
    ctrl.Enabled := true
    SettingsWin.Opt("-Disabled")
    
    if success {
        MsgBox("آموزش با موفقیت انجام شد!`nپروفایل صوتی شما برای فیلتر کردن سایر صداها ایجاد شد.", "موفقیت", "Iconi")
    } else {
        if !errMsg
            errMsg := "خطای ناشناخته در اجرای پایتون."
        MsgBox("خطا در آموزش صدا:`n`n" errMsg, "خطا", "IconX")
    }
}

TestVoiceProfile(ctrl, *) {
    global SettingsWin
    SettingsWin.Opt("+OwnDialogs")
    
    if !FileExist(A_ScriptDir "\data\voice_profile.pkl") {
        MsgBox("پروفایل صوتی پیدا نشد! لطفاً ابتدا روی دکمه «آموزش صدا» کلیک کنید.", "خطا", "IconX")
        return
    }
    
    SettingsWin.Opt("+Disabled")
    ctrl.Enabled := false
    
    testGui := Gui("+AlwaysOnTop -MaximizeBox -MinimizeBox +Owner" SettingsWin.Hwnd, "تست فیلتر هوشمند")
    testGui.SetFont("s10", "Segoe UI")
    testGui.Add("Text", "w280 Center x10 y15", "لطفاً چند ثانیه صحبت کنید تا تطابق آن بررسی شود.")
    lblTime := testGui.Add("Text", "w280 Center cBlue y+15 x10", "در حال گوش دادن (لطفاً صحبت کنید)...")
    lblTime.SetFont("s11 bold")
    testGui.Show("w300 h100")
    
    tempFile := A_Temp "\vtt_test_voice_out.txt"
    try FileDelete(tempFile)
    
    global EnergyLevel
    cmd := A_ComSpec ' /c ""python" "' A_ScriptDir '\scripts\test_voice.py" --energy-threshold ' EnergyLevel ' > "' tempFile '" 2>&1"'
    RunWait(cmd, A_ScriptDir, "Hide")
    
    testGui.Destroy()
    ctrl.Enabled := true
    SettingsWin.Opt("-Disabled")
    
    result := ""
    if FileExist(tempFile)
        result := FileRead(tempFile, "UTF-8")
        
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
    
    ; Convert GMM log-likelihood score to an intuitive percentage
    ; We map the threshold to exactly 50%.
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
    global PauseThreshold, EnergyLevel, CfgFile, LangCodes, InsertMode, VoiceFilter
    global ExcludeChrome, ExcludeEdge, ExcludeFirefox, ExcludeBrave, ExcludeOpera

    g := btn.Gui
    g.Opt("+OwnDialogs")
    idx := g["LangDDL"].Value
    if (idx > 0 && idx <= LangCodes.Length)
        Lang := LangCodes[idx]
    InsertMode := (g["InsertModeDDL"].Value = 2) ? "type" : "paste"

    saved := g.Submit()
    
    OfflineMode    := saved.OfflineChk ? "1" : "0"
    TimeoutSec     := saved.TimeoutEdit
    IdleTimeoutSec := saved.IdleTimeoutEdit
    PhraseLimit    := saved.PhraseEdit
    PauseThreshold := saved.PauseEdit
    BufferSec      := saved.BufferEdit
    EnergyLevel    := saved.EnergyEdit
    VoiceFilter    := saved.VoiceFilterChk ? "1" : "0"
    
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
    IniWrite(Lang,           CfgFile, "General", "Language")
    IniWrite(OfflineMode,    CfgFile, "General", "OfflineMode")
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
    historyFile := A_ScriptDir "\data\history.txt"
    lines := []
    if FileExist(historyFile)
        lines := StrSplit(Trim(FileRead(historyFile, "UTF-8")), "`n", "`r")
    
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
        try {
            HistoryWin.Show()
            return
        }
    }
    
    HistoryWin := Gui("+AlwaysOnTop -MaximizeBox -MinimizeBox", "۲۰ تایپ صوتی اخیر")
    HistoryWin.SetFont("s10", "Segoe UI")
    HistoryWin.BackColor := "FFFFFF"
    
    historyFile := A_ScriptDir "\data\history.txt"
    histText := ""
    if FileExist(historyFile)
        histText := Trim(FileRead(historyFile, "UTF-8"), "`n`r")
    if histText = ""
        histText := "تاریخچه‌ای وجود ندارد."
        
    HistoryWin.Add("Edit", "w400 h300 ReadOnly Right", histText)
    HistoryWin.Show()
}
