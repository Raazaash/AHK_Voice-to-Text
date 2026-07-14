# طرح پیاده‌سازی تایپ صوتی آفلاین فارسی با Sherpa-ONNX و Shenava-Rizeh-v1.0

این مستند طرح و نقشه‌راه پیاده‌سازی تشخیص گفتار آفلاین (تشخیص گفتار محلی بدون نیاز به اینترنت) را به عنوان یک گزینه‌ جایگزین (Option) برای وب‌سرویس گوگل در برنامه فعلی ارائه می‌دهد. 

لینک مدل مورد استفاده:
[Reza2kn/Shenava-Rizeh-v1.0-sherpa-onnx](https://huggingface.co/Reza2kn/Shenava-Rizeh-v1.0-sherpa-onnx/tree/main)

---

## ۱. پیش‌نیازها و دانلود فایل‌های مدل

برای اجرای آفلاین به کتابخانه `sherpa-onnx` و فایل‌های مدل نیاز داریم.

### نصب کتابخانه‌ها
کتابخانه‌های زیر را از طریق خط فرمان در ویندوز نصب کنید:
```bash
pip install sherpa-onnx numpy
```

### دانلود فایل‌های مدل
به [لینک مخزن مدل در Hugging Face](https://huggingface.co/Reza2kn/Shenava-Rizeh-v1.0-sherpa-onnx/tree/main) مراجعه کرده و فایل‌های زیر را دانلود کنید:
1. `model.onnx` (حجم تقریبی ۱۲۸ مگابایت)
2. `tokens.txt` (شامل لغات و حروف الفبا)
3. `persian_itn.py` (اختیاری - برای تبدیل اعداد حروف الفبا به رقم، مثلاً تبدیل "هشت" به "۸")

یک پوشه جدید به نام `models` در پوشه برنامه بسازید و فایل‌ها را به صورت زیر قرار دهید:
```text
AHK_Voice-to-Text/
├── models/
│   └── shenava-rizeh/
│       ├── model.onnx
│       ├── tokens.txt
│       └── persian_itn.py
├── settings.ini
├── main.ahk
└── dictation_stream.py
```

---

## ۲. تنظیمات برنامه (settings.ini)

یک پارامتر جدید به نام `OfflineMode` در بخش `[General]` در [settings.ini](file:///d:/Apps/_Other_Tools/AHK_Voice-to-Text/settings.ini) اضافه می‌کنیم:

```ini
[General]
...
OfflineMode=0
```
* مقدار `0`: استفاده از وب‌سرویس گوگل (وضعیت پیش‌فرض فعلی با نیاز به اینترنت).
* مقدار `1`: استفاده از موتور آفلاین Sherpa-ONNX (بدون نیاز به اینترنت).

---

## ۳. تغییرات در کد AutoHotkey (main.ahk)

فایل [main.ahk](file:///d:/Apps/_Other_Tools/AHK_Voice-to-Text/main.ahk) باید متغیر جدید را از تنظیمات بخواند و آن را به عنوان یک آرگومان خط فرمان به اسکریپت پایتون منتقل کند.

### بخش خواندن تنظیمات
تغییر خط مربوطه در ابتدای برنامه برای خواندن متغیر جدید:
```autohotkey
global OfflineMode := IniRead(CfgFile, "General", "OfflineMode", "0")
```

### بخش اجرای پایتون (تابع StartStreaming)
آرگومان `--offline-mode` را به دستور اجرای فرآیند پایتون اضافه می‌کنیم:
```autohotkey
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
            . ' --idle-timeout '     IdleTimeoutSec
            . ' --phrase-limit '     PhraseLimit
            . ' --voice-filter '     VoiceFilter
            . ' --offline-mode '     OfflineMode, ; <--- اضافه کردن متغیر جدید
            A_ScriptDir, "Hide", &StreamPID)
```

---

## ۴. تغییرات در اسکریپت پایتون (dictation_stream.py)

تغییرات اصلی در فایل [dictation_stream.py](file:///d:/Apps/_Other_Tools/AHK_Voice-to-Text/dictation_stream.py) اتفاق می‌افتد. ساختار فعلی برنامه صدا را ضبط کرده و به صورت یک بسته صوتی به تردِ `recognition_worker` می‌فرستد تا پردازش شود. ما فقط فرآیند تشخیص ترد را در صورت فعال بودن حالت آفلاین تغییر می‌دهیم.

### الف) افزودن آرگومان خط فرمان
در تابع `main` در خطوط ورودی آرگومان‌ها:
```python
parser.add_argument("--offline-mode",     type=str, default="0")
```

### ب) ساخت کلاس تشخیص گفتار آفلاین
یک متد یا کلاس برای بارگذاری مدل در ابتدای برنامه پایتون تعریف می‌کنیم:
```python
def init_sherpa_recognizer(model_dir):
    import os
    import sherpa_onnx
    
    model_path = os.path.join(model_dir, "model.onnx")
    tokens_path = os.path.join(model_dir, "tokens.txt")
    
    if not os.path.exists(model_path) or not os.path.exists(tokens_path):
        raise FileNotFoundError(f"Model files not found in {model_dir}")
        
    config = sherpa_onnx.OnlineRecognizerConfig(
        ctc=sherpa_onnx.OnlineCtcModelConfig(
            model=model_path,
        ),
        tokens=tokens_path,
        num_threads=2,
        sample_rate=16000,
        feature_extractor=sherpa_onnx.OnlineFeatureExtractorConfig(
            sampling_rate=16000,
            feature_dim=80
        ),
    )
    return sherpa_onnx.OnlineRecognizer(config)
```

### ج) به‌روزرسانی بخش تشخیص گفتار (recognition_worker)
در داخل تابع `recognition_worker()`، اگر حالت آفلاین فعال بود، به جای فراخوانی وب‌سرویس گوگل، داده‌های صوتی را به فرمت Float32 تبدیل کرده و به مدل local ارسال می‌کنیم:

```python
    # در صورت فعال بودن آفلاین، ردیاب آفلاین را خارج از حلقه بسازید
    offline_recognizer = None
    if args.offline_mode == "1":
        model_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "models", "shenava-rizeh")
        try:
            offline_recognizer = init_sherpa_recognizer(model_dir)
            logging.info("Offline Sherpa-ONNX model loaded successfully.")
        except Exception as e:
            logging.error(f"Failed to load offline model: {e}")
            # بازگشت به حالت آنلاین در صورت بروز خطا
            args.offline_mode = "0"

    def recognition_worker():
        import numpy as np
        while True:
            audio = recog_queue.get()
            if audio is None:
                break
            try:
                if args.offline_mode == "1" and offline_recognizer is not None:
                    # ۱. استخراج اطلاعات خام صوتی ۱۶ بیتی با فرکانس ۱۶ کیلوهرتز
                    pcm_bytes = audio.get_raw_data(convert_rate=16000, convert_width=2)
                    
                    # ۲. تبدیل بایت‌ها به آرایه عددی float32 نرمالایز شده بین -1 و 1
                    samples = np.frombuffer(pcm_bytes, dtype=np.int16).astype(np.float32) / 32768.0
                    
                    # ۳. ایجاد استریم پردازشی و ارسال فرکانس‌ها به مدل
                    stream = offline_recognizer.create_stream()
                    stream.accept_waveform(16000, samples)
                    stream.input_finished()
                    
                    # ۴. رمزگشایی صوتی آفلاین
                    while offline_recognizer.is_ready(stream):
                        offline_recognizer.decode_stream(stream)
                    text = offline_recognizer.get_result(stream).text.strip()
                    
                    # ۵. نرمال‌سازی اعداد در صورت وجود کتابخانه کمکی persian_itn
                    try:
                        from models.shenava_rizeh.persian_itn import text_to_digit
                        text = text_to_digit(text)
                    except ImportError:
                        pass
                else:
                    # حالت پیش‌فرض گوگل در صورت عدم تنظیم یا فعال نبودن آفلاین
                    text = recognizer.recognize_google(audio, language=args.lang)
                
                if text:
                    with open(args.output, "a", encoding="utf-8") as f:
                        f.write(text + "\n")
                        f.flush()
            except sr.UnknownValueError:
                pass
            except Exception as e:
                logging.exception("Recognition failed")
```

---

## ۵. مزایا و موارد قابل توجه

* **حفظ معماری فعلی:** با این روش، هیچ تغییری در مکانیزم ضبط صدا، مدیریت تردها و تعامل با اسکریپت AutoHotkey ایجاد نمی‌شود. فقط بخش تبدیل صوت به متن در پایتون از آنلاین (گوگل) به محلی (Sherpa) سوئیچ می‌کند.
* **خطای احتمالی لود نشدن:** در صورتی که فایل‌های مدل وجود نداشته باشند یا کتابخانه نصب نشده باشد، برنامه به صورت خودکار خطا را ثبت کرده و بدون متوقف شدن، به عنوان جایگزین امن به وب‌سرویس گوگل باز می‌گردد (Fall-back).
* **تبدیل اعداد:** از آنجا که مدل‌های FastConformer کلمات عددی را به صورت حروف می‌نویسند (مثلا "یکصد و چهل")، اسکریپت کمکی `persian_itn.py` کمک می‌کند کلمات به ارقام تبدیل شوند تا تایپ کردن آن‌ها خواناتر باشد.
