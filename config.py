"""Central configuration. Override via environment variables."""
import os
from pathlib import Path

ROOT = Path(__file__).parent
RECORDINGS_DIR = ROOT / "recordings"
RECORDINGS_DIR.mkdir(exist_ok=True)

# Whisper model: tiny, base, small, medium, large-v3
# "small" is a good speed/quality balance on Apple Silicon CPU.
WHISPER_MODEL = os.getenv("WHISPER_MODEL", "small")
WHISPER_DEVICE = os.getenv("WHISPER_DEVICE", "auto")  # auto/cpu/cuda
WHISPER_COMPUTE_TYPE = os.getenv("WHISPER_COMPUTE_TYPE", "int8")
WHISPER_LANGUAGE = os.getenv("WHISPER_LANGUAGE")  # None = auto-detect

# LM Studio OpenAI-compatible endpoint
LMSTUDIO_BASE_URL = os.getenv("LMSTUDIO_BASE_URL", "http://localhost:1234/v1")
LMSTUDIO_MODEL = os.getenv("LMSTUDIO_MODEL", "local-model")
LMSTUDIO_API_KEY = os.getenv("LMSTUDIO_API_KEY", "lm-studio")

# Approximate token budget per map-step. Conservative for 4k-context models.
MAP_CHUNK_CHARS = int(os.getenv("MAP_CHUNK_CHARS", "6000"))
MAP_CHUNK_OVERLAP = int(os.getenv("MAP_CHUNK_OVERLAP", "400"))

# Server
HOST = os.getenv("HOST", "127.0.0.1")
PORT = int(os.getenv("PORT", "8000"))
