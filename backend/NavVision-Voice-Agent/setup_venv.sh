#!/usr/bin/env bash
set -euo pipefail

echo "============================================"
echo " NavVision Agent – Linux/macOS Setup Script"
echo "============================================"

# Check Python 3.10+
if ! command -v python3 &>/dev/null; then
  echo "ERROR: python3 not found. Install Python 3.10+ first."
  exit 1
fi

PYVER=$(python3 -c "import sys; print(sys.version_info >= (3, 10))")
if [ "$PYVER" != "True" ]; then
  echo "ERROR: Python 3.10+ required."
  exit 1
fi

echo ""
echo "[1/4] Creating virtual environment..."
python3 -m venv .venv

echo "[2/4] Activating environment..."
# shellcheck disable=SC1091
source .venv/bin/activate

echo "[3/4] Upgrading pip..."
pip install --upgrade pip

echo "[4/4] Installing dependencies..."
pip install -r requirements.txt

echo ""
echo "[Extra] Downloading Silero VAD model weights..."
python -c "from livekit.plugins import silero; silero.VAD.load()"

echo ""
echo "============================================"
echo " Setup complete!"
echo ""
echo " Next steps:"
echo "   1. cp .env.example .env  →  fill in values"
echo "   2. Install Ollama: https://ollama.com"
echo "   3. ollama pull llama3.2:3b"
echo "   4. source .venv/bin/activate"
echo "   5. python agent.py dev"
echo "============================================"
