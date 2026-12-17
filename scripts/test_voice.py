import warnings
warnings.filterwarnings("ignore", category=DeprecationWarning)

import array
import argparse
import math
import os
import pickle
import sys
import time

import numpy as np
import pyaudio


def _rms_16bit(buf):
    if not buf:
        return 0
    usable = (len(buf) // 2) * 2
    if usable <= 0:
        return 0
    samples = array.array("h")
    samples.frombytes(memoryview(buf)[:usable])
    if not samples:
        return 0
    return int(math.sqrt(sum(x * x for x in samples) / len(samples)))


parser = argparse.ArgumentParser()
parser.add_argument("--energy-threshold", type=float, default=200.0)
args = parser.parse_args()

# Force stdout to UTF-8
if sys.stdout is not None:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")

try:
    from python_speech_features import mfcc
except ImportError:
    print("خطا: کتابخانه‌های مورد نیاز نصب نیستند.", flush=True)
    sys.exit(1)

PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
model_path = os.path.join(PROJECT_ROOT, "data", "voice_profile.pkl")
if not os.path.exists(model_path):
    print("خطا: پروفایل صوتی پیدا نشد. لطفاً ابتدا صدای خود را آموزش دهید.", flush=True)
    sys.exit(1)

try:
    with open(model_path, "rb") as f:
        data = pickle.load(f)
        gmm_model = data["gmm"]
        gmm_threshold = data["threshold"]
except Exception as e:
    print(f"خطا در خواندن پروفایل صوتی: {e}", flush=True)
    sys.exit(1)

CHUNK = 1024
FORMAT = pyaudio.paInt16
CHANNELS = 1
RATE = 16000
RECORD_SECONDS = 4
ENERGY_THRESHOLD = args.energy_threshold

print("در حال آماده‌سازی میکروفون...", flush=True)

p = pyaudio.PyAudio()
stream = None
try:
    stream = p.open(
        format=FORMAT, channels=CHANNELS, rate=RATE,
        input=True, frames_per_buffer=CHUNK
    )
except Exception as e:
    print(f"خطا در باز کردن میکروفون: {e}", flush=True)
    p.terminate()
    sys.exit(1)

print("START_RECORDING", flush=True)

frames = []
end_time = time.monotonic() + RECORD_SECONDS

try:
    while time.monotonic() < end_time:
        data = stream.read(CHUNK, exception_on_overflow=False)
        energy = _rms_16bit(data)
        if energy > ENERGY_THRESHOLD:
            frames.append(data)

        remaining = max(0, min(RECORD_SECONDS, int(math.ceil(end_time - time.monotonic()))))
        print(f"STATUS:{int(energy)},{remaining}", flush=True)
finally:
    if stream is not None:
        try:
            stream.stop_stream()
        except Exception:
            pass
        try:
            stream.close()
        except Exception:
            pass
    try:
        p.terminate()
    except Exception:
        pass

if len(frames) < 10:
    print("خطا: سکوت بیش از حد! لطفاً در طول تست به صورت طبیعی صحبت کنید تا سیستم بتواند صدای شما را بسنجد.", flush=True)
    sys.exit(1)

print("ANALYZING", flush=True)

audio_data = np.frombuffer(b"".join(frames), dtype=np.int16)
features = mfcc(audio_data, samplerate=RATE, numcep=13, nfilt=26, nfft=512)
scores = gmm_model.score_samples(features)
avg_score = np.mean(scores)

is_match = avg_score >= gmm_threshold

print(f"SCORE:{avg_score:.2f}", flush=True)
print(f"THRESHOLD:{gmm_threshold:.2f}", flush=True)
print(f"MATCH:{1 if is_match else 0}", flush=True)
