"""
Continuous streaming dictation.
Each recognised phrase is appended as one line to --output.
Exits cleanly when --stop-flag file appears or on unrecoverable error.
"""
import sys
import os
import argparse

try:
    import speech_recognition as sr
except ImportError:
    sys.exit(1)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output",           required=True)
    parser.add_argument("--stop-flag",        required=True)
    parser.add_argument("--lang",             default="fa-IR")
    parser.add_argument("--pause-threshold",  type=float, default=2.0)
    parser.add_argument("--energy-threshold", type=float, default=300)
    parser.add_argument("--dynamic-energy",   action="store_true", default=True)
    parser.add_argument("--buffer",           type=float, default=0.8)
    args = parser.parse_args()

    recognizer = sr.Recognizer()
    recognizer.pause_threshold          = args.pause_threshold
    recognizer.non_speaking_duration    = args.buffer
    recognizer.phrase_threshold         = 0.2
    recognizer.energy_threshold         = args.energy_threshold
    recognizer.dynamic_energy_threshold = args.dynamic_energy

    try:
        with sr.Microphone() as source:
            recognizer.adjust_for_ambient_noise(source, duration=0.5)

            while not os.path.exists(args.stop_flag):
                try:
                    # Short listen timeout so we poll the stop-flag frequently
                    audio = recognizer.listen(source, timeout=1.5, phrase_time_limit=30)
                except sr.WaitTimeoutError:
                    continue
                except Exception:
                    break

                if os.path.exists(args.stop_flag):
                    break

                try:
                    text = recognizer.recognize_google(audio, language=args.lang)
                    if text:
                        with open(args.output, "a", encoding="utf-8") as f:
                            f.write(text + "\n")
                            f.flush()
                except sr.UnknownValueError:
                    pass        # silence or unintelligible — keep going
                except Exception:
                    break

    except Exception:
        pass


if __name__ == "__main__":
    main()
