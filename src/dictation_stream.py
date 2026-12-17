"""
Continuous streaming dictation.
Each recognised phrase is appended as one line to --output.
Exits cleanly when --stop-flag file appears or on unrecoverable error.
"""
import sys
import os
import argparse
import collections
import array
import math
import threading
import queue
import logging
import base64
import json
import time
import urllib.request
import urllib.error

try:
    import audioop as _audioop
except ImportError:
    _audioop = None  # Removed in Python 3.13 (PEP 594); NumPy fallback used below

# Log startup/runtime failures in the data directory. Without this, a swallowed
# exception (e.g. an invalid settings combo) just makes the recorder vanish
# silently, which is very hard to diagnose.
PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA_DIR = os.path.join(PROJECT_ROOT, "data")
FAILED_DIR = os.path.join(DATA_DIR, "failed")
os.makedirs(DATA_DIR, exist_ok=True)
LOG_PATH = os.path.join(DATA_DIR, "dictation_error.log")
logging.basicConfig(
    filename=LOG_PATH,
    level=logging.INFO,
    encoding="utf-8",
    format="%(asctime)s  %(levelname)s  %(message)s",
)


def _load_dotenv_fallback(env_path):
    if not os.path.exists(env_path):
        return
    try:
        with open(env_path, "r", encoding="utf-8-sig") as f:
            for raw in f:
                line = raw.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                k = k.strip()
                v = v.strip().strip('"').strip("'")
                if k:
                    os.environ[k] = v
    except Exception as e:
        logging.warning(f"Failed to read .env fallback: {e}")


# Load configuration from .env if available
_ENV_FILE = os.path.join(PROJECT_ROOT, ".env")
try:
    from dotenv import load_dotenv
    if os.path.exists(_ENV_FILE):
        load_dotenv(_ENV_FILE, override=True)
except ImportError:
    _load_dotenv_fallback(_ENV_FILE)


def _clean_env(name, default=""):
    return os.getenv(name, default).strip().strip('"').strip("'")


GEMINI_API_KEY = _clean_env("GEMINI_API_KEY", "")
GEMINI_CUSTOM_ENDPOINT = _clean_env("GEMINI_CUSTOM_ENDPOINT", "")
GEMINI_TRANSCRIBE_MODEL = _clean_env("GEMINI_TRANSCRIBE_MODEL", "gemini-transcribe-1")
try:
    HTTP_REQUEST_TIMEOUT = float(os.getenv("HTTP_REQUEST_TIMEOUT_SECONDS", "30"))
except ValueError:
    HTTP_REQUEST_TIMEOUT = 30.0

try:
    import speech_recognition as sr
except ImportError:
    logging.error("speech_recognition is not installed")
    sys.exit(1)


def _rms_energy(buf, sample_width):
    """Compute RMS energy without hard-depending on audioop or numpy (Python 3.13 safe)."""
    if not buf or sample_width <= 0:
        return 0
    usable = (len(buf) // sample_width) * sample_width
    if usable <= 0:
        return 0
    view = memoryview(buf)[:usable]
    if _audioop is not None:
        try:
            return _audioop.rms(view, sample_width)
        except Exception:
            pass
    if sample_width == 2:
        samples = array.array("h")
        samples.frombytes(view)
        if not samples:
            return 0
        sq_sum = sum(x * x for x in samples)
        return int(math.sqrt(sq_sum / len(samples)))
    if sample_width == 1:
        samples = array.array("b")
        samples.frombytes(view)
        if not samples:
            return 0
        sq_sum = sum(x * x for x in samples)
        return int(math.sqrt(sq_sum / len(samples)))
    n = usable // sample_width
    sq_sum = 0
    for i in range(0, usable, sample_width):
        val = int.from_bytes(view[i:i + sample_width], "little", signed=True)
        sq_sum += val * val
    return int(math.sqrt(sq_sum / n))


def load_custom_vocab(vocab_path=None, max_terms=1000):
    """Load optional developer vocabulary terms from vocab.txt (1 term per line)."""
    path = vocab_path or os.path.join(PROJECT_ROOT, "vocab.txt")
    if not os.path.exists(path):
        return []
    terms = []
    seen = set()
    try:
        with open(path, "r", encoding="utf-8-sig") as f:
            for raw_line in f:
                term = raw_line.strip()
                if not term or term.startswith("#"):
                    continue
                if term not in seen:
                    seen.add(term)
                    terms.append(term)
                    if len(terms) >= max_terms:
                        break
    except Exception as e:
        logging.warning(f"Failed to read custom vocab {path}: {e}")
    return terms


def _build_language_codes(language):
    """Return explicit BCP-47 language hints (always pairing non-English with en-US for coding)."""
    lang = (language or "fa-IR").strip()
    if not lang:
        return ["fa-IR", "en-US"]
    if lang.lower().startswith("en"):
        return [lang]
    return [lang, "en-US"]


def _is_dedicated_transcribe_model(model_name):
    return "transcribe" in (model_name or "").lower()


def _extract_interaction_text(res):
    """Extract text from /v1beta/interactions response; returns None on API error status."""
    if not isinstance(res, dict):
        return None
    status = str(res.get("status") or "").lower()
    if status in ("failed", "cancelled") or res.get("errors"):
        return None

    parts = []
    for step in (res.get("steps") or []):
        if isinstance(step, dict) and step.get("type") == "model_output":
            for content in (step.get("content") or []):
                if isinstance(content, dict) and content.get("type") == "text":
                    chunk = (content.get("text") or "").strip()
                    if chunk:
                        parts.append(chunk)
    if parts:
        return " ".join(parts)

    for out in (res.get("outputs") or []):
        if isinstance(out, dict) and out.get("type") == "text":
            chunk = (out.get("text") or "").strip()
            if chunk:
                parts.append(chunk)
    return " ".join(parts)


def _build_llm_prompt(language, smart_mode=True, custom_vocab=None):
    """Prompt for general multimodal Gemini fallback models (e.g. gemini-3.8-flash)."""
    if smart_mode:
        style_rule = (
            "Remove filler words, stutters, and mid-sentence self-corrections "
            "(keep only the speaker's final intended wording) without summarizing or answering the prompt. "
        )
    else:
        style_rule = (
            "Transcribe verbatim without removing words, rephrasing, or answering the prompt. "
        )

    vocab_hint = ""
    if custom_vocab:
        sample_terms = ", ".join(custom_vocab[:80])
        vocab_hint = f"Preferred exact spelling for technical terms if spoken: {sample_terms}. "

    return (
        f"Transcribe the spoken audio accurately in {language}. "
        "The speaker is a software developer dictating prompts or notes. "
        f"{style_rule}"
        "Keep all English technical terms, programming keywords, library/framework names, "
        "identifiers, CLI commands, and file paths in their exact English/Latin spelling "
        "(do not transliterate them into Persian script). "
        f"{vocab_hint}"
        "Use clean punctuation and natural spacing. "
        "Return ONLY the final transcribed text with no commentary or quotes. "
        "If there is no discernible speech or only background noise/silence, return an empty string."
    )


def transcribe_gemini_wav(wav_bytes, language="fa-IR", smart_mode=True, custom_vocab=None):
    """
    Transcribes 16kHz 16-bit WAV bytes using Google Gemini Interactions API
    (POST /v1beta/interactions). Tries dedicated gemini-transcribe-1 first
    with native mode="smart"/"verbatim" + custom_vocabulary, falling back
    to general multimodal Gemini if unavailable on the configured endpoint.
    """
    if not GEMINI_API_KEY:
        return None

    base_endpoint = (GEMINI_CUSTOM_ENDPOINT or "https://generativelanguage.googleapis.com").rstrip("/")
    for suffix in ("/v1beta/interactions", "/v1beta"):
        if base_endpoint.endswith(suffix):
            base_endpoint = base_endpoint[:-len(suffix)]
            break
    if not base_endpoint.startswith(("http://", "https://")):
        logging.error(f"Invalid GEMINI_CUSTOM_ENDPOINT scheme: {base_endpoint}")
        return None
    url = f"{base_endpoint}/v1beta/interactions"
    wav_b64 = base64.b64encode(wav_bytes).decode("utf-8")

    models_to_try = []
    for m in (GEMINI_TRANSCRIBE_MODEL, "gemini-transcribe-1", "gemini-3.8-flash"):
        if m and m not in models_to_try:
            models_to_try.append(m)

    lang_codes = _build_language_codes(language)
    llm_prompt = _build_llm_prompt(language, smart_mode=smart_mode, custom_vocab=custom_vocab)

    for model_name in models_to_try:
        if _is_dedicated_transcribe_model(model_name):
            transcription_cfg = {
                "mode": "smart" if smart_mode else "verbatim",
                "language_codes": lang_codes,
            }
            if custom_vocab:
                transcription_cfg["custom_vocabulary"] = list(custom_vocab[:1000])
            payload = {
                "model": model_name,
                "store": False,
                "generation_config": {
                    "transcription_config": transcription_cfg,
                },
                "input": [
                    {"type": "audio", "data": wav_b64, "mime_type": "audio/wav"}
                ],
            }
        else:
            payload = {
                "model": model_name,
                "store": False,
                "generation_config": {
                    "thinking_level": "low",
                },
                "input": [
                    {"type": "text", "text": llm_prompt},
                    {"type": "audio", "data": wav_b64, "mime_type": "audio/wav"},
                ],
            }

        data_bytes = json.dumps(payload).encode("utf-8")
        for attempt in range(2):
            try:
                req = urllib.request.Request(
                    url,
                    data=data_bytes,
                    headers={
                        "Content-Type": "application/json",
                        "x-goog-api-key": GEMINI_API_KEY,
                    },
                )
                with urllib.request.urlopen(req, timeout=HTTP_REQUEST_TIMEOUT) as resp:
                    res = json.loads(resp.read().decode("utf-8", errors="replace"))
                    extracted = _extract_interaction_text(res)
                    if extracted is not None:
                        return extracted
                    logging.warning(f"Gemini interaction returned error status for {model_name}: {res.get('status')}")
                    break
            except urllib.error.HTTPError as e:
                err_body = ""
                try:
                    err_body = e.read().decode("utf-8", errors="replace")
                except Exception:
                    pass
                logging.warning(f"Gemini API request failed for {model_name} (HTTP {e.code}): {err_body}")
                if e.code in (401, 403) or (e.code == 400 and "API_KEY_INVALID" in err_body):
                    return None
                if e.code in (429, 500, 502, 503, 504) and attempt == 0:
                    time.sleep(0.8)
                    continue
                break
            except Exception as e:
                logging.warning(f"Gemini transcription error with {model_name}: {e}")
                break

    return None


def transcribe_gemini(audio_data, language="fa-IR", smart_mode=True, custom_vocab=None):
    """Wrapper accepting speech_recognition.AudioData."""
    wav_bytes = audio_data.get_wav_data(convert_rate=16000, convert_width=2)
    return transcribe_gemini_wav(
        wav_bytes,
        language=language,
        smart_mode=smart_mode,
        custom_vocab=custom_vocab,
    )


def _write_text_safe(path, content):
    """Atomic-preferred text write with bounded Windows retry against FileRead sharing locks."""
    tmp_path = f"{path}.tmp.{os.getpid()}.{threading.get_ident()}"
    for attempt in range(5):
        try:
            with open(tmp_path, "w", encoding="utf-8") as f:
                f.write(content)
            os.replace(tmp_path, path)
            return True
        except OSError:
            try:
                if os.path.exists(tmp_path):
                    os.remove(tmp_path)
            except OSError:
                pass
            try:
                with open(path, "w", encoding="utf-8") as f:
                    f.write(content)
                return True
            except OSError:
                time.sleep(0.02 * (attempt + 1))
    return False


def _append_line_safe(path, text):
    """Normalize newlines to a single line and append with bounded Windows retry."""
    clean = " ".join(str(text).splitlines()).strip()
    if not clean:
        return True
    for attempt in range(5):
        try:
            with open(path, "a", encoding="utf-8") as f:
                f.write(clean + "\n")
                f.flush()
            return True
        except OSError:
            time.sleep(0.02 * (attempt + 1))
    return False


def save_failed_wav(wav_bytes, max_keep=5):
    """Persist failed utterance audio to data/failed/ so the user can retry without re-speaking."""
    try:
        os.makedirs(FAILED_DIR, exist_ok=True)
        ns_total = time.time_ns()
        stamp = time.strftime("%Y%m%d_%H%M%S", time.localtime(ns_total // 1_000_000_000))
        ns = ns_total % 1_000_000_000
        fname = f"failed_{stamp}_{ns:09d}.wav"
        wav_path = os.path.join(FAILED_DIR, fname)
        with open(wav_path, "wb") as f:
            f.write(wav_bytes)
        _write_text_safe(os.path.join(FAILED_DIR, "latest.txt"), fname)

        # Prune oldest failed files beyond max_keep
        wavs = sorted(
            os.path.join(FAILED_DIR, name)
            for name in os.listdir(FAILED_DIR)
            if name.startswith("failed_") and name.endswith(".wav")
        )
        for old_path in wavs[:-max_keep]:
            try:
                os.remove(old_path)
            except OSError:
                pass
        return wav_path
    except Exception as e:
        logging.error(f"Failed to save recovery WAV: {e}")
        return None


class StatusTracker:
    """Thread-safe status writer shared between capture loop and recognition worker."""

    def __init__(self, status_flag):
        self.status_flag = status_flag
        self._lock = threading.Lock()
        self._speaking = False
        self._in_flight = 0
        self._error = ""
        self._last_written = None

    def _compute_state(self):
        if self._speaking:
            return "1"
        if self._in_flight > 0:
            return "2"
        if self._error:
            return f"E:{self._error}"
        return "0"

    def _flush_locked(self):
        if not self.status_flag:
            return
        state = self._compute_state()
        if state == self._last_written:
            return
        if _write_text_safe(self.status_flag, state):
            self._last_written = state

    def set_speaking(self, speaking):
        with self._lock:
            self._speaking = bool(speaking)
            if self._speaking:
                self._error = ""
            self._flush_locked()

    def begin_processing(self):
        with self._lock:
            self._in_flight += 1
            self._error = ""
            self._flush_locked()

    def end_processing(self, error_msg=""):
        with self._lock:
            self._in_flight = max(0, self._in_flight - 1)
            if error_msg:
                self._error = error_msg
            self._flush_locked()

    def set_fatal_error(self, error_msg):
        with self._lock:
            self._speaking = False
            self._error = error_msg
            self._flush_locked()


def set_status(status_flag, speaking):
    """Backwards-compatible helper for StatusTracker or plain path."""
    if isinstance(status_flag, StatusTracker):
        status_flag.set_speaking(speaking)
        return
    if not status_flag:
        return
    try:
        with open(status_flag, "w", encoding="utf-8") as f:
            f.write("1" if speaking else "0")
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

        energy = _rms_energy(buffer, source.SAMPLE_WIDTH)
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

        energy = _rms_energy(buffer, source.SAMPLE_WIDTH)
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
                chunk_size = int(source.SAMPLE_RATE * 0.064)  # ~1024 frames at 16kHz
                bytes_per_chunk = chunk_size * source.SAMPLE_WIDTH
                speech_bytes = bytearray()

                for i in range(0, len(raw_audio), bytes_per_chunk):
                    chunk = raw_audio[i:i + bytes_per_chunk]
                    if len(chunk) < source.SAMPLE_WIDTH:
                        continue

                    chunk_np = np.frombuffer(chunk, dtype=np.int16)
                    chunk_np_float = chunk_np.astype(np.float32)
                    energy = np.sqrt(np.mean(chunk_np_float ** 2))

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
            feature_dim=80,
        ),
    )
    return sherpa_onnx.OnlineRecognizer(config)


def run_retry_wav(wav_path, output_path, language, smart_mode, custom_vocab):
    """One-shot retry of a previously failed WAV file."""
    if not os.path.exists(wav_path):
        logging.error(f"Retry WAV not found: {wav_path}")
        return 1
    with open(wav_path, "rb") as f:
        wav_bytes = f.read()

    text = None
    if GEMINI_API_KEY:
        try:
            text = transcribe_gemini_wav(
                wav_bytes,
                language=language,
                smart_mode=smart_mode,
                custom_vocab=custom_vocab,
            )
        except Exception as e:
            logging.error(f"Retry Gemini transcription failed: {e}")

    if text is None:
        try:
            recognizer = sr.Recognizer()
            with sr.AudioFile(wav_path) as source:
                audio = recognizer.record(source)
            text = recognizer.recognize_google(audio, language=language)
        except Exception as e:
            logging.error(f"Retry fallback failed: {e}")
            return 1

    if not text:
        return 1

    if not _append_line_safe(output_path, text):
        return 1
    try:
        os.remove(wav_path)
    except OSError:
        pass

    # Refresh or remove data/failed/latest.txt so subsequent retries don't hit a stale path
    latest_ref = os.path.join(FAILED_DIR, "latest.txt")
    try:
        remaining = sorted(
            name
            for name in os.listdir(FAILED_DIR)
            if name.startswith("failed_") and name.endswith(".wav")
        ) if os.path.isdir(FAILED_DIR) else []
        if remaining:
            _write_text_safe(latest_ref, remaining[-1])
        elif os.path.exists(latest_ref):
            os.remove(latest_ref)
    except OSError:
        pass
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output",           required=True)
    parser.add_argument("--stop-flag",        default=None)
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
    parser.add_argument("--smart-mode",       type=str, default="1")
    parser.add_argument("--one-shot",         type=int, default=0)
    parser.add_argument("--retry-wav",        type=str, default=None)
    args = parser.parse_args()

    smart_mode = args.smart_mode != "0"
    custom_vocab = load_custom_vocab()

    if args.retry_wav:
        code = run_retry_wav(args.retry_wav, args.output, args.lang, smart_mode, custom_vocab)
        sys.exit(code)

    if not args.stop_flag:
        logging.error("--stop-flag is required unless --retry-wav is provided")
        sys.exit(2)

    recognizer = sr.Recognizer()
    recognizer.pause_threshold          = args.pause_threshold
    # speech_recognition asserts pause_threshold >= non_speaking_duration;
    # clamp so any settings combo (e.g. buffer > pause) can't crash startup.
    recognizer.non_speaking_duration    = min(args.buffer, args.pause_threshold)
    recognizer.phrase_threshold         = 0.2
    recognizer.energy_threshold         = args.energy_threshold
    recognizer.dynamic_energy_threshold = False

    status_tracker = StatusTracker(args.status_flag)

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
    # the network call. A blocking call here would deafen the mic for the call's
    # duration and drop the start of the next phrase.
    recog_queue = queue.Queue()

    def recognition_worker():
        import importlib.util

        persian_itn = None
        if args.offline_mode == "1" and offline_recognizer is not None:
            itn_path = os.path.join(PROJECT_ROOT, "models", "shenava-rizeh", "persian_itn.py")
            if os.path.exists(itn_path):
                try:
                    spec = importlib.util.spec_from_file_location("persian_itn", itn_path)
                    if spec is not None and spec.loader is not None:
                        module = importlib.util.module_from_spec(spec)
                        spec.loader.exec_module(module)
                        persian_itn = module
                except Exception as e:
                    persian_itn = None
                    logging.error(f"Failed to load ITN module: {e}")

        while True:
            audio = recog_queue.get()
            if audio is None:   # shutdown sentinel
                break
            status_tracker.begin_processing()
            err_for_hud = ""
            wav_bytes = None
            try:
                if args.offline_mode == "1" and offline_recognizer is not None:
                    import numpy as np
                    pcm_bytes = audio.get_raw_data(convert_rate=16000, convert_width=2)
                    samples = np.frombuffer(pcm_bytes, dtype=np.int16).astype(np.float32) / 32768.0

                    stream = offline_recognizer.create_stream()
                    stream.accept_waveform(16000, samples)
                    stream.input_finished()

                    while offline_recognizer.is_ready(stream):
                        offline_recognizer.decode_stream(stream)
                    raw_res = offline_recognizer.get_result(stream)
                    text = (raw_res.text if hasattr(raw_res, "text") else str(raw_res)).strip()

                    if persian_itn is not None and text:
                        try:
                            text = persian_itn.text_to_digit(text)
                        except Exception as e:
                            logging.error(f"Failed to apply ITN: {e}")
                else:
                    wav_bytes = audio.get_wav_data(convert_rate=16000, convert_width=2)
                    text = None
                    if GEMINI_API_KEY:
                        try:
                            text = transcribe_gemini_wav(
                                wav_bytes,
                                language=args.lang,
                                smart_mode=smart_mode,
                                custom_vocab=custom_vocab,
                            )
                        except Exception as e:
                            logging.error(f"Gemini transcription failed: {e}")

                    # Fallback to standard Google Speech Recognition if Gemini didn't yield text
                    if text is None:
                        text = recognizer.recognize_google(audio, language=args.lang)

                if text:
                    _append_line_safe(args.output, text)
            except sr.UnknownValueError:
                pass   # nothing intelligible in this phrase — normal, not logged
            except sr.RequestError as e:
                logging.error(f"Google API request failed: {e}")
                saved = save_failed_wav(wav_bytes) if wav_bytes else None
                err_for_hud = "خطای اتصال (صوت ذخیره شد)" if saved else "خطای اتصال به سرور"
            except Exception:
                logging.exception("recognition failed")
                saved = save_failed_wav(wav_bytes) if wav_bytes else None
                err_for_hud = "خطای پردازش (صوت ذخیره شد)" if saved else "خطا در پردازش صدا"
            finally:
                status_tracker.end_processing(err_for_hud)

    worker = threading.Thread(target=recognition_worker, daemon=True)
    worker.start()

    logging.info(
        "dictation started (lang=%s, smart=%s, vocab=%d, pause=%s, energy=%s, timeout=%s)",
        args.lang, smart_mode, len(custom_vocab), args.pause_threshold, args.energy_threshold, args.timeout,
    )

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
                        status_flag=status_tracker,
                        gmm_model=gmm_model,
                        gmm_threshold=gmm_threshold,
                    )
                    first_phrase = False
                except sr.WaitTimeoutError:
                    # Timeout exceeded (initial or idle). Stop dictation.
                    break

                if not audio:
                    continue

                # Hand off to the worker.
                recog_queue.put(audio)
                if args.one_shot:
                    # Immediately release the microphone after the first phrase.
                    break

    except Exception:
        logging.exception("dictation crashed")
        status_tracker.set_fatal_error("خطای میکروفون یا برنامه")
    finally:
        status_tracker.set_speaking(False)
        recog_queue.put(None)
        # Let queued phrases finish transcribing before the process exits, so
        # the last sentence still gets typed.
        worker.join(timeout=15)


if __name__ == "__main__":
    main()