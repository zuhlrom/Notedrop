# Local Meeting Recorder

A fully-local meeting capture and summarization app.

> **Notedrop — iOS companion app:** see [`ios/README.md`](ios/README.md).
> Native SwiftUI app that records on the phone, transcribes on-device with
> Whisper Large v3 Turbo (WhisperKit) or Apple SpeechAnalyzer, writes the
> brief with Apple Intelligence, and saves to iCloud Drive. Submission-ready assets live in
> [`ios/AppStore/`](ios/AppStore/).

- **Audio capture** in the browser (MediaRecorder, Opus @ 64 kbps, mono 16 kHz)
- **Streaming local transcription** via [`faster-whisper`](https://github.com/SYSTRAN/faster-whisper)
- **Map-reduce summarization** against your **LM Studio** local server
- **Multi-language**: English, German, Swiss German, Austrian German, Dutch, French, Italian, Spanish — or auto-detect
- **Nothing leaves the machine** — audio, transcript, and summaries stay on disk in `recordings/`

The UI focuses your meeting brief on **Content · Decisions · Action Items (with owners) · Next Steps · Open Questions**, written in the same language as the meeting.

---

## How it stays efficient on long meetings

Long discussions are the worst case for both speech-to-text and LLMs. This app handles that with three tricks:

1. **Chunked capture (~25 s).** The browser stops & restarts the `MediaRecorder` every 25 seconds so each chunk is a self-contained, decodable WebM that can be transcribed independently. Transcription overlaps with capture, so by the time you hit Stop, almost everything is already transcribed.
2. **Cleaning before the LLM.** Whisper's repeated-line hallucinations are de-duplicated, and language-specific filler words (English: `um`, `uh`, `you know`; German/Swiss: `äh`, `ähm`, `hm`; etc.) are stripped before any tokens reach the model. Typically cuts 10–25% of tokens. We're conservative on purpose — meaningful particles like German `also`/`halt` or Swiss `gäll`/`oder` are left alone.
3. **Map-reduce summarization.** The transcript is split into ~6 000-character overlapping chunks. Each chunk is reduced to small structured JSON (key points / decisions / actions / questions). A final reduce pass merges them into one Markdown brief in the meeting's language. This works on small-context local models (e.g. 4 k–8 k context Llama / Qwen / Mistral) for arbitrarily long meetings.

## Languages

Pick a language from the dropdown next to the Start button (your choice is remembered in `localStorage`).

| Option            | Whisper code | Notes |
|-------------------|--------------|-------|
| Auto-detect       | _detected from audio_ | Locked after the first chunk so it doesn't drift |
| English           | `en`         |       |
| German            | `de`         |       |
| **Swiss German**  | `de`         | See note below |
| Austrian German   | `de`         |       |
| Dutch             | `nl`         |       |
| French            | `fr`         |       |
| Italian           | `it`         |       |
| Spanish           | `es`         |       |

The summary brief is generated in the same language, including localized section headings (e.g. *Inhalt · Entscheidungen · Aufgaben · Nächste Schritte · Offene Fragen* for German).

### Swiss German — important

Whisper has no native Swiss German model. With `de` selected it transcribes Swiss German speech to **Standard German** text, which is usually exactly what you want for meeting notes (and what the LLM summarizes well).

For acceptable accuracy on Swiss German, **use a larger Whisper model**:

```bash
WHISPER_MODEL=medium ./run.sh         # decent, fits on most laptops
WHISPER_MODEL=large-v3 ./run.sh       # best quality; needs ~3 GB RAM, slower on CPU
```

The default `small` model handles English/German fine but struggles with strong Swiss dialects.

---

## Setup

### 1. Install Python dependencies

Requires Python 3.10+ and `ffmpeg` available on your `PATH` (Whisper uses it to decode WebM/Opus).

```bash
# macOS
brew install ffmpeg

cd meeting-recorder
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
```

The first run downloads the Whisper model (~470 MB for `small`). Override the model with `WHISPER_MODEL=base` (faster) or `medium` / `large-v3` (more accurate).

### 2. Start LM Studio

1. Open **LM Studio** → load any chat model (Llama 3, Qwen 2.5, Mistral, etc. — 7B is plenty).
2. Go to the **Local Server** tab and click **Start Server**. Keep the default port `1234`.

If you use a non-default URL, set `LMSTUDIO_BASE_URL` (e.g. `http://localhost:1234/v1`).

### 3. Run the app

```bash
python server.py
```

Open [http://127.0.0.1:8000](http://127.0.0.1:8000) in Chrome / Edge / Safari.

> Browsers only allow microphone capture on `localhost` or `https://`. `127.0.0.1` is fine.

---

## Usage

1. Pick an **Audio source** (see next section).
2. Click **● Start Recording**, allow the relevant permissions.
3. Talk through the meeting. Live transcript fills in as chunks are processed.
4. Click **■ Stop & Summarize**. The summary card opens with a live progress bar; the brief appears when LM Studio is done.
5. Past meetings are listed at the bottom — click any to re-open its transcript and brief, or download `.txt` / `.md`.

### Audio sources (record yourself, the meeting, or both)

| Source | What it captures | Use when |
|---|---|---|
| **Microphone** | Just the picked input device | In-person meetings, dictation, or when using a virtual loopback device (BlackHole etc.) |
| **System / browser tab** | Audio from a Chrome/Edge tab or screen share | The meeting runs in a browser tab (Teams Web, Google Meet, Zoom Web). Pick the meeting tab in the share picker and check **"Share tab audio"**. |
| **Microphone + system** | Mixes both, in real time, via Web Audio API | The recommended setup for online meetings — captures your voice **and** the other participants. |

The mic uses **shareable** constraints (no `sampleRate`/`channelCount` pinning), so Teams / Zoom / Meet can use the same microphone simultaneously. If you previously had "mic in use by another app" issues with this recorder, they're gone.

### Recording desktop apps (Teams Desktop, Zoom Desktop, etc.)

`getDisplayMedia` on macOS only captures **browser-tab** audio — it can't see the audio of native desktop apps. For those you need a virtual audio device:

1. Install [BlackHole 2ch](https://existential.audio/blackhole/) (free).
2. In macOS **Audio MIDI Setup**, create a **Multi-Output Device** that includes your speakers/headphones **and** BlackHole. Set it as your system output, or set it as Teams' speaker output.
3. In this app, choose **Microphone** as the audio source and pick **BlackHole 2ch** under Input device. (Click ↻ once after granting mic permission so device labels show up.)
4. To also record yourself, create an **Aggregate Device** combining your mic and BlackHole, and select that.

Outputs are also written to `recordings/<session-id>/`:

```
recordings/
  4b2c3a8d2f10/
    chunk-00000.webm
    chunk-00001.webm
    ...
    transcript.txt
    summary.md
```

---

## Configuration (env vars)

| Variable | Default | Notes |
|---|---|---|
| `WHISPER_MODEL` | `small` | `tiny`, `base`, `small`, `medium`, `large-v3` |
| `WHISPER_DEVICE` | `auto` | `cpu`, `cuda` |
| `WHISPER_COMPUTE_TYPE` | `int8` | `int8`, `int8_float16`, `float16`, `float32` |
| `WHISPER_LANGUAGE` | _(auto)_ | ISO code, e.g. `en`, `de`, `nl`. Overrides the picker default; per-session pick still wins. |
| `LMSTUDIO_BASE_URL` | `http://localhost:1234/v1` | LM Studio OpenAI-compatible URL |
| `LMSTUDIO_MODEL` | `local-model` | Whatever name LM Studio reports |
| `MAP_CHUNK_CHARS` | `6000` | Lower if your model has a small context window |
| `MAP_CHUNK_OVERLAP` | `400` | Characters of overlap between map chunks |
| `HOST` / `PORT` | `127.0.0.1` / `8000` | |

Example for a tiny context model:

```bash
MAP_CHUNK_CHARS=3500 MAP_CHUNK_OVERLAP=250 WHISPER_MODEL=base python server.py
```

---

## Privacy

- The web UI is served from your own machine.
- Audio chunks are POSTed to `127.0.0.1` only.
- Transcripts go to LM Studio over `localhost`.
- Nothing is sent to any external service.
