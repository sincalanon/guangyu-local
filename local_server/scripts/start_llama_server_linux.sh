#!/usr/bin/env bash
# llama.cpp llama-server with CUDA. Build: cmake -B build -DGGML_CUDA=ON && cmake --build build -j
set -euo pipefail
LLAMA_SERVER=${LLAMA_SERVER:-llama-server}
MODEL=${MODEL:-"$(dirname "$0")/../models/qwen2.5-3b-instruct-q4_k_m.gguf"}
exec "$LLAMA_SERVER" -m "$MODEL" -ngl "${NGL:-99}" -c "${CTX:-4096}" --host 127.0.0.1 --port "${PORT:-8080}" "$@"
