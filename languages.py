"""Language metadata for the meeting recorder.

We expose a small curated list to the UI. Each entry maps a UI value to:
  - whisper_lang: code passed to faster-whisper, or None for auto-detect.
  - display:      human name shown in summaries / status.
  - native_name:  used in LLM prompts so the model writes in that language.
  - fillers:      lower-case words/phrases stripped before LLM calls.
  - note:         optional UI hint (e.g. Swiss German caveat).

Whisper has no native Swiss German (`gsw`) — it transcribes Swiss German
audio to Standard German text when you give it `de`, which is what meeting
notes want anyway. Larger models (`medium` / `large-v3`) handle dialects
much better than `tiny`/`base`.
"""
from __future__ import annotations

from dataclasses import dataclass


# Conservative filler sets. We do NOT strip words that often carry meaning
# (German "also", "halt", "genau"; Swiss "gäll", "oder", "weisch") — the
# downside of over-cleaning is worse than the token savings.
_EN_FILLERS = {
    "um", "uh", "uhh", "umm", "erm", "er", "ah", "hmm", "mm", "mhm",
    "like", "you know", "i mean", "sort of", "kind of", "basically",
}
_DE_FILLERS = {
    "äh", "ähm", "ähem", "ähhm", "öhm", "öh", "hm", "hmm", "mhm", "mh",
    "quasi", "sozusagen",
}
_CH_FILLERS = _DE_FILLERS | {"eh", "ehm"}
_NL_FILLERS = {"eh", "ehm", "uhm", "uh", "nou", "nouja", "weet je", "zegmaar"}
_FR_FILLERS = {"euh", "euhm", "hein", "ben", "voilà quoi", "tu sais", "genre"}
_IT_FILLERS = {"ehm", "boh", "tipo", "cioè", "insomma"}
_ES_FILLERS = {"eh", "este", "pues", "o sea", "tipo", "bueno"}


@dataclass(frozen=True)
class Language:
    key: str          # UI value
    whisper_lang: str | None
    display: str
    native_name: str  # used in LLM prompt
    fillers: frozenset[str]
    note: str = ""


LANGUAGES: dict[str, Language] = {
    "auto":    Language("auto",    None, "Auto-detect",    "the meeting's language",
                        frozenset(_EN_FILLERS | _DE_FILLERS)),
    "en":      Language("en",      "en", "English",        "English",       frozenset(_EN_FILLERS)),
    "de":      Language("de",      "de", "German",         "German",        frozenset(_DE_FILLERS)),
    "de-ch":   Language("de-ch",   "de", "Swiss German",   "Standard German",
                        frozenset(_CH_FILLERS),
                        note="Whisper transcribes Swiss German to Standard German. Use the medium or large-v3 model for best results."),
    "de-at":   Language("de-at",   "de", "Austrian German", "German",       frozenset(_DE_FILLERS)),
    "nl":      Language("nl",      "nl", "Dutch",          "Dutch",         frozenset(_NL_FILLERS)),
    "fr":      Language("fr",      "fr", "French",         "French",        frozenset(_FR_FILLERS)),
    "it":      Language("it",      "it", "Italian",        "Italian",       frozenset(_IT_FILLERS)),
    "es":      Language("es",      "es", "Spanish",        "Spanish",       frozenset(_ES_FILLERS)),
}


# Map a Whisper-detected ISO code to one of our entries (for "auto" mode).
_WHISPER_TO_KEY = {
    "en": "en",
    "de": "de",
    "nl": "nl",
    "fr": "fr",
    "it": "it",
    "es": "es",
}


def resolve(key: str | None) -> Language:
    """Return a Language for the given UI key (defaults to auto)."""
    if not key:
        return LANGUAGES["auto"]
    return LANGUAGES.get(key.lower(), LANGUAGES["auto"])


def from_whisper_code(code: str | None) -> Language:
    """Map Whisper's detected ISO code to one of our entries."""
    if not code:
        return LANGUAGES["en"]
    return LANGUAGES.get(_WHISPER_TO_KEY.get(code, code), LANGUAGES["en"])


def ui_options() -> list[dict]:
    """Serializable list for the frontend dropdown."""
    return [
        {
            "key": l.key,
            "display": l.display,
            "note": l.note,
        }
        for l in LANGUAGES.values()
    ]
