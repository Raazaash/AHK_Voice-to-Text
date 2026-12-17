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

# Force stdout to UTF-8 so Persian text doesn't crash Python on Windows
if sys.stdout is not None:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")

try:
    from python_speech_features import mfcc
    from sklearn.mixture import GaussianMixture
except ImportError:
    print("خطا: کتابخانه‌های مورد نیاز نصب نیستند. لطفاً در محیط خط فرمان pip install scikit-learn python_speech_features numpy را اجرا کنید.", flush=True)
    sys.exit(1)

CHUNK = 1024
FORMAT = pyaudio.paInt16
CHANNELS = 1
RATE = 16000
RECORD_SECONDS = 15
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
        # Only keep chunks where the user is actually speaking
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

if len(frames) < 20:
    print(f"خطا: صدای کافی دریافت نشد!\nشما باید در طول این ۱۵ ثانیه به صورت پیوسته صحبت کنید.\nاگر صحبت کردید اما این ارور را دیدید، صدای شما به میکروفون نرسیده است. لطفاً در تنظیمات برنامه عدد «حساسیت میکروفون» را پایین‌تر بیاورید (مثلاً روی 150 یا 100) و دوباره امتحان کنید.\n(حساسیت فعلی: {ENERGY_THRESHOLD})", flush=True)
    sys.exit(1)

print("در حال ساخت مدل هوش مصنوعی...", flush=True)

# Convert audio frames to numpy array
audio_data = np.frombuffer(b"".join(frames), dtype=np.int16)

# Extract MFCC features
features = mfcc(audio_data, samplerate=RATE, numcep=13, nfilt=26, nfft=512)

# Fit GMM (reduced components to 8 to prevent overfitting on 15s data)
gmm = GaussianMixture(n_components=8, covariance_type="diag", n_init=3)
gmm.fit(features)

# Calculate threshold based on training data
scores = gmm.score_samples(features)
# Use a much more forgiving margin (15.0) because test phrases will have different phonemes
threshold = np.percentile(scores, 1) - 15.0

PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.makedirs(os.path.join(PROJECT_ROOT, "data"), exist_ok=True)
model_path = os.path.join(PROJECT_ROOT, "data", "voice_profile.pkl")
with open(model_path, "wb") as f:
    pickle.dump({"gmm": gmm, "threshold": threshold}, f)

print(f"SUCCESS: Model saved with threshold {threshold:.2f}", flush=True)
