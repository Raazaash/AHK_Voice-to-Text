"""
Persian Voice-to-Text Dictation
Records from the default microphone, sends audio to Google Web Speech API,
and copies the recognised text to the clipboard. Exits immediately after.
"""

import sys
import argparse

try:
    import speech_recognition as sr
    import pyperclip
except ImportError:
    sys.exit(1)


def main():
    parser = argparse.ArgumentParser(description="Voice-to-Text dictation")
    parser.add_argument("--lang",             default="fa-IR", help="BCP-47 language code")
    parser.add_argument("--timeout",          type=float, default=8,
                        help="Seconds of silence before giving up")
    parser.add_argument("--phrase-limit",     type=float, default=30,
                        help="Max seconds of speech to capture")
    parser.add_argument("--pause-threshold",  type=float, default=2.0,
                        help="Seconds of silence that end a phrase")
    parser.add_argument("--energy-threshold", type=float, default=300,
                        help="Mic sensitivity (lower = more sensitive)")
    parser.add_argument("--dynamic-energy",   action="store_true", default=True,
                        help="Auto-adjust energy threshold")
    args = parser.parse_args()

    recognizer = sr.Recognizer()
    recognizer.pause_threshold          = args.pause_threshold
    recognizer.non_speaking_duration    = min(args.pause_threshold, 0.8)
    recognizer.phrase_threshold         = 0.2
    recognizer.energy_threshold         = args.energy_threshold
    recognizer.dynamic_energy_threshold = args.dynamic_energy

    try:
        with sr.Microphone() as source:
            recognizer.adjust_for_ambient_noise(source, duration=0.5)
            audio = recognizer.listen(
                source,
                timeout=args.timeout,
                phrase_time_limit=args.phrase_limit,
            )
    except Exception:
        sys.exit(0)

    try:
        text = recognizer.recognize_google(audio, language=args.lang)
    except Exception:
        sys.exit(0)

    if text:
        pyperclip.copy(text)


if __name__ == "__main__":
    main()
