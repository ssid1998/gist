"""Local speech-to-text adapter for Vexa: MLX Whisper behind /v1/audio/transcriptions.

Runs on the Mac (Apple GPU), listens on 127.0.0.1 only, requires a bearer token, reads a model that
is already on disk and never downloads. Audio stays in memory; transcript text is never logged.

An optional dictionary file (gist's custom words) nudges recognition through Whisper's prompt and applies
"heard as -> write as" corrections. It is re-read whenever it changes.
"""
import argparse
import hmac
import io
import json
import logging
import os
import queue
import re
import signal
import threading
import time
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np

SAMPLE_RATE = 16000
MAX_BODY = 32 * 1024 * 1024
MAX_SECONDS = 600
QUEUE_LIMIT = 8
WAIT_SECONDS = 28  # Vexa's client gives up after 30 s
SILENCE_RMS = 0.003  # loudest 30 ms below about -50 dBFS counts as silence
GLOSSARY_TOKENS = 150  # Whisper keeps about 223 prompt tokens, the last ones; the word list goes last
# word characters, including Hindi vowel signs (which \w leaves out) but not the danda
WORD = r"\w\u0900-\u0963\u0966-\u097F"
log = logging.getLogger("stt-turbo")


class BadRequest(Exception):
    pass


def parse_multipart(content_type, body):
    """Return (fields, files) from a multipart/form-data body without altering binary content."""
    kind, _, rest = content_type.partition(";")
    if kind.strip().lower() != "multipart/form-data":
        raise BadRequest("expected multipart/form-data")
    boundary = None
    for item in rest.split(";"):
        name, _, value = item.strip().partition("=")
        if name.lower() == "boundary":
            boundary = value.strip('"')
    if not boundary:
        raise BadRequest("missing multipart boundary")
    fields, files = {}, {}
    for chunk in body.split(b"--" + boundary.encode("latin-1"))[1:]:
        if chunk.startswith(b"--"):
            break
        if chunk.startswith(b"\r\n"):
            chunk = chunk[2:]
        head, separator, payload = chunk.partition(b"\r\n\r\n")
        if not separator:
            raise BadRequest("malformed multipart part")
        if payload.endswith(b"\r\n"):
            payload = payload[:-2]
        name, filename = None, None
        for line in head.decode("utf-8", "replace").split("\r\n"):
            if line.lower().startswith("content-disposition:"):
                for item in line.split(";")[1:]:
                    key, _, value = item.strip().partition("=")
                    if key == "name":
                        name = value.strip('"')
                    elif key == "filename":
                        filename = value.strip('"')
        if name is None:
            raise BadRequest("multipart part without a name")
        if filename is None:
            fields[name] = payload.decode("utf-8", "replace")
        else:
            files[name] = payload
    return fields, files


def decode_wav(data):
    """Integer PCM WAV bytes to mono float32 at 16 kHz."""
    try:
        with wave.open(io.BytesIO(data)) as source:
            channels, width, rate, count = source.getparams()[:4]
            if not 1 <= channels <= 8 or width not in (1, 2, 4) or not 4000 <= rate <= 192000:
                raise BadRequest("unsupported WAV layout")
            if count > MAX_SECONDS * rate:
                raise BadRequest("audio is longer than %d seconds" % MAX_SECONDS)
            raw = source.readframes(count)
    except (wave.Error, EOFError):
        raise BadRequest("only integer PCM WAV audio is accepted")
    raw = raw[: len(raw) - len(raw) % (width * channels)]
    if width == 1:
        audio = (np.frombuffer(raw, np.uint8).astype(np.float32) - 128.0) / 128.0
    elif width == 2:
        audio = np.frombuffer(raw, "<i2").astype(np.float32) / 32768.0
    else:
        audio = np.frombuffer(raw, "<i4").astype(np.float32) / 2147483648.0
    if channels > 1:
        audio = audio.reshape(-1, channels).mean(axis=1)
    if rate != SAMPLE_RATE and audio.size:
        from scipy.signal import resample_poly

        common = np.gcd(rate, SAMPLE_RATE)
        audio = resample_poly(audio, SAMPLE_RATE // common, rate // common).astype(np.float32)
    return audio


def is_silent(audio):
    window = SAMPLE_RATE * 30 // 1000
    if audio.size < window:
        return True
    blocks = audio[: audio.size - audio.size % window].reshape(-1, window)
    return float(np.sqrt(np.mean(np.square(blocks), axis=1)).max()) < SILENCE_RMS


class Dictionary:
    """The words and corrections in gist's dictionary file."""

    def __init__(self, path):
        self.path = path
        self.stamp = None
        self.words, self.rules = [], []
        self.hinted = None  # how many words fit into the prompt, once counted
        self.lock = threading.Lock()

    def current(self):
        """(words, correction rules), re-read when the file changed. A broken file keeps the last good one."""
        if not self.path:
            return [], []
        with self.lock:
            try:
                info = os.stat(self.path)
                stamp = (info.st_mtime_ns, info.st_size, info.st_ino)
            except FileNotFoundError:
                stamp = None
            if stamp != self.stamp:
                self.stamp = stamp
                self.hinted = None
                if stamp is None:
                    self.words, self.rules = [], []
                else:
                    try:
                        with open(self.path, encoding="utf-8") as handle:
                            self.words, self.rules = read_dictionary(handle.read())
                    except (OSError, ValueError, TypeError, AttributeError) as error:
                        log.error("dictionary not read: %s", type(error).__name__)
            return self.words, self.rules


def read_dictionary(text):
    words, pairs = [], []
    for entry in json.loads(text)["entries"][:500]:
        word = " ".join(str(entry["word"]).split())[:80]
        if not word:
            continue
        words.append(word)
        for heard in list(entry.get("heard") or [])[:12]:
            heard = " ".join(str(heard).split())[:80]
            if len(heard) >= 2 and heard != word:
                pairs.append((heard, word))
    pairs.sort(key=lambda pair: -len(pair[0]))  # longer phrases first
    rules = []
    for heard, word in pairs:
        pattern = r"\s+".join(re.escape(part) for part in heard.split())
        rules.append((re.compile("(?<![%s])%s(?![%s])" % (WORD, pattern, WORD), re.IGNORECASE), word))
    return words, rules


def correct_text(text, rules):
    for pattern, word in rules:
        text = pattern.sub(lambda _: word, text)
    return text


def correct_words(words, rules):
    """The same corrections on timed words; a phrase spread over several words becomes one word."""
    for pattern, replacement in rules:
        position = 0
        while True:
            joined = "".join(w["word"] for w in words)
            match = pattern.search(joined, position)
            if not match:
                break
            ends, total = [], 0
            for w in words:
                total += len(w["word"])
                ends.append(total)
            first = next(i for i, end in enumerate(ends) if end > match.start())
            last = next(i for i, end in enumerate(ends) if end >= match.end())
            begin = ends[first] - len(words[first]["word"])
            merged = dict(words[first])
            merged["word"] = joined[begin:match.start()] + replacement + joined[match.end():ends[last]]
            merged["end"] = words[last]["end"]
            merged["probability"] = min(w.get("probability", 0.0) for w in words[first:last + 1])
            words[first:last + 1] = [merged]
            position = match.start() + len(replacement)
    return words


def parrots_the_list(segments, words):
    """True if a doubtful segment is mostly the listed words: the model may be reciting its prompt."""
    listed = {part for word in words for part in re.findall("[%s]+" % WORD, word.lower())}
    for segment in segments:
        said = re.findall("[%s]+" % WORD, segment.get("text", "").lower())
        doubtful = segment.get("no_speech_prob", 0.0) > 0.2 or segment.get("avg_logprob", 0.0) < -0.8
        if len(said) >= 3 and doubtful and sum(w in listed for w in said) >= 0.8 * len(said):
            return True
    return False


class Engine:
    """Owns the model on one thread (MLX GPU streams are per thread) and runs jobs one at a time."""

    def __init__(self, model_path, dictionary=None):
        self.model_path = model_path
        self.dictionary = dictionary or Dictionary(None)
        self.jobs = queue.Queue(maxsize=QUEUE_LIMIT)
        self.ready = threading.Event()
        threading.Thread(target=self._run, daemon=True, name="mlx").start()

    def _run(self):
        try:
            import mlx.core as mx
            import mlx_whisper
            from mlx_whisper.audio import N_FRAMES, log_mel_spectrogram, pad_or_trim
            from mlx_whisper.decoding import detect_language
            from mlx_whisper.tokenizer import LANGUAGES, get_tokenizer
            from mlx_whisper.transcribe import ModelHolder

            mx.set_cache_limit(512 * 1024 * 1024)
            model = ModelHolder.get_model(self.model_path, mx.float16)
            self.languages = set(LANGUAGES)
            tokenizer = get_tokenizer(model.is_multilingual, num_languages=model.num_languages, language="en", task="transcribe")

            def tokenizer_length(text):
                return len(tokenizer.encode(" " + text))

            def run(audio, options):
                language, probability = options["language"], 1.0
                if language is None:
                    mel = log_mel_spectrogram(audio, n_mels=model.dims.n_mels)
                    _, probs = detect_language(model, pad_or_trim(mel, N_FRAMES, axis=-2).astype(mx.float16))
                    language = max(probs, key=probs.get)
                    probability = float(probs[language])
                words, rules = self.dictionary.current()
                glossary = ""
                if words:
                    count = tokenizer_length  # words that fit, in the user's order
                    chosen = []
                    for word in words:
                        if count(", ".join(chosen + [word]) + ".") > GLOSSARY_TOKENS:
                            break
                        chosen.append(word)
                    self.dictionary.hinted = len(chosen)
                    glossary = ", ".join(chosen) + "." if chosen else ""

                def decode(prompt):
                    return mlx_whisper.transcribe(
                        audio,
                        path_or_hf_repo=self.model_path,
                        language=language,
                        task=options["task"],
                        initial_prompt=prompt,
                        word_timestamps=options["words"],
                        condition_on_previous_text=False,
                        temperature=(0.0, 0.4, 0.8),
                        verbose=None,
                    )

                result = decode(" ".join(p for p in (options["prompt"], glossary) if p) or None)
                if glossary and parrots_the_list(result.get("segments", []), words):
                    result = decode(options["prompt"])
                if rules:
                    result["text"] = correct_text(result.get("text", ""), rules)
                    for segment in result.get("segments", []):
                        segment["text"] = correct_text(segment.get("text", ""), rules)
                        if segment.get("words"):
                            segment["words"] = correct_words(segment["words"], rules)
                result["language"] = language
                result["language_probability"] = probability
                return result

            warm = np.random.default_rng(0).normal(0, 0.01, SAMPLE_RATE).astype(np.float32)
            run(warm, {"language": "en", "task": "transcribe", "prompt": None, "words": True})
        except Exception:
            log.exception("model failed to load")
            os._exit(1)
        self.ready.set()
        log.info("model ready")
        while True:
            job = self.jobs.get()
            if job["cancelled"]:
                continue
            try:
                job["result"] = run(job["audio"], job["options"])
            except Exception as error:  # keep serving; report without content
                log.error("transcription failed: %s", type(error).__name__)
                job["error"] = type(error).__name__
            job["done"].set()

    def transcribe(self, audio, options):
        job = {"audio": audio, "options": options, "done": threading.Event(), "cancelled": False}
        try:
            self.jobs.put_nowait(job)
        except queue.Full:
            return 503, "busy"
        if not job["done"].wait(WAIT_SECONDS):
            job["cancelled"] = True
            return 503, "busy"
        if "error" in job:
            return 500, job["error"]
        return 200, job["result"]


def number(value):
    value = float(value)
    return value if np.isfinite(value) else 0.0


def shape(result, duration, response_format, want_words):
    text = result.get("text", "").strip()
    if response_format == "text":
        return "text/plain; charset=utf-8", text.encode("utf-8")
    if response_format == "json":
        body = {"text": text}
    else:
        segments, words = [], []
        for index, item in enumerate(result.get("segments", [])):
            if not item.get("text", "").strip():
                continue
            segment = {
                "id": index,
                "seek": int(item.get("seek", 0)),
                "start": number(item["start"]),
                "end": min(number(item["end"]), duration),
                "text": item["text"],
                "temperature": number(item.get("temperature", 0.0)),
                "avg_logprob": number(item.get("avg_logprob", 0.0)),
                "compression_ratio": number(item.get("compression_ratio", 1.0)),
                "no_speech_prob": number(item.get("no_speech_prob", 0.0)),
            }
            if want_words:
                segment["words"] = [
                    {"word": w["word"], "start": number(w["start"]), "end": number(w["end"]),
                     "probability": number(w.get("probability", 0.0))}
                    for w in item.get("words", [])
                ]
                words.extend(segment["words"])
            segments.append(segment)
        body = {"task": "transcribe", "language": result.get("language"),
                "language_probability": number(result.get("language_probability", 0.0)),
                "duration": duration, "text": text, "segments": segments}
        if want_words:
            body["words"] = words
    return "application/json", json.dumps(body, ensure_ascii=False).encode("utf-8")


def make_handler(engine, token, port):
    allowed_hosts = {"%s:%d" % (name, port) for name in ("127.0.0.1", "localhost", "host.docker.internal")}

    class Handler(BaseHTTPRequestHandler):
        server_version = "stt-turbo"
        sys_version = ""
        timeout = 30

        def log_message(self, *args):
            pass

        def reply(self, status, payload, content_type="application/json", extra=None):
            if isinstance(payload, dict):
                payload = json.dumps(payload).encode()
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(payload)))
            for name, value in (extra or {}).items():
                self.send_header(name, value)
            self.end_headers()
            self.wfile.write(payload)

        def host_ok(self):
            if self.headers.get("Host", "") in allowed_hosts:
                return True
            self.reply(421, {"error": "unexpected host"})
            return False

        def do_GET(self):
            if not self.host_ok():
                return
            if self.path != "/health":
                return self.reply(404, {"error": "not found"})
            if not engine.ready.is_set():
                return self.reply(503, {"status": "loading"})
            words, rules = engine.dictionary.current()
            self.reply(200, {"status": "ok", "model": os.environ.get("STT_MODEL_NAME", "whisper-large-v3-turbo"),
                             "dictionary": {"words": len(words), "corrections": len(rules), "hinted": engine.dictionary.hinted}})

        def do_POST(self):
            if not self.host_ok():
                return
            if self.path != "/v1/audio/transcriptions":
                return self.reply(404, {"error": "not found"})
            given = self.headers.get("Authorization", "")
            if not hmac.compare_digest(given.encode("utf-8", "replace"), b"Bearer " + token):
                return self.reply(401, {"error": "missing or wrong token"})
            try:
                length = int(self.headers.get("Content-Length", ""))
            except ValueError:
                return self.reply(411, {"error": "length required"})
            if not 0 < length <= MAX_BODY:
                return self.reply(413, {"error": "audio too large"})
            body = self.rfile.read(length)
            if not engine.ready.is_set():
                return self.reply(503, {"error": "model is loading"}, extra={"Retry-After": "2"})
            started = time.time()
            try:
                fields, files = parse_multipart(self.headers.get("Content-Type", ""), body)
                if "file" not in files:
                    raise BadRequest("missing file")
                response_format = fields.get("response_format", "json")
                if response_format not in ("json", "text", "verbose_json"):
                    raise BadRequest("response_format must be json, text or verbose_json")
                language = fields.get("language", "").strip().lower() or None
                if language in ("auto", "unknown"):
                    language = None
                if language is not None and language not in engine.languages:
                    raise BadRequest("unsupported language code")
                task = fields.get("task", "transcribe")
                if task not in ("transcribe", "translate"):
                    raise BadRequest("unsupported task")
                audio = decode_wav(files["file"])
            except BadRequest as error:
                return self.reply(400, {"error": str(error)})
            duration = audio.size / SAMPLE_RATE
            want_words = "word" in fields.get("timestamp_granularities", "") + fields.get("timestamp_granularities[]", "")
            if is_silent(audio):
                result = {"text": "", "segments": [], "language": language or "en", "language_probability": 0.0}
            else:
                status, result = engine.transcribe(audio, {
                    "language": language, "task": task, "words": want_words,
                    "prompt": fields.get("prompt", "")[-600:] or None,
                })
                if status != 200:
                    log.warning("request rejected: %s (%.1fs audio)", result, duration)
                    return self.reply(status, {"error": result}, extra={"Retry-After": "2"})
            content_type, payload = shape(result, duration, response_format, want_words)
            log.info("audio=%.1fs took=%.2fs language=%s", duration, time.time() - started, result.get("language"))
            self.reply(200, payload, content_type)

    return Handler


class Server(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 64  # the default of 5 resets connections when many pieces arrive together

    def server_bind(self):  # skip the reverse DNS lookup of the standard class
        import socketserver

        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = "localhost", self.server_address[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", required=True, help="local model folder")
    parser.add_argument("--token-file", required=True)
    parser.add_argument("--port", type=int, default=8084)
    parser.add_argument("--dictionary", help="gist's custom words (JSON); may not exist yet")
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)
    if not os.path.isfile(os.path.join(args.model, "config.json")):
        raise SystemExit("model folder not found: " + args.model)
    if os.stat(args.token_file).st_mode & 0o077:
        raise SystemExit("token file must be readable by the owner only")
    with open(args.token_file, "rb") as handle:
        token = handle.read().strip()
    if len(token) < 24:
        raise SystemExit("token file is empty or too short")
    engine = Engine(args.model, Dictionary(args.dictionary))
    server = Server(("127.0.0.1", args.port), make_handler(engine, token, args.port))
    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
    log.info("listening on 127.0.0.1:%d", args.port)
    server.serve_forever()


if __name__ == "__main__":
    main()
