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
global DynamicEnergy  := IniRead(CfgFile, "General", "DynamicEnergy",  "1")
global SettingsWin    := ""
global HoverActive    := false
global HoverLast      := ""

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

iconPath := A_ScriptDir "\icon.ico"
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
!q:: {
    ; Immediately cancel the Windows Alt-menu activation
    Send("{Blind}{vkE8}")

    ; ── 1. Remember the currently focused window and control ──
    hwnd := 0
    ctrlHwnd := 0
    try hwnd := WinGetID("A")
    if hwnd {
        try ctrlHwnd := ControlGetFocus("ahk_id " hwnd)
    }

    ; ── 2. "Recording" beep ──
    SoundBeep(750, 200)

    ; ── 3. Run dictation.py (wait for it to finish) ──
    dynFlag := (DynamicEnergy = "1") ? " --dynamic-energy" : ""
    RunWait(
        'pythonw "' A_ScriptDir '\dictation.py"'
        . ' --lang "'            Lang            '"'
        . ' --timeout '          TimeoutSec
        . ' --phrase-limit '     PhraseLimit
        . ' --pause-threshold '  PauseThreshold
        . ' --energy-threshold ' EnergyLevel
        . dynFlag,
        A_ScriptDir, "Hide")

    ; ── 4. "Done" beep ──
    SoundBeep(1000, 150)

    ; ── 5. Forcefully restore focus to original window + control ──
    if hwnd {
        try {
            DllCall("SetForegroundWindow", "Ptr", hwnd)
            WinActivate("ahk_id " hwnd)
            WinWaitActive("ahk_id " hwnd,, 2)
            if ctrlHwnd
                ControlFocus(ctrlHwnd, "ahk_id " hwnd)
        }
    }

    ; ── 6. Paste (block input briefly to prevent interference) ──
    Sleep(100)
    BlockInput("SendAndMouse")
    Send("^v")
    Sleep(50)
    BlockInput("Off")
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
    ddl := g.Add("DropDownList", "w260 vLangDDL", LangNames)
    for i, code in LangCodes {
        if (code = Lang) {
            ddl.Choose(i)
            break
        }
    }
    if (ddl.Value = 0)
        ddl.Choose(1)

    ; ── Timeout ──
    g.Add("Text",, "زمان انتظار برای شروع صحبت (ثانیه):")
    g.Add("Edit", "w260 vTimeoutEdit", TimeoutSec)

    ; ── Phrase limit ──
    g.Add("Text",, "حداکثر مدت ضبط یک جمله (ثانیه):")
    g.Add("Edit", "w260 vPhraseEdit", PhraseLimit)

    ; ── Pause threshold ──
    g.Add("Text",, "مکث = پایان جمله (ثانیه):")
    g.Add("Edit", "w260 vPauseEdit", PauseThreshold)

    ; ── Energy threshold ──
    g.Add("Text",, "حساسیت میکروفون:")
    g.Add("Edit", "w200 vEnergyEdit", EnergyLevel)
    g.Add("Button", "x+6 yp w48 vTestBtn", "تست").OnEvent("Click", TestMic)

    ; ── Dynamic energy toggle ──
    chk := g.Add("CheckBox", "xm w260 vDynChk", "تنظیم خودکار حساسیت میکروفون")
    chk.Value := (DynamicEnergy = "1") ? 1 : 0

    ; ── Hotkey reminder ──
    g.SetFont("s8 italic cGray")
    g.Add("Text", "w260 Center", "Alt + Q  برای دیکته")
    g.SetFont("s10 norm", "Segoe UI")

    ; ── Save button ──
    g.Add("Button", "xm w260 Default", "ذخیره").OnEvent("Click", SaveSettings)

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
        "LangDDL",     "زبان تشخیص گفتار را انتخاب کنید.`nفارسی = fa-IR | انگلیسی = en-US",
        "TimeoutEdit", "پس از فشردن Alt+Q، چند ثانیه منتظر شروع صحبت بماند؟`nاگر در این مدت صدایی نیاید، لغو می‌شود.`nپیشنهاد: ۵ تا ۱۰",
        "PhraseEdit",  "حداکثر مدت ضبط یک جمله (ثانیه).`nاگر بیشتر از این صحبت کنید، ضبط قطع می‌شود.`nپیشنهاد: ۳۰",
        "PauseEdit",   "چند ثانیه سکوت = پایان جمله.`nکوتاه‌تر: سریع‌تر قطع می‌کند.`nبلندتر: صبر بیشتری برای مکث طبیعی.`nپیشنهاد: ۱ تا ۲",
        "EnergyEdit",  "حساسیت میکروفون (عدد انرژی).`nکمتر = حساس‌تر | بیشتر = فقط صداهای بلند.`nروی دکمه تست کلیک کنید تا مقدار ایده‌آل را بیابید.",
        "TestBtn",     "میکروفون را ۳ ثانیه تست می‌کند و مقدار انرژی صدای شما را نشان می‌دهد.",
        "DynChk",      "اگر فعال باشد، حساسیت میکروفون به‌طور خودکار تنظیم می‌شود.`nدر اکثر موارد بهتر است فعال بماند."
    )

    if tips.Has(name)
        ToolTip(tips[name])
    else
        ToolTip()
}

; ── Microphone energy test ──────────────────────────────────────
TestMic(btn, *) {
    g := btn.Gui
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
    global SettingsWin, Lang, TimeoutSec, PhraseLimit
    global PauseThreshold, EnergyLevel, DynamicEnergy, CfgFile, LangCodes

    g := btn.Gui

    ; Read DDL index before Submit hides the controls
    idx := g["LangDDL"].Value
    if (idx > 0 && idx <= LangCodes.Length)
        Lang := LangCodes[idx]

    saved := g.Submit()

    TimeoutSec     := saved.TimeoutEdit
    PhraseLimit    := saved.PhraseEdit
    PauseThreshold := saved.PauseEdit
    EnergyLevel    := saved.EnergyEdit
    DynamicEnergy  := saved.DynChk ? "1" : "0"

    ; Validate (fall back to defaults if non-numeric)
    if !IsNumber(TimeoutSec)
        TimeoutSec := "8"
    if !IsNumber(PhraseLimit)
        PhraseLimit := "30"
    if !IsNumber(PauseThreshold)
        PauseThreshold := "2.0"
    if !IsNumber(EnergyLevel)
        EnergyLevel := "300"

    ; Persist
    IniWrite(Lang,           CfgFile, "General", "Language")
    IniWrite(TimeoutSec,     CfgFile, "General", "Timeout")
    IniWrite(PhraseLimit,    CfgFile, "General", "PhraseLimit")
    IniWrite(PauseThreshold, CfgFile, "General", "PauseThreshold")
    IniWrite(EnergyLevel,    CfgFile, "General", "EnergyLevel")
    IniWrite(DynamicEnergy,  CfgFile, "General", "DynamicEnergy")

    CloseSettings(g)

    ToolTip("تنظیمات ذخیره شد")
    SetTimer((*) => ToolTip(), -1500)
}
