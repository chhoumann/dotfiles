# Scrawl Custom Transcriber

Version-1 command transcriber for [Scrawl](https://scrawl.kitlangton.com) using ElevenLabs Scribe v3 (`scribe_v3`) for word-level transcription and optional OpenRouter `anthropic/claude-haiku-5.5` cleanup for filler removal and punctuation.

## How It Works

1. `transcribe-scribe.py` runs with macOS system Python (`/usr/bin/python3`, standard library only, no third-party dependencies).
2. Sends the WAV file to ElevenLabs `scribe_v3` with word-level timestamps.
3. If `OPENROUTER_API_KEY` is configured, cleans disfluencies and punctuation via `anthropic/claude-haiku-5.5` and realigns the polished words onto the original millisecond timestamps. Any error or sanity-check failure falls back cleanly to raw `scribe_v3`.
4. Emits Scrawl v1 JSON (`version`, `model`, `text`, `estimated`, `segments`, `words`) with all timestamps clamped to `[0, audio_ms]`.

## Setup

Run the setup script from the dotfiles root:

```bash
./scripts/setup-scrawl.sh
```

This will:

- Symlink `config/scrawl/transcribe-scribe.py` into `~/.config/scrawl/transcribe-scribe.py`.
- Create `~/.config/scrawl/secrets.env` (`0600`) only if it does not already exist, reading `ELEVENLABS_API_KEY` and optional `OPENROUTER_API_KEY` from environment variables or hidden interactive prompts.
- Patch `~/.config/scrawl/config.json` (preserving `0600` and all existing keys) to enable `"transcriber": "command"` pointing at `~/.config/scrawl/transcribe-scribe.py`.

You can also pass keys via environment variables for non-interactive setup:

```bash
ELEVENLABS_API_KEY=... OPENROUTER_API_KEY=... ./scripts/setup-scrawl.sh --non-interactive
```

Or link the script alone via Dotbot:

```bash
./install mac
```

## Local Files (Never Committed)

- `~/.config/scrawl/secrets.env` (`0600`) — API keys (`ELEVENLABS_API_KEY`, optional `OPENROUTER_API_KEY`). Environment variables override values in this file.
- `~/.config/scrawl/config.json` (`0600`) — Scrawl app state and settings.

## Tests

```bash
/usr/bin/python3 -m unittest discover -s config/scrawl -p 'test_*.py'
```
