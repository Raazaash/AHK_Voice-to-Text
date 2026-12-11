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
import base64
import json
import urllib.request
import urllib.error

# Log startup/runtime failures in the data directory. Without this, a swallowed
# exception (e.g. an invalid settings combo) just makes the recorder vanish
# silently, which is very hard to diagnose.
PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.makedirs(os.path.join(PROJECT_ROOT, "data"), exist_ok=True)
LOG_PATH = os.path.join(PROJECT_ROOT, "data", "dictation_error.log")
logging.basicConfig(
    filename=LOG_PATH,
    level=logging.INFO,
    format="%(asctime)s  %(levelname)s  %(message)s",
)

# Load configuration from .env if available
try:
    from dotenv import load_dotenv
    env_file = os.path.join(PROJECT_ROOT, ".env")
    if os.path.exists(env_file):
        load_dotenv(env_file, override=True)
except ImportError:
    pass

GEMINI_API_KEY = os.getenv("GEMINI_API_KEY", "").strip()
GEMINI_CUSTOM_ENDPOINT = os.getenv("GEMINI_CUSTOM_ENDPOINT", "").strip()
GEMINI_TRANSCRIBE_MODEL = os.getenv("GEMINI_TRANSCRIBE_MODEL", "gemini-3.5-transcribe").strip()
try:
    HTTP_REQUEST_TIMEOUT = float(os.getenv("HTTP_REQUEST_TIMEOUT_SECONDS", "30"))
except ValueError:
    HTTP_REQUEST_TIMEOUT = 30.0

try:
    import speech_recognition as sr
except ImportError:
    logging.error("speech_recognition is not installed")
    sys.exit(1)


def transcribe_gemini(audio_data, language="fa-IR"):
    """
    Transcribes audio using Google Gemini Multimodal / Transcribe API.
    Uses Interactions API schema (POST /v1beta/interactions).
    """
    if not GEMINI_API_KEY:
        return None

    base_endpoint = (GEMINI_CUSTOM_ENDPOINT or "https://generativelanguage.googleapis.com").rstrip("/")
    url = f"{base_endpoint}/v1beta/interactions"

    wav_bytes = audio_data.get_wav_data(convert_rate=16000, convert_width=2)
    wav_b64 = base64.b64encode(wav_bytes).decode("utf-8")

    models_to_try = [GEMINI_TRANSCRIBE_MODEL]
    if "gemini-3.8-flash" not in models_to_try:
        models_to_try.append("gemini-3.8-flash")

    lang_instruction = f"Transcribe the spoken audio verbatim in {language}. Return only the exact transcribed speech. If there is no discernible speech or only background noise/silence, return an empty response."

    for model_name in models_to_try:
        payload = {
            "model": model_name,
            "store": False,
            "input": [
                {"type": "text", "text": lang_instruction},
                {"type": "audio", "data": wav_b64, "mime_type": "audio/wav"}
            ]
        }
        data_bytes = json.dumps(payload).encode("utf-8")
        req = urllib.request.Request(
            url,
            data=data_bytes,
            headers={
                "Content-Type": "application/json",
                "x-goog-api-key": GEMINI_API_KEY
            }
        )
        try:
            with urllib.request.urlopen(req, timeout=HTTP_REQUEST_TIMEOUT) as resp:
                res = json.loads(resp.read().decode("utf-8"))
                for step in res.get("steps", []):
                    if step.get("type") == "model_output":
                        for content in step.get("content", []):
                            if content.get("type") == "text":
                                return content.get("text", "").strip()
                return ""
        except urllib.error.HTTPError as e:
            err_body = ""
            try:
                err_body = e.read().decode("utf-8")
            except Exception:
                pass
            logging.warning(f"Gemini API request failed for {model_name} (HTTP {e.code}): {err_body}")
        except Exception as e:
            logging.warning(f"Gemini transcription error with {model_name}: {e}")

    return None



_last_status = None

def set_status(status_flag, speaking):
    global _last_status
    if not status_flag or _last_status == speaking:
        return
    try:
        with open(status_flag, "w", encoding="utf-8") as f:
            f.write("1" if speaking else "0")
        _last_status = speaking
    except Exception:
        pass


def listen_interruptible(recognizer, source, stop_flag, timeout=None,
                         phrase_time_limit=None, status_flag=None,
                         gmm_model=None, gmm_threshold=None):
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
        except Exception as e:
            logging.error(f"Stream read failed: {e}")
            raise  # Let it crash so main loop can catch it and exit cleanly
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
        except Exception as e:
            logging.error(f"Stream read failed: {e}")
            raise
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
        raw_audio = b"".join(frames)
        
        if gmm_model is not None and gmm_threshold is not None:
            try:
                from python_speech_features import mfcc
                import numpy as np
                
                # Filter silence from raw_audio to match training
                chunk_size = int(source.SAMPLE_RATE * 0.064) # ~1024 frames at 16kHz
                bytes_per_chunk = chunk_size * source.SAMPLE_WIDTH
                speech_bytes = bytearray()
                
                for i in range(0, len(raw_audio), bytes_per_chunk):
                    chunk = raw_audio[i:i+bytes_per_chunk]
                    if len(chunk) < source.SAMPLE_WIDTH:
                        continue
                        
                    # Calculate RMS energy directly via numpy
                    chunk_np = np.frombuffer(chunk, dtype=np.int16)
                    chunk_np_float = chunk_np.astype(np.float32)
                    energy = np.sqrt(np.mean(chunk_np_float**2))
                    
                    if energy > recognizer.energy_threshold:
                        speech_bytes.extend(chunk)

                if len(speech_bytes) < bytes_per_chunk:
                    return None  # No significant speech found, skip it

                audio_data = np.frombuffer(speech_bytes, dtype=np.int16)
                features = mfcc(audio_data, samplerate=source.SAMPLE_RATE, numcep=13, nfilt=26, nfft=512)
                scores = gmm_model.score_samples(features)
                avg_score = np.mean(scores)
                
                logging.info(f"Voice filter score: {avg_score:.2f} (Threshold: {gmm_threshold:.2f})")
                if avg_score < gmm_threshold:
                    return None  # Discard as background noise/other speaker
            except Exception as e:
                logging.error(f"Voice filter error: {e}")

        return sr.AudioData(raw_audio, source.SAMPLE_RATE, source.SAMPLE_WIDTH)
    return None


def init_sherpa_recognizer(model_dir):
    import sherpa_onnx
    
    model_path = os.path.join(model_dir, "model.onnx")
    tokens_path = os.path.join(model_dir, "tokens.txt")
    
    if not os.path.exists(model_path) or not os.path.exists(tokens_path):
        raise FileNotFoundError(f"Model files not found in {model_dir}")
        
    config = sherpa_onnx.OnlineRecognizerConfig(
        ctc=sherpa_onnx.OnlineCtcModelConfig(
            model=model_path,
        ),
        tokens=tokens_path,
        num_threads=2,
        sample_rate=16000,
        feature_extractor=sherpa_onnx.OnlineFeatureExtractorConfig(
            sampling_rate=16000,
            feature_dim=80
        ),
    )
    return sherpa_onnx.OnlineRecognizer(config)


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
    parser.add_argument("--idle-timeout",     type=float, default=0.0)
    parser.add_argument("--phrase-limit",     type=float, default=30.0)
    parser.add_argument("--voice-filter",     type=str, default="0")
    parser.add_argument("--offline-mode",     type=str, default="0")
    args = parser.parse_args()

    recognizer = sr.Recognizer()
    recognizer.pause_threshold          = args.pause_threshold
    # speech_recognition asserts pause_threshold >= non_speaking_duration;
    # clamp so any settings combo (e.g. buffer > pause) can't crash startup.
    recognizer.non_speaking_duration    = min(args.buffer, args.pause_threshold)
    recognizer.phrase_threshold         = 0.2
    recognizer.energy_threshold         = args.energy_threshold
    recognizer.dynamic_energy_threshold = False

    gmm_model = None
    gmm_threshold = None
    if args.voice_filter == "1":
        import pickle
        model_path = os.path.join(PROJECT_ROOT, "data", "voice_profile.pkl")
        if os.path.exists(model_path):
            try:
                with open(model_path, "rb") as f:
                    data = pickle.load(f)
                    gmm_model = data["gmm"]
                    gmm_threshold = data["threshold"]
                logging.info(f"Loaded voice filter profile (Threshold: {gmm_threshold:.2f})")
            except Exception as e:
                logging.error(f"Failed to load voice filter: {e}")

    offline_recognizer = None
    if args.offline_mode == "1":
        model_dir = os.path.join(PROJECT_ROOT, "models", "shenava-rizeh")
        try:
            offline_recognizer = init_sherpa_recognizer(model_dir)
            logging.info("Offline Sherpa-ONNX model loaded successfully.")
        except Exception as e:
            logging.error(f"Failed to load offline model: {e}")
            # Fall back to online mode
            args.offline_mode = "0"

    # Recognition runs in a worker thread so the capture loop never stalls on
    # the network call. A blocking recognize_google here would deafen the mic
    # for the call's duration and drop the start of the next phrase.
    recog_queue = queue.Queue()

    def recognition_worker():
        import numpy as np
        while True:
            audio = recog_queue.get()
            if audio is None:   # shutdown sentinel
                break
            try:
                if args.offline_mode == "1" and offline_recognizer is not None:
                    pcm_bytes = audio.get_raw_data(convert_rate=16000, convert_width=2)
                    samples = np.frombuffer(pcm_bytes, dtype=np.int16).astype(np.float32) / 32768.0
                    
                    stream = offline_recognizer.create_stream()
                    stream.accept_waveform(16000, samples)
                    stream.input_finished()
                    
                    while offline_recognizer.is_ready(stream):
                        offline_recognizer.decode_stream(stream)
                    text = offline_recognizer.get_result(stream).text.strip()
                    
                    try:
                        import importlib.util
                        itn_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "models", "shenava-rizeh", "persian_itn.py")
                        if os.path.exists(itn_path):
                            spec = importlib.util.spec_from_file_location("persian_itn", itn_path)
                            persian_itn = importlib.util.module_from_spec(spec)
                            spec.loader.exec_module(persian_itn)
                            text = persian_itn.text_to_digit(text)
                    except Exception as e:
                        logging.error(f"Failed to apply ITN: {e}")
                else:
                    text = None
                    if GEMINI_API_KEY:
                        try:
                            text = transcribe_gemini(audio, language=args.lang)
                        except Exception as e:
                            logging.error(f"Gemini transcription failed: {e}")

                    # Fallback to standard Google Speech Recognition if Gemini didn't yield text
                    if text is None:
                        text = recognizer.recognize_google(audio, language=args.lang)
                    
                if text:
                    with open(args.output, "a", encoding="utf-8") as f:
                        f.write(text + "\n")
                        f.flush()
            except sr.UnknownValueError:
                pass   # nothing intelligible in this phrase — normal, not logged
            except sr.RequestError as e:
                logging.error(f"Google API request failed: {e}")
                with open(args.output, "a", encoding="utf-8") as f:
                    f.write("[خطای اتصال به سرور - لطفاً اینترنت خود را بررسی کنید]\n")
                    f.flush()
            except Exception:
                logging.exception("recognition failed")

    worker = threading.Thread(target=recognition_worker, daemon=True)
    worker.start()

    logging.info("dictation started (lang=%s, pause=%s, energy=%s, timeout=%s)",
                 args.lang, args.pause_threshold, args.energy_threshold, args.timeout)

    try:
        with sr.Microphone() as source:
            # We don't use adjust_for_ambient_noise because it overwrites the user's explicit
            # energy_threshold. The user sets sensitivity manually in the UI.

            first_phrase = True
            while not os.path.exists(args.stop_flag):
                try:
                    if first_phrase:
                        current_timeout = args.timeout if args.timeout is not None and args.timeout > 0 else None
                    else:
                        current_timeout = args.idle_timeout if args.idle_timeout > 0 else None
                        
                    audio = listen_interruptible(
                        recognizer,
                        source,
                        args.stop_flag,
                        timeout=current_timeout,
                        phrase_time_limit=args.phrase_limit,
                        status_flag=args.status_flag,
                        gmm_model=gmm_model,
                        gmm_threshold=gmm_threshold
                    )
                    first_phrase = False
                except sr.WaitTimeoutError:
                    # Timeout exceeded (initial or idle). Stop dictation.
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
