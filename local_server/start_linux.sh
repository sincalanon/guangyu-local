#!/usr/bin/env bash
# Xiaoyu local model server - Linux/macOS launcher. Usage: ./start_linux.sh [--mock]
set -euo pipefail
cd "$(dirname "$0")"
PY=${PYTHON:-python3}
if [ ! -x .venv/bin/python ]; then
  echo "[*] Creating virtual environment .venv ..."
  "$PY" -m venv .venv
  .venv/bin/python -m pip install --upgrade pip
  .venv/bin/python -m pip install -r requirements.txt
  echo "[*] Optional model packages: .venv/bin/pip install -r requirements-models.txt"
fi
[ -f config.yaml ] || { cp config.example.yaml config.yaml; echo "[*] Created config.yaml"; }
echo "[*] Starting server. Enter one of the http://<LAN-IP>:8765 addresses below in the app."
exec .venv/bin/python -m xiaoyu_server "$@"
