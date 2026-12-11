# Voice-to-Text for Windows (AutoHotkey & Python)

A high-performance, intelligent continuous speech-to-text dictation utility for Windows. The application sits unobtrusively in the system tray, responds to a global hotkey (`Alt + Q`), captures voice input from the microphone, transcribes it, and automatically inserts the text into the active window.

It features both **online transcription** (using the Google Speech API) and **fully offline transcription** (running a local Sherpa-ONNX model, optimized for Persian speech with `Shenava-Rizeh`). Additionally, it includes an integrated **Gaussian Mixture Model (GMM) voice filter** to authenticate the speaker's voice, preventing background conversations and other voices from hijacking your input.

---

## 🌟 Key Features

*   **Global Hotkey Control**: Press `Alt + Q` to instantly toggle recording on/off.
*   **Dual Mode Operation**:
    *   **Online Mode**: Uses the Google Speech API for broad multi-language support (requires internet).
    *   **Offline Mode**: Uses a local `sherpa-onnx` runtime with the `Shenava-Rizeh` model for private, local transcription (no internet required).
*   **Speaker Verification (Voice Filter)**: Trains on a 15-second sample of your voice, building a GMM profile to isolate and accept only your voice while ignoring background speech.
*   **Smart Automation**:
    *   Automatically types or pastes transcribed text directly into the cursor position.
    *   Prevents accidental dictation in excluded applications (e.g., specific browsers).
*   **Tray Integration & Lifecycle Management**: Beautiful tray status icons (Idle, Recording, Processing, Off) with automated background process cleanup to avoid microphone locks.

---

## ⚙️ Architecture & IPC

This project utilizes a decoupled architecture, combining the desktop automation strengths of **AutoHotkey v2** with the machine learning and audio processing capabilities of **Python**.

```text
[AutoHotkey main.ahk]
       │
       ├─► (Spawns background) ──► [Python dictation_stream.py]
       │                                     │
       │                                     ├─► [PyAudio Microphone Capture]
       │                                     ├─► [MFCC Feature Extraction]
       │                                     ├─► [GMM Speaker Verification]
       │                                     └─► [Google Speech API / Sherpa-ONNX]
       │                                                 │
       ◄─ (Polls status & output files) ◄────────────────┘
       │
       └─► [Active Application Window (Pasted/Typed Text)]
```

### Communication Protocol
Rather than binding socket ports (which can trigger firewall warnings and port conflicts), AutoHotkey and Python communicate via a lightweight, file-based IPC:
1.  **Status Signaling**: Python writes speaking status (`0` or `1`) to a temporary status file. AHK polls this file to update the tray icon state.
2.  **Transcription Pipe**: As phrases are recognized, Python appends them to a temporary output file. AHK monitors this file, extracts new lines, and injects them into the active window using the clipboard or keystroke emulation.
3.  **Command Pipe**: When the user stops dictation, AHK writes a stop flag. Python reads the flag, finishes transcribing queued audio, and shuts down cleanly.

---

## 📂 File Structure

*   `main.ahk`: AutoHotkey wrapper managing hotkeys, tray icon, settings GUI, process lifecycle, and IPC polling.
*   `dictation_stream.py`: Python daemon capturing mic input, running GMM speaker verification, and handling transcription.
*   `train_voice.py`: Interactive script that records a 15-second sample of the user's voice to train and save a GMM profile (`voice_profile.pkl`).
*   `test_voice.py` / `test_energy.py`: Helper scripts to calibrate microphone energy thresholds and verify the GMM model.
*   `requirements.txt`: Python package dependencies.
*   `settings.ini.example`: Example configuration template showing default settings.

---

## 🚀 Installation & Setup

### Prerequisites
*   **AutoHotkey v2.0+**
*   **Python 3.9+** (Make sure to check "Add Python to PATH" during installation)

### 1. Clone & Install Dependencies
Clone the repository and install the required Python packages:
```bash
pip install -r requirements.txt
```

*Note: `pyaudio` may require C++ build tools on Windows. If installation fails, download the precompiled `.whl` file from unofficial sources or install using `pip install pipwin` then `pipwin install pyaudio`.*

### 2. Configure Google Cloud / Gemini API (.env)
Place a `.env` file in the project root containing your Google Cloud / Gemini credentials:
```env
GEMINI_API_KEY=your_api_key_here
GEMINI_TRANSCRIBE_MODEL=gemini-3.5-transcribe
GEMINI_CUSTOM_ENDPOINT=
```
When configured, the application uses Google's modern Gemini Interactions API for fast, resilient transcription with automatic fallback to standard speech recognition.

### 3. (Optional) Set up Offline Mode
To run fully local, offline dictation for Persian:
1.  Go to the [Reza2kn/Shenava-Rizeh-v1.0-sherpa-onnx](https://huggingface.co/Reza2kn/Shenava-Rizeh-v1.0-sherpa-onnx/tree/main) Hugging Face repository.
2.  Download `model.onnx`, `tokens.txt`, and `persian_itn.py`.
3.  Create a folder named `models/shenava-rizeh/` in the root of the project.
4.  Move the downloaded files into that folder:
    ```text
    AHK_Voice-to-Text/
    └── models/
        └── shenava-rizeh/
            ├── model.onnx
            ├── tokens.txt
            └── persian_itn.py
    ```
5.  In the settings window (or `settings.ini`), set `OfflineMode=1`.

---

## 🛠️ Usage

1.  Double-click `main.ahk` to launch the application.
2.  **Alt + Q**: Toggle recording on/off.
3.  **Right-click Tray Icon**:
    *   **Settings (تنظیمات)**: Configure thresholds, modes, excluded browsers, and input style (paste/type).
    *   **History (تاریخچه)**: View recently transcribed texts.
    *   **Train Voice (آموزش صدا)**: Click to record your voice for 15 seconds to set up the voice filter.

---

## 💡 Technical Highlights (For Resume)

*   **Asynchronous Multi-Process Pipeline**: Spawns non-blocking background workers (`pythonw.exe`) to execute heavy tasks like audio recording and ML inference, keeping the AHK thread highly responsive.
*   **Process Lifecycle Management**: Implements a robust process-killing mechanism (`KillOrphanRecorders`) in AHK to clean up orphaned Python processes from prior crashes, preventing microphone lock resource issues.
*   **Applied Machine Learning on the Edge**: Integrates Mel-Frequency Cepstral Coefficients (MFCC) feature extraction and Gaussian Mixture Model (GMM) scoring locally to build a custom biometric speaker filter.
*   **Local ONNX Runtime Deployment**: Deploys a Transformer-based speech-to-text model on the local CPU using ONNX Runtime for low-latency, private, and offline speech recognition.

---

## 📄 License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
