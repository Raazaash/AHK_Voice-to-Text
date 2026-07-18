"""
Microphone Energy Tester
Listens for ~3 seconds and reports min/avg/max energy levels.
Output is one line:  min:<N>|avg:<N>|max:<N>|ambient:<N>
"""
import sys
import time
import warnings

warnings.filterwarnings("ignore", category=DeprecationWarning)

import audioop

try:
    import pyaudio
except ImportError:
    sys.exit(1)

CHUNK    = 1024
FORMAT   = pyaudio.paInt16
CHANNELS = 1
RATE     = 16000
DURATION = 3   # seconds to sample

p = pyaudio.PyAudio()
try:
    stream = p.open(
        format=FORMAT, channels=CHANNELS, rate=RATE,
        input=True, frames_per_buffer=CHUNK
    )
except Exception as e:
    print(f"Error: Could not open microphone stream. ({e})")
    p.terminate()
    sys.exit(1)

# 0.5 s ambient calibration (before the user speaks)
ambient_readings = []
cal_end = time.time() + 0.5
while time.time() < cal_end:
    data = stream.read(CHUNK, exception_on_overflow=False)
    ambient_readings.append(audioop.rms(data, 2))
ambient = int(sum(ambient_readings) / len(ambient_readings)) if ambient_readings else 0

# 3 s main sampling
readings = []
end = time.time() + DURATION
while time.time() < end:
    data = stream.read(CHUNK, exception_on_overflow=False)
    readings.append(audioop.rms(data, 2))

stream.stop_stream()
stream.close()
p.terminate()

if readings:
    print(f"min:{min(readings)}|avg:{int(sum(readings)/len(readings))}|max:{max(readings)}|ambient:{ambient}")
