"""
Persian Voice-to-Text Dictation
Records from the default microphone, sends audio to Google Web Speech API (fa-IR),
and copies the recognised text to the clipboard. Exits immediately after.
"""

import sys

try:
    import speech_recognition as sr
    import pyperclip
except ImportError:
    sys.exit(1)


def main():
    recognizer = sr.Recognizer()

    # Reduce pause-threshold so it stops sooner after the user finishes speaking
    recognizer.pause_threshold = 1.5
    recognizer.energy_threshold = 300
    recognizer.dynamic_energy_threshold = True

    try:
        with sr.Microphone() as source:
            # Brief ambient-noise calibration (0.5 s keeps startup fast)
            recognizer.adjust_for_ambient_noise(source, duration=0.5)

            # Listen until the user stops talking (phrase_time_limit caps at 30 s)
            audio = recognizer.listen(source, timeout=8, phrase_time_limit=30)
    except Exception:
        sys.exit(0)

    try:
        text = recognizer.recognize_google(audio, language="fa-IR")
    except Exception:
        sys.exit(0)

    if text:
        pyperclip.copy(text)


if __name__ == "__main__":
    main()
