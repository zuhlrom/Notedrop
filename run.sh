#!/usr/bin/env bash
# Convenience launcher: creates a venv on first run, installs deps, starts the server.
set -euo pipefail
cd "$(dirname "$0")"

if [ ! -d ".venv" ]; then
  echo "Creating virtualenv…"
  python3 -m venv .venv
fi

# shellcheck disable=SC1091
source .venv/bin/activate

# Verify the *actual* runtime imports work, not just that the top-level
# package directory exists. faster-whisper has a known bad transitive
# (missing `requests`) that we work around in requirements.txt, but if a
# previous install already created the venv we still need to (re)install.
NEED_INSTALL=0
if ! python -c "import fastapi, faster_whisper, requests, httpx" 2>/dev/null; then
  NEED_INSTALL=1
fi
# Detect requirements.txt newer than the venv's marker so updates apply.
MARK=".venv/.requirements.installed"
if [ ! -f "$MARK" ] || [ "requirements.txt" -nt "$MARK" ]; then
  NEED_INSTALL=1
fi

if [ "$NEED_INSTALL" = "1" ]; then
  echo "Installing / updating dependencies…"
  pip install --upgrade pip >/dev/null
  pip install -r requirements.txt
  touch "$MARK"
fi

if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "WARNING: ffmpeg not found on PATH. Install with:  brew install ffmpeg"
fi

echo
echo "Starting server at http://127.0.0.1:${PORT:-8000}"
echo "Make sure LM Studio's local server is running on ${LMSTUDIO_BASE_URL:-http://localhost:1234/v1}"
echo
exec python server.py
