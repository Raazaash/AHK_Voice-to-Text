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

try:
    import speech_recognition as sr
except ImportError:
    sys.exit(1)


def listen_interruptible(recognizer, source, stop_flag, timeout=None, phrase_time_limit=None):
    assert isinstance(source, sr.AudioSource), "Source must be an audio source"
    assert source.stream is not None, "Audio source must be entered before listening"

    seconds_per_buffer = float(source.CHUNK) / source.SAMPLE_RATE
    pause_buffer_count = int(math.ceil(recognizer.pause_threshold / seconds_per_buffer))
    phrase_buffer_count = int(math.ceil(recognizer.phrase_threshold / seconds_per_buffer))
    non_speaking_buffer_count = int(math.ceil(recognizer.non_speaking_duration / seconds_per_buffer))

    elapsed_time = 0
    frames = collections.deque()

    # 1. Wait until phrase starts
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
            break

        if recognizer.dynamic_energy_threshold:
            damping = recognizer.dynamic_energy_adjustment_damping ** seconds_per_buffer
            target_energy = energy * recognizer.dynamic_energy_ratio
            recognizer.energy_threshold = recognizer.energy_threshold * damping + target_energy * (1 - damping)

    if os.path.exists(stop_flag) or not phrase_started:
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

        if recognizer.dynamic_energy_threshold:
            damping = recognizer.dynamic_energy_adjustment_damping ** seconds_per_buffer
            target_energy = energy * recognizer.dynamic_energy_ratio
            recognizer.energy_threshold = recognizer.energy_threshold * damping + target_energy * (1 - damping)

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
    parser.add_argument("--lang",             default="fa-IR")
    parser.add_argument("--pause-threshold",  type=float, default=2.0)
    parser.add_argument("--energy-threshold", type=float, default=300)
    parser.add_argument("--dynamic-energy",   action="store_true", default=True)
    parser.add_argument("--buffer",           type=float, default=0.8)
    parser.add_argument("--timeout",          type=float, default=None)
    parser.add_argument("--phrase-limit",     type=float, default=30.0)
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
                    audio = listen_interruptible(
                        recognizer,
                        source,
                        args.stop_flag,
                        timeout=args.timeout,
                        phrase_time_limit=args.phrase_limit
                    )
                except sr.WaitTimeoutError:
                    break

                if not audio:
                    continue

                try:
                    text = recognizer.recognize_google(audio, language=args.lang)
                    if text:
                        with open(args.output, "a", encoding="utf-8") as f:
                            f.write(text + "\n")
                            f.flush()
                except sr.UnknownValueError:
                    pass
                except Exception:
                    break

    except Exception:
        pass


if __name__ == "__main__":
    main()
