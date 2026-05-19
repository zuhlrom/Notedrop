"""FastAPI backend for the local meeting recorder.

Flow:
  GET  /languages                -> list of UI language options
  POST /sessions                 -> create a new session (with language)
  POST /sessions/{id}/chunk      -> upload an audio chunk (multipart)
                                    transcription runs in the background
  GET  /sessions/{id}            -> poll status / read transcript so far
  POST /sessions/{id}/finalize   -> wait for pending transcripts then
                                    summarize via LM Studio
  GET  /health                   -> server + LM Studio status

Audio is written verbatim to disk; the server never sends audio off-box.
"""
from __future__ import annotations

import asyncio
import json
import logging
import shutil
import time
import uuid
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional

from fastapi import BackgroundTasks, FastAPI, HTTPException, UploadFile, File, Form
from fastapi.responses import FileResponse, HTMLResponse
from fastapi.staticfiles import StaticFiles

import config
import transcribe
from languages import LANGUAGES, Language, from_whisper_code, resolve as resolve_lang, ui_options
from summarize import SummarizationError, check_lmstudio, summarize_transcript

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(name)s: %(message)s",
)
log = logging.getLogger("server")

app = FastAPI(title="Local Meeting Recorder")


# ---------- Session state (in-memory; recordings persist on disk) ----------


@dataclass
class Session:
    id: str
    created_at: float = field(default_factory=time.time)
    chunk_count: int = 0
    pending_chunks: int = 0
    segments: list[transcribe.Segment] = field(default_factory=list)
    summary: Optional[dict] = None
    error: Optional[str] = None
    extension: str = "webm"

    # Language handling.
    requested_language_key: str = "auto"   # what the user picked in the UI
    detected_lang_code: Optional[str] = None  # ISO code locked after detection
    detection_confidence: float = 0.0

    # Summarization status (so the frontend can show live progress).
    summary_status: str = "idle"          # idle | running | done | error
    summary_step: int = 0
    summary_total: int = 0
    summary_label: str = ""
    summary_error: Optional[str] = None
    summary_started_at: Optional[float] = None

    # Audio quality tracking — if we keep receiving silent chunks, the
    # frontend needs to show the user "I'm not hearing you" *now* rather
    # than waiting until they stop and discover an empty transcript.
    silent_chunks: int = 0
    non_silent_chunks: int = 0
    transcribe_errors: int = 0

    @property
    def dir(self) -> Path:
        d = config.RECORDINGS_DIR / self.id
        d.mkdir(parents=True, exist_ok=True)
        return d

    def chunk_path(self, idx: int) -> Path:
        return self.dir / f"chunk-{idx:05d}.{self.extension}"

    def transcript_text(self) -> str:
        return "\n".join(s.text for s in self.segments)

    @property
    def requested_language(self) -> Language:
        return resolve_lang(self.requested_language_key)

    @property
    def effective_language(self) -> Language:
        """Language used for cleaning/summarization. Honors UI choice if
        not 'auto'; otherwise uses what Whisper detected on the first chunk.
        """
        req = self.requested_language
        if req.key != "auto":
            return req
        return from_whisper_code(self.detected_lang_code)

    @property
    def whisper_lang_for_chunks(self) -> Optional[str]:
        """Once we know the language we lock it for all subsequent chunks
        so a noisy chunk doesn't get mis-detected as a different language.
        """
        req = self.requested_language
        if req.whisper_lang is not None:
            return req.whisper_lang
        return self.detected_lang_code  # may be None on the very first chunk


SESSIONS: dict[str, Session] = {}
LOCKS: dict[str, asyncio.Lock] = {}


def _lock_for(sid: str) -> asyncio.Lock:
    if sid not in LOCKS:
        LOCKS[sid] = asyncio.Lock()
    return LOCKS[sid]


# ---------- Routes ----------


@app.on_event("startup")
async def _startup() -> None:
    # Warm the Whisper model in a thread so the first chunk isn't slow.
    asyncio.get_running_loop().run_in_executor(None, transcribe.get_model)


@app.get("/", response_class=HTMLResponse)
async def index() -> HTMLResponse:
    html = (Path(__file__).parent / "static" / "index.html").read_text()
    return HTMLResponse(html)


@app.get("/health")
async def health() -> dict:
    lm = await check_lmstudio()
    return {
        "ok": True,
        "whisper_model": config.WHISPER_MODEL,
        "lmstudio": lm,
        "lmstudio_url": config.LMSTUDIO_BASE_URL,
    }


@app.get("/languages")
async def languages() -> dict:
    return {"options": ui_options()}


@app.post("/sessions")
async def create_session(
    extension: str = Form("webm"),
    language: str = Form("auto"),
) -> dict:
    sid = uuid.uuid4().hex[:12]
    lang = resolve_lang(language)
    sess = Session(
        id=sid,
        extension=extension,
        requested_language_key=lang.key,
    )
    SESSIONS[sid] = sess
    sess.dir
    log.info("Created session %s (ext=%s, language=%s)", sid, extension, lang.display)
    return {
        "id": sid,
        "language": {
            "key": lang.key,
            "display": lang.display,
            "note": lang.note,
        },
    }


def _transcribe_chunk_sync(session_id: str, chunk_idx: int, time_offset: float) -> None:
    sess = SESSIONS.get(session_id)
    if not sess:
        return
    path = sess.chunk_path(chunk_idx)
    try:
        result = transcribe.transcribe_file(
            path,
            time_offset=time_offset,
            language=sess.whisper_lang_for_chunks,
        )
        # Lock the detected language after the first successful chunk so
        # subsequent chunks always use the same one (Whisper's per-chunk
        # detection can be flaky on short or noisy audio).
        if sess.detected_lang_code is None and result.language and not result.is_silent:
            sess.detected_lang_code = result.language
            sess.detection_confidence = result.language_probability
            log.info(
                "session=%s detected language=%s (%.0f%%)",
                session_id,
                result.language,
                result.language_probability * 100,
            )

        segs = transcribe.clean_segments(result.segments)
        sess.segments.extend(segs)
        if result.is_silent or not segs:
            sess.silent_chunks += 1
            log.info(
                "session=%s chunk=%d silent (no speech detected)", session_id, chunk_idx
            )
        else:
            sess.non_silent_chunks += 1
            log.info(
                "session=%s chunk=%d -> %d segments", session_id, chunk_idx, len(segs)
            )
    except Exception as e:  # noqa: BLE001
        log.exception("Transcription failed for %s chunk %d", session_id, chunk_idx)
        sess.transcribe_errors += 1
        sess.error = f"Transcription error: {e}"
    finally:
        sess.pending_chunks = max(0, sess.pending_chunks - 1)


def _audio_warning_for(sess: Session) -> Optional[str]:
    """If the session looks silent, return a user-facing warning message."""
    processed = sess.silent_chunks + sess.non_silent_chunks
    if processed == 0:
        return None
    if sess.non_silent_chunks > 0:
        return None
    # 2+ chunks processed and every single one was silent — almost certainly
    # the user's audio source is wrong, the mic is muted, or another app is
    # holding the input device.
    if sess.silent_chunks >= 2:
        return (
            "I'm not hearing any speech yet. Common causes: another app "
            "(Teams, Zoom) is using your microphone exclusively, the wrong "
            "input device is selected, the mic is muted, or — if you picked "
            "'System / browser tab' — the share dialog did not have "
            "\"Share audio\" / \"Share tab audio\" enabled. Try stopping, "
            "switching the source, and starting again."
        )
    return None


@app.post("/sessions/{sid}/chunk")
async def upload_chunk(
    sid: str,
    background: BackgroundTasks,
    audio: UploadFile = File(...),
    time_offset: float = Form(0.0),
) -> dict:
    sess = SESSIONS.get(sid)
    if not sess:
        raise HTTPException(404, "Unknown session")

    async with _lock_for(sid):
        idx = sess.chunk_count
        sess.chunk_count += 1
        sess.pending_chunks += 1

    path = sess.chunk_path(idx)
    data = await audio.read()
    path.write_bytes(data)
    log.info("session=%s wrote chunk %d (%d bytes)", sid, idx, len(data))

    loop = asyncio.get_running_loop()
    loop.run_in_executor(None, _transcribe_chunk_sync, sid, idx, time_offset)

    return {"chunk_index": idx, "size": len(data), "pending": sess.pending_chunks}


@app.get("/sessions/{sid}")
async def get_session(sid: str) -> dict:
    sess = SESSIONS.get(sid)
    if not sess:
        raise HTTPException(404, "Unknown session")
    eff = sess.effective_language
    return {
        "id": sess.id,
        "created_at": sess.created_at,
        "chunks_received": sess.chunk_count,
        "chunks_pending": sess.pending_chunks,
        "segments": [s.to_dict() for s in sess.segments],
        "transcript_text": sess.transcript_text(),
        "summary": sess.summary,
        "error": sess.error,
        "language": {
            "requested": sess.requested_language.key,
            "requested_display": sess.requested_language.display,
            "detected_code": sess.detected_lang_code,
            "detection_confidence": sess.detection_confidence,
            "effective_display": eff.display,
        },
        "audio": {
            "silent_chunks": sess.silent_chunks,
            "non_silent_chunks": sess.non_silent_chunks,
            "transcribe_errors": sess.transcribe_errors,
            "warning": _audio_warning_for(sess),
        },
        "summarization": {
            "status": sess.summary_status,
            "step": sess.summary_step,
            "total": sess.summary_total,
            "label": sess.summary_label,
            "error": sess.summary_error,
            "started_at": sess.summary_started_at,
        },
    }


async def _wait_for_transcription(sess: Session, *, max_wait: float = 600.0) -> None:
    waited = 0.0
    while sess.pending_chunks > 0 and waited < max_wait:
        await asyncio.sleep(0.5)
        waited += 0.5
    if sess.pending_chunks > 0:
        raise HTTPException(504, "Timed out waiting for transcription")


def _persist_meeting(sess: Session, *, transcript: str, eff: Language, result: dict) -> dict:
    """Write transcript.txt, summary.md, meta.json and return the meta dict."""
    (sess.dir / "transcript.txt").write_text(transcript)
    (sess.dir / "summary.md").write_text(result["markdown"])
    duration = sess.segments[-1].end if sess.segments else 0.0
    title = _extract_title(result["markdown"]) or _fallback_title(sess.created_at, eff.display)
    meta = {
        "id": sess.id,
        "title": title,
        "created_at": sess.created_at,
        "finalized_at": time.time(),
        "duration_seconds": duration,
        "language_key": eff.key,
        "language_display": eff.display,
        "language_detected": sess.detected_lang_code,
        "whisper_model": config.WHISPER_MODEL,
        "num_chunks_audio": sess.chunk_count,
        "num_chunks_summary": result.get("num_chunks", 0),
    }
    (sess.dir / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2))
    return meta


async def _run_summarization(sess: Session, *, transcript: str) -> None:
    """Background task: run the LLM map-reduce, persist, and update status."""
    eff = sess.effective_language
    cleaned = transcribe.strip_fillers(transcript, eff)

    # Always save the transcript to disk *before* summarization runs, so
    # if LM Studio is down the user keeps the transcript and can retry.
    try:
        (sess.dir / "transcript.txt").write_text(transcript)
    except Exception:  # noqa: BLE001
        log.exception("Could not persist transcript")

    sess.summary_status = "running"
    sess.summary_error = None
    sess.summary_started_at = time.time()
    sess.summary_step = 0
    sess.summary_total = 1
    sess.summary_label = "Starting…"

    def _on_progress(step: int, total: int, label: str) -> None:
        sess.summary_step = step
        sess.summary_total = total
        sess.summary_label = label

    try:
        result = await summarize_transcript(
            cleaned, language=eff, on_progress=_on_progress
        )
    except SummarizationError as e:
        log.warning("Summarization failed: %s", e)
        sess.summary_status = "error"
        sess.summary_error = str(e)
        return
    except Exception as e:  # noqa: BLE001
        log.exception("Summarization crashed")
        sess.summary_status = "error"
        sess.summary_error = f"Unexpected error: {e}"
        return

    try:
        sess.summary = result
        _persist_meeting(sess, transcript=transcript, eff=eff, result=result)
    except Exception as e:  # noqa: BLE001
        log.exception("Persisting meeting failed")
        sess.summary_status = "error"
        sess.summary_error = f"Could not save summary to disk: {e}"
        return

    sess.summary_status = "done"
    sess.summary_label = "Done"


@app.post("/sessions/{sid}/finalize")
async def finalize(sid: str) -> dict:
    """Kick off summarization in the background. Returns immediately so the
    UI can poll /sessions/{sid} for live progress instead of holding the
    HTTP request open for minutes.
    """
    sess = SESSIONS.get(sid)
    if not sess:
        raise HTTPException(404, "Unknown session")

    if sess.summary_status == "running":
        return {"status": "running", "message": "Summarization already in progress"}

    await _wait_for_transcription(sess)

    transcript = sess.transcript_text()
    if not transcript.strip():
        # Surface the most actionable explanation we have.
        if sess.silent_chunks > 0 and sess.non_silent_chunks == 0:
            msg = (
                "Recording finished but every audio chunk was silent — "
                "nothing was transcribed, so there's nothing to summarize. "
                "Most likely the wrong audio source was selected, the mic "
                "was muted, or another app (Teams/Zoom) was holding the "
                "microphone. Try recording again with a different source."
            )
        elif sess.transcribe_errors > 0:
            msg = (
                "Recording finished but transcription failed on every "
                "chunk. Check the server logs for the underlying error."
            )
        else:
            msg = "Transcript is empty; nothing to summarize."
        raise HTTPException(400, msg)

    asyncio.create_task(_run_summarization(sess, transcript=transcript))
    return {"status": "running"}


@app.post("/sessions/{sid}/summarize/retry")
async def retry_summarize_session(sid: str) -> dict:
    """Re-run summarization on an in-memory session (e.g. after LM Studio
    was started). No re-recording needed.
    """
    sess = SESSIONS.get(sid)
    if not sess:
        raise HTTPException(404, "Unknown session")
    if sess.summary_status == "running":
        return {"status": "running"}
    transcript = sess.transcript_text()
    if not transcript.strip():
        raise HTTPException(400, "No transcript to summarize")
    asyncio.create_task(_run_summarization(sess, transcript=transcript))
    return {"status": "running"}


# ---------- Past meetings library ----------


def _extract_title(markdown: str) -> str:
    for line in markdown.splitlines():
        s = line.strip()
        if s.startswith("# "):
            return s[2:].strip()
    return ""


def _fallback_title(ts: float, language_display: str) -> str:
    return f"Meeting · {time.strftime('%Y-%m-%d %H:%M', time.localtime(ts))} ({language_display})"


def _list_meetings_on_disk() -> list[dict]:
    items: list[dict] = []
    for d in config.RECORDINGS_DIR.iterdir():
        if not d.is_dir():
            continue
        meta_path = d / "meta.json"
        transcript_path = d / "transcript.txt"
        summary_path = d / "summary.md"

        if meta_path.exists():
            try:
                meta = json.loads(meta_path.read_text())
            except Exception:  # noqa: BLE001
                log.exception("Bad meta.json for %s", d.name)
                continue
            meta["has_summary"] = summary_path.exists()
            meta["has_transcript"] = transcript_path.exists()
            items.append(meta)
        elif transcript_path.exists():
            # A finalized recording that never got summarized (e.g. LM
            # Studio was offline). Surface it so the user can retry.
            try:
                ts = transcript_path.stat().st_mtime
            except OSError:
                ts = 0
            items.append({
                "id": d.name,
                "title": _fallback_title(ts, "—"),
                "created_at": ts,
                "finalized_at": ts,
                "duration_seconds": 0,
                "language_display": "—",
                "has_summary": False,
                "has_transcript": True,
            })
    items.sort(key=lambda m: m.get("finalized_at", 0), reverse=True)
    return items


@app.get("/meetings")
async def list_meetings() -> dict:
    return {"meetings": _list_meetings_on_disk()}


@app.get("/meetings/{mid}")
async def get_meeting(mid: str) -> dict:
    d = config.RECORDINGS_DIR / mid
    meta_path = d / "meta.json"
    if not meta_path.exists():
        raise HTTPException(404, "Meeting not found")
    meta = json.loads(meta_path.read_text())
    transcript = (d / "transcript.txt").read_text() if (d / "transcript.txt").exists() else ""
    summary = (d / "summary.md").read_text() if (d / "summary.md").exists() else ""
    return {"meta": meta, "transcript": transcript, "summary_markdown": summary}


def _hydrate_session_from_disk(mid: str) -> Optional[Session]:
    """Rebuild a Session from a saved transcript so we can re-run the
    map-reduce against LM Studio for a meeting that was finalized earlier
    (or a session that already left memory).
    """
    d = config.RECORDINGS_DIR / mid
    transcript_path = d / "transcript.txt"
    if not transcript_path.exists():
        return None
    transcript = transcript_path.read_text()
    meta = {}
    if (d / "meta.json").exists():
        try:
            meta = json.loads((d / "meta.json").read_text())
        except Exception:  # noqa: BLE001
            pass

    sess = Session(
        id=mid,
        created_at=meta.get("created_at", time.time()),
        chunk_count=meta.get("num_chunks_audio", 0),
        requested_language_key=meta.get("language_key", "auto"),
        detected_lang_code=meta.get("language_detected"),
    )
    # Rebuild a single fake segment so we have *something* for duration.
    sess.segments = [
        transcribe.Segment(
            start=0.0,
            end=meta.get("duration_seconds", 0.0),
            text=transcript,
        )
    ]
    SESSIONS[mid] = sess
    return sess


@app.post("/meetings/{mid}/summarize")
async def summarize_meeting(mid: str) -> dict:
    """Re-summarize a meeting from its saved transcript on disk."""
    sess = SESSIONS.get(mid) or _hydrate_session_from_disk(mid)
    if sess is None:
        raise HTTPException(404, "Meeting not found or has no transcript")
    if sess.summary_status == "running":
        return {"status": "running"}
    transcript = sess.transcript_text()
    if not transcript.strip():
        raise HTTPException(400, "Transcript is empty")
    asyncio.create_task(_run_summarization(sess, transcript=transcript))
    return {"status": "running"}


@app.get("/meetings/{mid}/summarize/status")
async def meeting_summarize_status(mid: str) -> dict:
    """Light-weight polling endpoint that works for both live sessions and
    re-summarizations of past meetings."""
    sess = SESSIONS.get(mid)
    if sess is None:
        # Not actively summarizing; fall back to whatever's on disk.
        d = config.RECORDINGS_DIR / mid
        if not (d / "meta.json").exists():
            raise HTTPException(404, "Meeting not found")
        return {"status": "done", "step": 0, "total": 0, "label": "", "error": None}
    return {
        "status": sess.summary_status,
        "step": sess.summary_step,
        "total": sess.summary_total,
        "label": sess.summary_label,
        "error": sess.summary_error,
    }


@app.delete("/meetings/{mid}")
async def delete_meeting(mid: str) -> dict:
    d = config.RECORDINGS_DIR / mid
    if not d.exists():
        raise HTTPException(404, "Meeting not found")
    shutil.rmtree(d)
    SESSIONS.pop(mid, None)
    LOCKS.pop(mid, None)
    return {"ok": True}


@app.get("/meetings/{mid}/transcript.txt")
async def download_meeting_transcript(mid: str):
    p = config.RECORDINGS_DIR / mid / "transcript.txt"
    if not p.exists():
        raise HTTPException(404, "Transcript not found")
    return FileResponse(p, media_type="text/plain", filename=f"{mid}-transcript.txt")


@app.get("/meetings/{mid}/summary.md")
async def download_meeting_summary(mid: str):
    p = config.RECORDINGS_DIR / mid / "summary.md"
    if not p.exists():
        raise HTTPException(404, "Summary not found")
    return FileResponse(p, media_type="text/markdown", filename=f"{mid}-summary.md")


@app.get("/sessions/{sid}/transcript.txt")
async def download_transcript(sid: str):
    sess = SESSIONS.get(sid)
    if not sess:
        raise HTTPException(404, "Unknown session")
    p = sess.dir / "transcript.txt"
    if not p.exists():
        p.write_text(sess.transcript_text())
    return FileResponse(p, media_type="text/plain", filename=f"{sid}-transcript.txt")


@app.get("/sessions/{sid}/summary.md")
async def download_summary(sid: str):
    sess = SESSIONS.get(sid)
    if not sess or not sess.summary:
        raise HTTPException(404, "No summary yet")
    p = sess.dir / "summary.md"
    return FileResponse(p, media_type="text/markdown", filename=f"{sid}-summary.md")


app.mount(
    "/static",
    StaticFiles(directory=str(Path(__file__).parent / "static")),
    name="static",
)


if __name__ == "__main__":
    import uvicorn
    uvicorn.run("server:app", host=config.HOST, port=config.PORT, reload=False)
