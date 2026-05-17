"""Map-reduce summarization against an LM Studio local server.

LM Studio exposes an OpenAI-compatible /v1/chat/completions endpoint.
For long meetings we:
  1. Split the cleaned transcript into overlapping chunks.
  2. Map: extract structured notes per chunk (key points, decisions,
     action items with owners).
  3. Reduce: merge all chunk notes into a single final brief.

This keeps each LLM call within a small context window and lets even
modest local models handle hour-long meetings.
"""
from __future__ import annotations

import json
import logging
from typing import AsyncIterator, Callable, Optional

import httpx

ProgressFn = Callable[[int, int, str], None]


class SummarizationError(RuntimeError):
    """Raised with a human-readable message; surfaced to the UI verbatim."""

import config
from languages import Language, resolve as resolve_lang

log = logging.getLogger(__name__)


# ---------- Prompts ----------
#
# The MAP step always returns JSON with English keys (stable schema), but the
# *values* are kept in the meeting's language. The REDUCE step then writes
# the entire human-facing Markdown brief in the meeting's language so it
# reads naturally to participants.

MAP_SYSTEM_TEMPLATE = (
    "You are a meticulous meeting analyst. You receive ONE chunk of a "
    "longer meeting transcript spoken in {language}. Extract structured "
    "notes from this chunk ONLY — do not invent content from outside it. "
    "Be terse. Preserve names exactly as spoken. Keep all extracted text "
    "in {language}."
)

MAP_USER_TEMPLATE = """Transcript chunk (part {idx} of {total}, language: {language}):
\"\"\"
{chunk}
\"\"\"

Return JSON with this exact shape (English keys, values in {language},
no prose, no markdown fences):
{{
  "key_points": [string, ...],
  "decisions": [string, ...],
  "action_items": [
    {{"task": string, "owner": string | null, "due": string | null}}
  ],
  "open_questions": [string, ...]
}}"""

REDUCE_SYSTEM_TEMPLATE = (
    "You are a senior chief-of-staff producing the final meeting brief. "
    "You receive structured notes extracted from sequential chunks of a "
    "single meeting held in {language}. Merge them, deduplicate, resolve "
    "conflicts using the later chunk when in doubt, and produce one clean "
    "executive brief in Markdown. Write the ENTIRE brief — including all "
    "section headings — in {language}. Keep it tight and skimmable."
)

# Per-language section headings so the markdown reads naturally without
# relying on the model to translate fixed strings consistently.
_HEADINGS = {
    "English": {
        "content": "Content", "decisions": "Decisions",
        "action_items": "Action Items", "next_steps": "Next Steps",
        "open_questions": "Open Questions",
        "owner": "Owner", "task": "Task", "due": "Due",
        "unassigned": "Unassigned",
    },
    "German": {
        "content": "Inhalt", "decisions": "Entscheidungen",
        "action_items": "Aufgaben", "next_steps": "Nächste Schritte",
        "open_questions": "Offene Fragen",
        "owner": "Verantwortlich", "task": "Aufgabe", "due": "Frist",
        "unassigned": "Nicht zugewiesen",
    },
    "Standard German": {
        "content": "Inhalt", "decisions": "Entscheidungen",
        "action_items": "Aufgaben", "next_steps": "Nächste Schritte",
        "open_questions": "Offene Fragen",
        "owner": "Verantwortlich", "task": "Aufgabe", "due": "Frist",
        "unassigned": "Nicht zugewiesen",
    },
    "Dutch": {
        "content": "Inhoud", "decisions": "Besluiten",
        "action_items": "Actiepunten", "next_steps": "Volgende stappen",
        "open_questions": "Openstaande vragen",
        "owner": "Eigenaar", "task": "Taak", "due": "Deadline",
        "unassigned": "Niet toegewezen",
    },
    "French": {
        "content": "Contenu", "decisions": "Décisions",
        "action_items": "Actions", "next_steps": "Prochaines étapes",
        "open_questions": "Questions ouvertes",
        "owner": "Responsable", "task": "Tâche", "due": "Échéance",
        "unassigned": "Non assigné",
    },
    "Italian": {
        "content": "Contenuto", "decisions": "Decisioni",
        "action_items": "Azioni", "next_steps": "Prossimi passi",
        "open_questions": "Domande aperte",
        "owner": "Responsabile", "task": "Attività", "due": "Scadenza",
        "unassigned": "Non assegnato",
    },
    "Spanish": {
        "content": "Contenido", "decisions": "Decisiones",
        "action_items": "Acciones", "next_steps": "Próximos pasos",
        "open_questions": "Preguntas abiertas",
        "owner": "Responsable", "task": "Tarea", "due": "Fecha límite",
        "unassigned": "Sin asignar",
    },
}


def _headings_for(language_name: str) -> dict[str, str]:
    return _HEADINGS.get(language_name, _HEADINGS["English"])


def _reduce_user_template(language_name: str) -> str:
    h = _headings_for(language_name)
    return f"""Per-chunk notes (JSON array, in order):
{{notes_json}}

Produce the final meeting brief in Markdown, written in {language_name},
with EXACTLY this structure:

# <A short, specific title for this meeting in {language_name}, max 8 words,
based on the topics actually discussed. DO NOT use generic words like
"Meeting Summary" / "Sitzungszusammenfassung" / "Vergaderverslag" — name
the actual subject (e.g. "Q3 Roadmap Planning", "Onboarding-Prozess Refresh").>

## {h['content']}
A 4-8 bullet recap of what was actually discussed (not action items).

## {h['decisions']}
Bullet list of decisions made. Omit this section entirely if none.

## {h['action_items']}
A markdown table with columns: {h['owner']} | {h['task']} | {h['due']}.
One row per action. If no owner was named, write "{h['unassigned']}".
If no due date, write "—".

## {h['next_steps']}
Ordered list of what happens next, in priority order.

## {h['open_questions']}
Bullet list of unresolved questions. Omit this section entirely if none.
"""


# ---------- Chunking ----------


def chunk_text(text: str, size: int, overlap: int) -> list[str]:
    """Sentence-aware chunking. Falls back to hard cut if a sentence is huge."""
    if len(text) <= size:
        return [text]
    # Break on sentence-ish boundaries to avoid mid-thought splits.
    import re
    sentences = re.split(r"(?<=[.!?])\s+", text)
    chunks: list[str] = []
    buf = ""
    for s in sentences:
        if len(buf) + len(s) + 1 <= size:
            buf = (buf + " " + s).strip()
        else:
            if buf:
                chunks.append(buf)
            if len(s) > size:
                # very long sentence: hard split
                for i in range(0, len(s), size):
                    chunks.append(s[i : i + size])
                buf = ""
            else:
                buf = s
    if buf:
        chunks.append(buf)

    if overlap > 0 and len(chunks) > 1:
        with_overlap: list[str] = [chunks[0]]
        for prev, cur in zip(chunks, chunks[1:]):
            tail = prev[-overlap:]
            with_overlap.append(tail + " " + cur)
        chunks = with_overlap
    return chunks


# ---------- LM Studio client ----------


async def _chat(
    client: httpx.AsyncClient,
    system: str,
    user: str,
    *,
    temperature: float = 0.2,
    max_tokens: int = 1500,
    json_mode: bool = False,
) -> str:
    """Call LM Studio's /chat/completions. Returns the assistant text.

    JSON mode is best-effort: some LM Studio models / older builds reject
    the `response_format` field with a 400; in that case we transparently
    retry without it. Network/timeout/HTTP errors are turned into clean
    SummarizationError messages.
    """
    base_payload = {
        "model": config.LMSTUDIO_MODEL,
        "messages": [
            {"role": "system", "content": system},
            {"role": "user", "content": user},
        ],
        "temperature": temperature,
        "max_tokens": max_tokens,
        "stream": False,
    }

    async def _post(payload: dict) -> httpx.Response:
        try:
            return await client.post(
                f"{config.LMSTUDIO_BASE_URL}/chat/completions",
                json=payload,
                headers={"Authorization": f"Bearer {config.LMSTUDIO_API_KEY}"},
                timeout=httpx.Timeout(600, connect=8),
            )
        except httpx.ConnectError as e:
            raise SummarizationError(
                f"Cannot reach LM Studio at {config.LMSTUDIO_BASE_URL}. "
                "Open LM Studio → Local Server tab → click Start Server, "
                "then retry."
            ) from e
        except httpx.ReadTimeout as e:
            raise SummarizationError(
                "LM Studio took too long to respond (>10 min). The loaded "
                "model may be too slow on this machine — try a smaller one."
            ) from e

    payload = dict(base_payload)
    if json_mode:
        payload["response_format"] = {"type": "json_object"}

    r = await _post(payload)
    if r.status_code == 400 and json_mode:
        # Some models / builds reject response_format; retry plain.
        log.info("LM Studio rejected JSON mode (HTTP 400); retrying plain")
        r = await _post(base_payload)

    if r.status_code >= 400:
        snippet = r.text[:300].replace("\n", " ")
        raise SummarizationError(
            f"LM Studio returned HTTP {r.status_code}: {snippet}"
        )

    try:
        data = r.json()
    except json.JSONDecodeError as e:
        raise SummarizationError(
            f"LM Studio returned non-JSON response: {r.text[:300]}"
        ) from e

    try:
        return data["choices"][0]["message"]["content"]
    except (KeyError, IndexError, TypeError) as e:
        raise SummarizationError(
            f"Unexpected LM Studio response shape: {json.dumps(data)[:300]}"
        ) from e


def _safe_parse_json(text: str) -> dict:
    """LM Studio models occasionally wrap JSON in code fences. Be lenient."""
    text = text.strip()
    if text.startswith("```"):
        text = text.strip("`")
        # remove leading 'json\n'
        if text.lower().startswith("json"):
            text = text[4:].lstrip()
    # Find the first { and last }
    start = text.find("{")
    end = text.rfind("}")
    if start != -1 and end != -1:
        text = text[start : end + 1]
    try:
        return json.loads(text)
    except json.JSONDecodeError:
        log.warning("Failed to parse JSON from model; returning empty notes.")
        return {
            "key_points": [],
            "decisions": [],
            "action_items": [],
            "open_questions": [],
        }


# ---------- Public API ----------


async def summarize_transcript(
    transcript: str,
    *,
    language: Language | str | None = None,
    on_progress: Optional[ProgressFn] = None,
) -> dict:
    """Returns {"markdown": str, "chunk_notes": [...], "num_chunks": int,
                "language": str}.

    `on_progress(step, total, label)` is invoked synchronously before each
    LM Studio request so the UI can show what's happening.
    """
    if isinstance(language, str) or language is None:
        lang = resolve_lang(language if isinstance(language, str) else None)
    else:
        lang = language

    language_name = (
        lang.native_name if lang.key != "auto" else "the meeting's language"
    )

    chunks = chunk_text(
        transcript,
        size=config.MAP_CHUNK_CHARS,
        overlap=config.MAP_CHUNK_OVERLAP,
    )
    log.info(
        "Summarizing in %d chunk(s), language=%s", len(chunks), language_name
    )

    map_system = MAP_SYSTEM_TEMPLATE.format(language=language_name)
    reduce_system = REDUCE_SYSTEM_TEMPLATE.format(language=language_name)
    reduce_template = _reduce_user_template(language_name)

    total_steps = len(chunks) + 1   # all map steps + the reduce step
    progress = on_progress or (lambda *_: None)

    chunk_notes: list[dict] = []
    async with httpx.AsyncClient() as client:
        for idx, chunk in enumerate(chunks, start=1):
            progress(idx - 1, total_steps, f"Analyzing chunk {idx}/{len(chunks)}")
            user = MAP_USER_TEMPLATE.format(
                idx=idx, total=len(chunks), chunk=chunk, language=language_name
            )
            raw = await _chat(
                client,
                map_system,
                user,
                temperature=0.1,
                max_tokens=1200,
                json_mode=True,
            )
            chunk_notes.append(_safe_parse_json(raw))
            log.info("map %d/%d done", idx, len(chunks))

        progress(total_steps - 1, total_steps, "Composing final brief")
        notes_json = json.dumps(chunk_notes, ensure_ascii=False, indent=2)
        markdown = await _chat(
            client,
            reduce_system,
            reduce_template.format(notes_json=notes_json),
            temperature=0.2,
            max_tokens=2000,
        )
        progress(total_steps, total_steps, "Done")

    return {
        "markdown": markdown.strip(),
        "chunk_notes": chunk_notes,
        "num_chunks": len(chunks),
        "language": language_name,
    }


async def check_lmstudio() -> dict:
    """Quick health check used by the UI."""
    try:
        async with httpx.AsyncClient(timeout=5) as client:
            r = await client.get(
                f"{config.LMSTUDIO_BASE_URL}/models",
                headers={"Authorization": f"Bearer {config.LMSTUDIO_API_KEY}"},
            )
            r.raise_for_status()
            data = r.json()
            models = [m.get("id") for m in data.get("data", [])]
            return {"ok": True, "models": models}
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "error": str(e)}
