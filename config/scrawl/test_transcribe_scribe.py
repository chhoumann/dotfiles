#!/usr/bin/python3
"""Unit tests for config/scrawl/transcribe-scribe.py (stdlib-only)."""

import importlib.machinery
import importlib.util
import io
import json
import os
import subprocess
import tempfile
import unittest
from unittest import mock
import wave


SCRIPT_PATH = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "transcribe-scribe.py"
)


def load_module():
    loader = importlib.machinery.SourceFileLoader("transcribe_scribe", SCRIPT_PATH)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


ts = load_module()


def write_silent_wav(path, duration_ms=1000, rate=16000):
    frames = int(round((duration_ms * rate) / 1000.0))
    with wave.open(path, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(rate)
        wf.writeframes(b"\x00\x00" * frames)


class TestLoadSecrets(unittest.TestCase):
    def test_parses_env_file_and_env_override(self):
        with tempfile.TemporaryDirectory() as tmp:
            secrets_file = os.path.join(tmp, "secrets.env")
            with open(secrets_file, "w", encoding="utf-8") as f:
                f.write(
                    "# comment\n"
                    "\n"
                    "ELEVENLABS_API_KEY=el_from_file\n"
                    'export OPENROUTER_API_KEY="or_from_file"\n'
                    "OTHER_KEY='single_quoted'\n"
                )
            old_el = os.environ.pop("ELEVENLABS_API_KEY", None)
            old_or = os.environ.pop("OPENROUTER_API_KEY", None)
            try:
                parsed = ts.load_secrets(secrets_file)
                self.assertEqual(parsed["ELEVENLABS_API_KEY"], "el_from_file")
                self.assertEqual(parsed["OPENROUTER_API_KEY"], "or_from_file")
                self.assertEqual(parsed["OTHER_KEY"], "single_quoted")

                os.environ["OPENROUTER_API_KEY"] = "or_from_env"
                parsed2 = ts.load_secrets(secrets_file)
                self.assertEqual(parsed2["ELEVENLABS_API_KEY"], "el_from_file")
                self.assertEqual(parsed2["OPENROUTER_API_KEY"], "or_from_env")
            finally:
                os.environ.pop("ELEVENLABS_API_KEY", None)
                os.environ.pop("OPENROUTER_API_KEY", None)
                if old_el is not None:
                    os.environ["ELEVENLABS_API_KEY"] = old_el
                if old_or is not None:
                    os.environ["OPENROUTER_API_KEY"] = old_or

    def test_default_secrets_path_uses_home(self):
        old_home = os.environ.get("HOME")
        old_override = os.environ.pop("SCRAWL_SECRETS_FILE", None)
        try:
            with tempfile.TemporaryDirectory() as fake_home:
                os.environ["HOME"] = fake_home
                expected = os.path.join(fake_home, ".config", "scrawl", "secrets.env")
                self.assertEqual(ts.default_secrets_path(), expected)
        finally:
            if old_home is not None:
                os.environ["HOME"] = old_home
            if old_override is not None:
                os.environ["SCRAWL_SECRETS_FILE"] = old_override


class TestExtractAndClamp(unittest.TestCase):
    def test_extract_raw_words_filters_and_clamps(self):
        el_resp = {
            "words": [
                {"type": "word", "text": "hello", "start": -0.05, "end": 0.4},
                {"type": "spacing", "text": " ", "start": 0.4, "end": 0.5},
                {"type": "audio_event", "text": "(sigh)", "start": 0.5, "end": 0.6},
                {"type": "word", "text": "  ", "start": 0.6, "end": 0.7},
                {"type": "word", "text": "bad", "start": "oops", "end": 0.8},
                {"type": "word", "text": "world", "start": 0.8, "end": 1.25},
                {"type": "word", "text": "over", "start": 1.5, "end": 1.9},
            ]
        }
        words = ts.extract_raw_words(el_resp, max_ms=1000)
        self.assertEqual(
            words,
            [
                {"t0": 0, "t1": 400, "text": "hello"},
                {"t0": 800, "t1": 1000, "text": "world"},
                {"t0": 1000, "t1": 1000, "text": "over"},
            ],
        )


class TestRealignWords(unittest.TestCase):
    def test_removes_fillers_and_preserves_timestamps(self):
        raw = [
            {"t0": 100, "t1": 250, "text": "um"},
            {"t0": 300, "t1": 500, "text": "open"},
            {"t0": 520, "t1": 650, "text": "uh"},
            {"t0": 700, "t1": 900, "text": "the"},
            {"t0": 920, "t1": 1300, "text": "settings"},
        ]
        realigned = ts.realign_words('Open the "Settings".', raw, max_ms=1500)
        self.assertEqual(
            realigned,
            [
                {"t0": 300, "t1": 500, "text": "Open"},
                {"t0": 700, "t1": 900, "text": "the"},
                {"t0": 920, "t1": 1300, "text": '"Settings".'},
            ],
        )

    def test_replace_and_insert_and_clamping(self):
        raw = [
            {"t0": 100, "t1": 300, "text": "click"},
            {"t0": 350, "t1": 650, "text": "signin"},
            {"t0": 700, "t1": 1400, "text": "now"},
        ]
        realigned = ts.realign_words("First click Sign In right now!", raw, max_ms=1000)
        self.assertEqual(len(realigned), 6)
        self.assertEqual(realigned[1]["text"], "click")
        self.assertEqual((realigned[1]["t0"], realigned[1]["t1"]), (100, 300))
        prev_t0 = 0
        for w in realigned:
            self.assertGreaterEqual(w["t0"], prev_t0)
            self.assertGreaterEqual(w["t1"], w["t0"])
            self.assertLessEqual(w["t0"], 1000)
            self.assertLessEqual(w["t1"], 1000)
            prev_t0 = w["t0"]

    def test_empty_inputs(self):
        self.assertEqual(ts.realign_words("", [{"t0": 0, "t1": 100, "text": "hi"}], 100), [])
        self.assertEqual(ts.realign_words("hi", [], 100), [])


class TestBuildSegments(unittest.TestCase):
    def test_sentence_boundaries_and_trailing_clause(self):
        words = [
            {"t0": 0, "t1": 200, "text": "Click"},
            {"t0": 210, "t1": 500, "text": '"Save."'},
            {"t0": 600, "t1": 800, "text": "Done!"},
            {"t0": 900, "t1": 1100, "text": "Next"},
            {"t0": 1150, "t1": 1400, "text": "step"},
        ]
        segs = ts.build_segments(words)
        self.assertEqual(
            segs,
            [
                {"t0": 0, "t1": 500, "text": 'Click "Save."'},
                {"t0": 600, "t1": 800, "text": "Done!"},
                {"t0": 900, "t1": 1400, "text": "Next step"},
            ],
        )

    def test_empty_words(self):
        self.assertEqual(ts.build_segments([]), [])


class TestTranscribeAndFallback(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.wav_path = os.path.join(self.tmp.name, "sample.wav")
        write_silent_wav(self.wav_path, duration_ms=1500)
        self.el_resp = {
            "text": "um open the settings panel please",
            "words": [
                {"type": "word", "text": "um", "start": 0.0, "end": 0.2},
                {"type": "word", "text": "open", "start": 0.25, "end": 0.5},
                {"type": "word", "text": "the", "start": 0.55, "end": 0.7},
                {"type": "word", "text": "settings", "start": 0.75, "end": 1.1},
                {"type": "word", "text": "panel", "start": 1.15, "end": 1.4},
                {"type": "word", "text": "please", "start": 1.42, "end": 1.8},
            ],
        }

    def tearDown(self):
        self.tmp.cleanup()

    def test_happy_path_with_polish(self):
        out = ts.transcribe(
            self.wav_path,
            secrets={"ELEVENLABS_API_KEY": "k1", "OPENROUTER_API_KEY": "k2"},
            elevenlabs_fn=lambda p, k: self.el_resp,
            polish_fn=lambda text, k: 'Open the "Settings" panel, please.',
        )
        self.assertEqual(out["version"], 1)
        self.assertEqual(out["model"], "scribe_v3+anthropic/claude-haiku-5.5")
        self.assertEqual(out["text"], 'Open the "Settings" panel, please.')
        self.assertFalse(out["estimated"])
        self.assertEqual(len(out["words"]), 5)
        self.assertEqual(out["words"][-1]["t1"], 1500)
        self.assertEqual(len(out["segments"]), 1)
        self.assertEqual(out["segments"][0]["t1"], 1500)

    def test_fallback_without_openrouter_key(self):
        called = []
        out = ts.transcribe(
            self.wav_path,
            secrets={"ELEVENLABS_API_KEY": "k1"},
            elevenlabs_fn=lambda p, k: self.el_resp,
            polish_fn=lambda text, k: called.append(text),
        )
        self.assertEqual(called, [])
        self.assertEqual(out["model"], "scribe_v3")
        self.assertEqual(out["text"], self.el_resp["text"])
        self.assertFalse(out["estimated"])
        self.assertEqual(len(out["words"]), 6)

    def test_fallback_on_polish_exception(self):
        def boom(text, key):
            raise RuntimeError("network timeout")

        out = ts.transcribe(
            self.wav_path,
            secrets={"ELEVENLABS_API_KEY": "k1", "OPENROUTER_API_KEY": "k2"},
            elevenlabs_fn=lambda p, k: self.el_resp,
            polish_fn=boom,
        )
        self.assertEqual(out["model"], "scribe_v3")
        self.assertEqual(out["text"], self.el_resp["text"])

    def test_fallback_on_truncated_or_expanded_polish(self):
        for bad in ("", "ok", "x" * 500):
            out = ts.transcribe(
                self.wav_path,
                secrets={"ELEVENLABS_API_KEY": "k1", "OPENROUTER_API_KEY": "k2"},
                elevenlabs_fn=lambda p, k: self.el_resp,
                polish_fn=lambda text, k, b=bad: b,
            )
            self.assertEqual(out["model"], "scribe_v3")
            self.assertEqual(out["text"], self.el_resp["text"])

    def test_empty_transcript(self):
        out = ts.transcribe(
            self.wav_path,
            secrets={"ELEVENLABS_API_KEY": "k1"},
            elevenlabs_fn=lambda p, k: {"text": "   ", "words": []},
        )
        self.assertEqual(out, {"version": 1, "model": "scribe_v3", "text": ""})

    def test_openrouter_polish_omits_unsupported_sampling_params(self):
        captured = {}

        class FakeResp(io.BytesIO):
            def __enter__(self):
                return self

            def __exit__(self, *args):
                self.close()

        def fake_urlopen(req, timeout=None):
            captured["body"] = json.loads(req.data.decode("utf-8"))
            captured["timeout"] = timeout
            return FakeResp(
                json.dumps(
                    {"choices": [{"message": {"content": "Open the settings panel."}}]}
                ).encode("utf-8")
            )

        with mock.patch.object(ts.urllib.request, "urlopen", side_effect=fake_urlopen):
            cleaned = ts.call_openrouter_polish("um open the settings panel", "test-key")

        self.assertEqual(cleaned, "Open the settings panel.")
        self.assertEqual(captured["body"]["model"], ts.POLISH_MODEL)
        self.assertNotIn("temperature", captured["body"])
        self.assertNotIn("top_p", captured["body"])
        self.assertNotIn("top_k", captured["body"])

    def test_cli_exit_codes(self):
        env = {"HOME": self.tmp.name, "PATH": os.environ.get("PATH", "/usr/bin:/bin")}
        r_missing_file = subprocess.run(
            ["/usr/bin/python3", SCRIPT_PATH, os.path.join(self.tmp.name, "nope.wav")],
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(r_missing_file.returncode, 2)

        r_missing_key = subprocess.run(
            ["/usr/bin/python3", SCRIPT_PATH, self.wav_path],
            env=env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(r_missing_key.returncode, 3)


if __name__ == "__main__":
    unittest.main()
