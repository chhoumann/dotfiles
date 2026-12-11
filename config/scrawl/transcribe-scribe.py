#!/usr/bin/python3
"""Scrawl command transcriber: ElevenLabs Scribe v3 + Claude Haiku 5.5 cleanup.

Implements Scrawl's version-1 command transcriber protocol:
- Reads WAV path from argv[1] (or SCRAWL_AUDIO).
- Transcribes with ElevenLabs scribe_v3 (native word-level timestamps).
- Polishes filler words / punctuation via OpenRouter anthropic/claude-haiku-5.5
  while preserving word order, with graceful fallback to raw scribe_v3 on error.
- Realigns polished words onto scribe_v3 millisecond timestamps and builds
  sentence segments, strictly clamped to [0, audio_ms] with estimated=false.
"""

import difflib
import json
import os
import re
import sys
import urllib.error
import urllib.request
import uuid
import wave

ELEVENLABS_URL = "https://api.elevenlabs.io/v1/speech-to-text"
ELEVENLABS_MODEL = "scribe_v3"
OPENROUTER_URL = "https://openrouter.ai/api/v1/chat/completions"
POLISH_MODEL = "anthropic/claude-haiku-5.5"

POLISH_SYSTEM_PROMPT = (
    "You clean up raw voice-over transcripts from screen recordings made by a software engineer. "
    "Remove speech disfluencies (um, uh, false starts, repeated stutter words) and fix punctuation, "
    "capitalization, and clear software/UI terms (put quoted UI labels in quotes when natural). "
    "Preserve the speaker's exact meaning, wording, and chronological order. "
    "Do NOT summarize, do NOT add commentary, do NOT use em dashes, and do NOT invent facts. "
    "Return ONLY the cleaned transcript text."
)

WORD_RE = re.compile(r"\S+")
NORM_RE = re.compile(r"[^a-z0-9]+")
SENTENCE_END_RE = re.compile(r'[.!?]["\')\]]*$')


def default_secrets_path():
    override = os.environ.get("SCRAWL_SECRETS_FILE")
    if override:
        return os.path.expanduser(override)
    return os.path.join(os.path.expanduser("~"), ".config", "scrawl", "secrets.env")


def load_secrets(secrets_path=None):
    path = secrets_path if secrets_path is not None else default_secrets_path()
    secrets = {}
    if path and os.path.isfile(path):
        with open(path, "r", encoding="utf-8") as f:
            for raw in f:
                line = raw.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                k = k.strip()
                if k.startswith("export "):
                    k = k[7:].strip()
                v = v.strip()
                if len(v) >= 2 and v[0] == v[-1] and v[0] in ("'", '"'):
                    v = v[1:-1]
                if k:
                    secrets[k] = v
    for k in ("ELEVENLABS_API_KEY", "OPENROUTER_API_KEY"):
        if os.environ.get(k):
            secrets[k] = os.environ[k]
    return secrets


def wav_duration_ms(path):
    try:
        with wave.open(path, "rb") as wf:
            frames = wf.getnframes()
            rate = wf.getframerate()
            if rate > 0:
                return int(round((frames * 1000.0) / rate))
    except Exception:
        pass
    return None


def encode_multipart(fields, file_field, file_path):
    boundary = uuid.uuid4().hex
    chunks = []
    for key, val in fields:
        chunks.append(
            (
                '--{b}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'
            ).format(b=boundary, k=key, v=val).encode("utf-8")
        )
    with open(file_path, "rb") as f:
        data = f.read()
    filename = os.path.basename(file_path) or "audio.wav"
    filename = filename.replace('"', "").replace("\r", "").replace("\n", "") or "audio.wav"
    chunks.append(
        (
            '--{b}\r\nContent-Disposition: form-data; name="{k}"; filename="{fn}"\r\n'
            "Content-Type: audio/wav\r\n\r\n"
        ).format(b=boundary, k=file_field, fn=filename).encode("utf-8")
    )
    chunks.append(data)
    chunks.append("\r\n--{b}--\r\n".format(b=boundary).encode("utf-8"))
    return b"".join(chunks), "multipart/form-data; boundary=" + boundary


def call_elevenlabs(wav_path, api_key):
    fields = [
        ("model_id", ELEVENLABS_MODEL),
        ("timestamps_granularity", "word"),
        ("tag_audio_events", "false"),
    ]
    body, content_type = encode_multipart(fields, "file", wav_path)
    req = urllib.request.Request(
        ELEVENLABS_URL,
        data=body,
        headers={
            "xi-api-key": api_key,
            "Content-Type": content_type,
            "User-Agent": "scrawl-scribe-v3/1.0",
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=120) as resp:
        return json.loads(resp.read().decode("utf-8"))


def call_openrouter_polish(raw_text, api_key):
    payload = json.dumps(
        {
            "model": POLISH_MODEL,
            "temperature": 0.0,
            "messages": [
                {"role": "system", "content": POLISH_SYSTEM_PROMPT},
                {"role": "user", "content": raw_text},
            ],
        }
    ).encode("utf-8")
    req = urllib.request.Request(
        OPENROUTER_URL,
        data=payload,
        headers={
            "Authorization": "Bearer " + api_key,
            "Content-Type": "application/json",
            "HTTP-Referer": "https://scrawl.kitlangton.com",
            "X-Title": "Scrawl Scribe v3 Polish",
            "User-Agent": "scrawl-scribe-v3/1.0",
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=25) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    choices = data.get("choices") or []
    if not choices:
        return None
    content = (choices[0].get("message") or {}).get("content")
    if isinstance(content, str):
        cleaned = content.strip()
        if cleaned:
            return cleaned
    return None


def is_acceptable_polish(raw_text, polished):
    if not polished or not isinstance(polished, str):
        return False
    cleaned = polished.strip()
    if not cleaned:
        return False
    raw_len = len(raw_text)
    min_len = min(raw_len, max(4, int(raw_len * 0.35)))
    max_len = max(int(raw_len * 2.0) + 40, 80)
    return min_len <= len(cleaned) <= max_len


def norm_token(tok):
    return NORM_RE.sub("", tok.lower())


def extract_raw_words(el_resp, max_ms):
    clamp_max = max(0, max_ms) if max_ms is not None else None
    out = []
    for item in el_resp.get("words") or []:
        if item.get("type") != "word":
            continue
        text = (item.get("text") or "").strip()
        if not text:
            continue
        start = item.get("start")
        end = item.get("end")
        if start is None or end is None:
            continue
        try:
            start_s = float(start)
            end_s = float(end)
        except (TypeError, ValueError):
            continue
        t0 = max(0, int(round(start_s * 1000.0)))
        t1 = max(t0, int(round(end_s * 1000.0)))
        if clamp_max is not None:
            t0 = min(t0, clamp_max)
            t1 = min(max(t0, t1), clamp_max)
        out.append({"t0": t0, "t1": t1, "text": text})
    return out


def realign_words(polished_text, raw_words, max_ms):
    tokens = WORD_RE.findall(polished_text)
    if not tokens or not raw_words:
        return []

    raw_norms = [norm_token(w["text"]) for w in raw_words]
    pol_norms = [norm_token(t) for t in tokens]

    sm = difflib.SequenceMatcher(None, raw_norms, pol_norms, autojunk=False)
    aligned = [None] * len(tokens)

    for tag, i1, i2, j1, j2 in sm.get_opcodes():
        if tag == "equal":
            for k in range(j2 - j1):
                rw = raw_words[i1 + k]
                aligned[j1 + k] = (rw["t0"], rw["t1"])
        elif tag == "replace":
            span_start = raw_words[i1]["t0"]
            span_end = raw_words[i2 - 1]["t1"]
            count = j2 - j1
            if span_end < span_start:
                span_end = span_start
            dur = span_end - span_start
            for k in range(count):
                w0 = span_start + int(round((dur * k) / float(count)))
                w1 = span_start + int(round((dur * (k + 1)) / float(count)))
                aligned[j1 + k] = (w0, max(w0, w1))
        elif tag == "insert":
            prev_t = raw_words[i1 - 1]["t1"] if i1 > 0 else raw_words[0]["t0"]
            next_t = raw_words[i1]["t0"] if i1 < len(raw_words) else raw_words[-1]["t1"]
            if next_t < prev_t:
                next_t = prev_t
            count = j2 - j1
            dur = next_t - prev_t
            for k in range(count):
                w0 = prev_t + int(round((dur * k) / float(count)))
                w1 = prev_t + int(round((dur * (k + 1)) / float(count)))
                aligned[j1 + k] = (w0, max(w0, w1))

    # Fill any gaps defensively and enforce monotonic, clamped integer ms spans.
    result = []
    last_t0 = 0
    upper_bound = (
        max(0, max_ms)
        if max_ms is not None
        else max(0, max(w["t1"] for w in raw_words))
    )
    for idx, tok in enumerate(tokens):
        pair = aligned[idx]
        if pair is None:
            t0 = last_t0
            t1 = last_t0
        else:
            t0, t1 = pair
        t0 = max(last_t0, int(t0))
        t1 = max(t0, int(t1))
        t0 = min(t0, upper_bound)
        t1 = min(max(t0, t1), upper_bound)
        last_t0 = t0
        result.append({"t0": t0, "t1": t1, "text": tok})
    return result


def build_segments(words):
    if not words:
        return []
    segments = []
    buf = []
    for w in words:
        buf.append(w)
        if SENTENCE_END_RE.search(w["text"]):
            seg_t0 = buf[0]["t0"]
            seg_t1 = max(seg_t0, max(x["t1"] for x in buf))
            segments.append(
                {
                    "t0": seg_t0,
                    "t1": seg_t1,
                    "text": " ".join(x["text"] for x in buf),
                }
            )
            buf = []
    if buf:
        seg_t0 = buf[0]["t0"]
        seg_t1 = max(seg_t0, max(x["t1"] for x in buf))
        segments.append(
            {
                "t0": seg_t0,
                "t1": seg_t1,
                "text": " ".join(x["text"] for x in buf),
            }
        )
    return segments


def transcribe(
    wav_path,
    secrets=None,
    elevenlabs_fn=call_elevenlabs,
    polish_fn=call_openrouter_polish,
):
    resolved_secrets = secrets if secrets is not None else load_secrets()
    el_key = resolved_secrets.get("ELEVENLABS_API_KEY")
    if not el_key:
        raise RuntimeError("Missing ELEVENLABS_API_KEY")

    audio_ms = wav_duration_ms(wav_path)
    el_resp = elevenlabs_fn(wav_path, el_key)
    raw_text = (el_resp.get("text") or "").strip()

    if not raw_text:
        return {"version": 1, "model": ELEVENLABS_MODEL, "text": ""}

    raw_words = extract_raw_words(el_resp, audio_ms)
    final_text = raw_text
    model_label = ELEVENLABS_MODEL

    or_key = resolved_secrets.get("OPENROUTER_API_KEY")
    if or_key:
        try:
            polished = polish_fn(raw_text, or_key)
            if is_acceptable_polish(raw_text, polished):
                final_text = polished.strip()
                model_label = "{0}+{1}".format(ELEVENLABS_MODEL, POLISH_MODEL)
        except Exception:
            pass

    if model_label == ELEVENLABS_MODEL:
        final_words = raw_words
    else:
        final_words = realign_words(final_text, raw_words, audio_ms)

    segments = build_segments(final_words)
    return {
        "version": 1,
        "model": model_label,
        "text": final_text,
        "estimated": False if final_words else True,
        "segments": segments,
        "words": final_words,
    }


def main():
    wav_path = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("SCRAWL_AUDIO", "")
    if not wav_path or not os.path.isfile(wav_path):
        sys.stderr.write("scrawl transcriber: audio file not found\n")
        sys.exit(2)

    secrets = load_secrets()
    if not secrets.get("ELEVENLABS_API_KEY"):
        sys.stderr.write("scrawl transcriber: ELEVENLABS_API_KEY is not set\n")
        sys.exit(3)

    output = transcribe(wav_path, secrets=secrets)
    json.dump(output, sys.stdout, ensure_ascii=False)


if __name__ == "__main__":
    main()
