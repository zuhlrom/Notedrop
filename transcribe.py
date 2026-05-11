"""Local transcription using faster-whisper.

The model is loaded lazily once and reused across requests.
Audio chunks (any container ffmpeg can decode: webm/ogg/mp4/wav) are
transcribed and segments are returned with timestamps.
"""
from __future__ import annotations

import logging
import threading
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable

from faster_whisper import WhisperModel

import config
from languages import Language, resolve as resolve_lang

log = logging.getLogger(__name__)

_model: WhisperModel | None = None
_model_lock = threading.Lock()


def get_model() -> WhisperModel:
    global _model
    if _model is None:
        with _model_lock:
            if _model is None:
                log.info(
                    "Loading Whisper model=%s device=%s compute=%s",
                    config.WHISPER_MODEL,
                    config.WHISPER_DEVICE,
                    config.WHISPER_COMPUTE_TYPE,
                )
                _model = WhisperModel(
                    config.WHISPER_MODEL,
                    device=config.WHISPER_DEVICE,
                    compute_type=config.WHISPER_COMPUTE_TYPE,
                )
    return _model


@dataclass
class Segment:
    start: float
    end: float
    text: str

    def to_dict(self) -> dict:
        return {"start": self.start, "end": self.end, "text": self.text}


@dataclass
class TranscriptionResult:
    segments: list[Segment]
    language: str | None              # ISO code as detected/specified
    language_probability: float       # 0..1


def transcribe_file(
    path: Path,
    *,
    time_offset: float = 0.0,
    language: str | None = None,
) -> TranscriptionResult:
    """Transcribe an audio file. `time_offset` is added to every timestamp
    so per-chunk transcripts can be stitched onto a single timeline.

    `language` is an ISO code (e.g. "de", "en") or None for auto-detect.
    """
    model = get_model()
    segments_iter, info = model.transcribe(
        str(path),
        language=language,
        vad_filter=True,
        vad_parameters={"min_silence_duration_ms": 500},
        beam_size=1,                       # fastest; quality is fine for meetings
        condition_on_previous_text=False,  # avoid loop drift across chunks
    )
    out: list[Segment] = []
    for s in segments_iter:
        text = s.text.strip()
        if not text:
            continue
        out.append(Segment(start=s.start + time_offset, end=s.end + time_offset, text=text))
    return TranscriptionResult(
        segments=out,
        language=getattr(info, "language", None),
        language_probability=float(getattr(info, "language_probability", 0.0) or 0.0),
    )


# ---------- Cleaning utilities (token efficiency) ----------


def clean_segments(segments: Iterable[Segment]) -> list[Segment]:
    """Remove duplicate consecutive segments (Whisper hallucinations)
    and collapse whitespace. Keeps timing for context.
    """
    cleaned: list[Segment] = []
    last_text = ""
    for s in segments:
        text = " ".join(s.text.split())
        if not text:
            continue
        if text.lower() == last_text.lower():
            continue
        cleaned.append(Segment(s.start, s.end, text))
        last_text = text
    return cleaned


def strip_fillers(text: str, language: Language | str | None = None) -> str:
    """Lightweight filler removal to reduce token count before LLM calls.

    `language` may be a Language object or its key. Unknown languages fall
    back to a no-op so we never strip meaningful words by accident.
    """
    if isinstance(language, str) or language is None:
        lang = resolve_lang(language if isinstance(language, str) else None)
    else:
        lang = language
    fillers = lang.fillers
    if not fillers:
        return text

    # Build a pass that removes 1- and 2-word fillers token-wise.
    out: list[str] = []
    words = text.split()
    i = 0
    while i < len(words):
        if i + 1 < len(words):
            two = (words[i] + " " + words[i + 1]).lower().strip(",.!?;:")
            if two in fillers:
                i += 2
                continue
        one = words[i].lower().strip(",.!?;:")
        if one in fillers:
            i += 1
            continue
        out.append(words[i])
        i += 1
    return " ".join(out)
