import sys
import os
import time
import pickle
import argparse
import warnings

warnings.filterwarnings("ignore", category=DeprecationWarning)

import numpy as np
import pyaudio
import audioop

parser = argparse.ArgumentParser()
parser.add_argument("--energy-threshold", type=float, default=150.0)
args = parser.parse_args()

# Force stdout to UTF-8
sys.stdout.reconfigure(encoding='utf-8')

try:
    from python_speech_features import mfcc
except ImportError:
    print("خطا: کتابخانه‌های مورد نیاز نصب نیستند.")
    sys.exit(1)

PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
model_path = os.path.join(PROJECT_ROOT, "data", "voice_profile.pkl")
if not os.path.exists(model_path):
    print("خطا: پروفایل صوتی پیدا نشد. لطفاً ابتدا صدای خود را آموزش دهید.")
    sys.exit(1)

try:
    with open(model_path, "rb") as f:
        data = pickle.load(f)
        gmm_model = data["gmm"]
        gmm_threshold = data["threshold"]
except Exception as e:
    print(f"خطا در خواندن پروفایل صوتی: {e}")
    sys.exit(1)

CHUNK = 1024
FORMAT = pyaudio.paInt16
CHANNELS = 1
RATE = 16000
RECORD_SECONDS = 4
ENERGY_THRESHOLD = args.energy_threshold

p = pyaudio.PyAudio()
try:
    stream = p.open(
        format=FORMAT, channels=CHANNELS, rate=RATE,
        input=True, frames_per_buffer=CHUNK
    )
except Exception as e:
    print(f"خطا در باز کردن میکروفون: {e}")
    p.terminate()
    sys.exit(1)

frames = []
end_time = time.time() + RECORD_SECONDS

while time.time() < end_time:
    data = stream.read(CHUNK, exception_on_overflow=False)
    energy = audioop.rms(data, 2)
    if energy > ENERGY_THRESHOLD:
        frames.append(data)

stream.stop_stream()
stream.close()
p.terminate()

if len(frames) < 10:
    print("خطا: سکوت بیش از حد! لطفاً در طول تست به صورت طبیعی صحبت کنید تا سیستم بتواند صدای شما را بسنجد.")
    sys.exit(1)

audio_data = np.frombuffer(b"".join(frames), dtype=np.int16)
features = mfcc(audio_data, samplerate=RATE, numcep=13, nfilt=26, nfft=512)
scores = gmm_model.score_samples(features)
avg_score = np.mean(scores)

is_match = avg_score >= gmm_threshold

print(f"SCORE:{avg_score:.2f}")
print(f"THRESHOLD:{gmm_threshold:.2f}")
print(f"MATCH:{1 if is_match else 0}")
