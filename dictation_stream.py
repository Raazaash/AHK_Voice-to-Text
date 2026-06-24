"""
Continuous streaming dictation.
Each recognised phrase is appended as one line to --output.
Exits cleanly when --stop-flag file appears or on unrecoverable error.
"""
import sys
import os
import argparse
import collections
import math
import audioop
import threading
import queue
import logging

# Log startup/runtime failures next to the script. Without this, a swallowed
# exception (e.g. an invalid settings combo) just makes the recorder vanish
# silently, which is very hard to diagnose.
LOG_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dictation_error.log")
logging.basicConfig(
    filename=LOG_PATH,
    level=logging.INFO,
    format="%(asctime)s  %(levelname)s  %(message)s",
)

try:
    import speech_recognition as sr
except ImportError:
    logging.error("speech_recognition is not installed")
    sys.exit(1)


def set_status(status_flag, speaking):
    if not status_flag:
        return
    try:
        with open(status_flag, "w", encoding="utf-8") as f:
            f.write("1" if speaking else "0")
    except Exception:
        pass


def listen_interruptible(recognizer, source, stop_flag, timeout=None,
                         phrase_time_limit=None, status_flag=None):
    assert isinstance(source, sr.AudioSource), "Source must be an audio source"
    assert source.stream is not None, "Audio source must be entered before listening"

    seconds_per_buffer = float(source.CHUNK) / source.SAMPLE_RATE
    pause_buffer_count = int(math.ceil(recognizer.pause_threshold / seconds_per_buffer))
    phrase_buffer_count = int(math.ceil(recognizer.phrase_threshold / seconds_per_buffer))
    non_speaking_buffer_count = int(math.ceil(recognizer.non_speaking_duration / seconds_per_buffer))

    elapsed_time = 0
    frames = collections.deque()

    # 1. Wait until phrase starts
    set_status(status_flag, False)
    phrase_started = False
    while not os.path.exists(stop_flag):
        elapsed_time += seconds_per_buffer
        if timeout and elapsed_time > timeout:
            raise sr.WaitTimeoutError("listening timed out while waiting for phrase to start")
        try:
            buffer = source.stream.read(source.CHUNK)
        except Exception:
            return None
        if len(buffer) == 0:
            break
        frames.append(buffer)
        if len(frames) > non_speaking_buffer_count:
            frames.popleft()

        energy = audioop.rms(buffer, source.SAMPLE_WIDTH)
        if energy > recognizer.energy_threshold:
            phrase_started = True
            set_status(status_flag, True)
            break

    if os.path.exists(stop_flag) or not phrase_started:
        set_status(status_flag, False)
        return None

    # 2. Read audio input until the phrase ends or stop_flag is set
    pause_count = 0
    phrase_count = 0
    phrase_start_time = elapsed_time

    while not os.path.exists(stop_flag):
        elapsed_time += seconds_per_buffer
        if phrase_time_limit and (elapsed_time - phrase_start_time > phrase_time_limit):
            break
        try:
            buffer = source.stream.read(source.CHUNK)
        except Exception:
            break
        if len(buffer) == 0:
            break
        frames.append(buffer)
        phrase_count += 1

        energy = audioop.rms(buffer, source.SAMPLE_WIDTH)
        if energy > recognizer.energy_threshold:
            pause_count = 0
        else:
            pause_count += 1

        if pause_count > pause_buffer_count:
            break

    set_status(status_flag, False)
    stopped_by_flag = os.path.exists(stop_flag)
    if not stopped_by_flag:
        for _ in range(pause_count - non_speaking_buffer_count):
            if frames:
                frames.pop()

    phrase_count -= pause_count
    if phrase_count >= phrase_buffer_count or (stopped_by_flag and len(frames) > 0):
        return sr.AudioData(b"".join(frames), source.SAMPLE_RATE, source.SAMPLE_WIDTH)
    return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output",           required=True)
    parser.add_argument("--stop-flag",        required=True)
    parser.add_argument("--status-flag",      default=None)
    parser.add_argument("--lang",             default="fa-IR")
    parser.add_argument("--pause-threshold",  type=float, default=2.0)
    parser.add_argument("--energy-threshold", type=float, default=300)
    parser.add_argument("--buffer",           type=float, default=0.8)
    parser.add_argument("--timeout",          type=float, default=None)
    parser.add_argument("--phrase-limit",     type=float, default=30.0)
    args = parser.parse_args()

    recognizer = sr.Recognizer()
    recognizer.pause_threshold          = args.pause_threshold
    # speech_recognition asserts pause_threshold >= non_speaking_duration;
    # clamp so any settings combo (e.g. buffer > pause) can't crash startup.
    recognizer.non_speaking_duration    = min(args.buffer, args.pause_threshold)
    recognizer.phrase_threshold         = 0.2
    recognizer.energy_threshold         = args.energy_threshold
    recognizer.dynamic_energy_threshold = False

    # Recognition runs in a worker thread so the capture loop never stalls on
    # the network call. A blocking recognize_google here would deafen the mic
    # for the call's duration and drop the start of the next phrase.
    recog_queue = queue.Queue()

    def recognition_worker():
        while True:
            audio = recog_queue.get()
            if audio is None:   # shutdown sentinel
                break
            try:
                text = recognizer.recognize_google(audio, language=args.lang)
                if text:
                    with open(args.output, "a", encoding="utf-8") as f:
                        f.write(text + "\n")
                        f.flush()
            except sr.UnknownValueError:
                pass   # nothing intelligible in this phrase — normal, not logged
            except Exception:
                logging.exception("recognition failed")

    worker = threading.Thread(target=recognition_worker, daemon=True)
    worker.start()

    logging.info("dictation started (lang=%s, pause=%s, energy=%s, timeout=%s)",
                 args.lang, args.pause_threshold, args.energy_threshold, args.timeout)

    try:
        with sr.Microphone() as source:
            recognizer.adjust_for_ambient_noise(source, duration=0.5)

            while not os.path.exists(args.stop_flag):
                try:
                    audio = listen_interruptible(
                        recognizer,
                        source,
                        args.stop_flag,
                        timeout=args.timeout,
                        phrase_time_limit=args.phrase_limit,
                        status_flag=args.status_flag
                    )
                except sr.WaitTimeoutError:
                    break

                if not audio:
                    continue

                # Hand off to the worker and immediately resume listening.
                recog_queue.put(audio)

    except Exception:
        logging.exception("dictation crashed")
    finally:
        set_status(args.status_flag, False)
        recog_queue.put(None)
        # Let queued phrases finish transcribing before the process exits, so
        # the last sentence still gets typed.
        worker.join(timeout=10)


if __name__ == "__main__":
    main()
