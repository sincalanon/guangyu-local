@echo off
REM llama.cpp llama-server with CUDA (RTX 3050 8GB example)
REM 1) Download llama-bXXXX-bin-win-cuda-12.4-x64.zip AND cudart-llama-bin-win-cuda-12.4-x64.zip
REM    from https://github.com/ggml-org/llama.cpp/releases and unzip both into one folder.
REM 2) Download a GGUF, e.g. qwen2.5-3b-instruct-q4_k_m.gguf (fits beside TTS + MuseTalk on 8GB)
REM    or qwen2.5-7b-instruct-q4_k_m-00001-of-00002.gguf (+ part 2; LLM-heavy setups).
REM 3) Edit LLAMA_DIR / MODEL below, run this file, then set llm.backend: llamacpp in config.yaml
REM    (or choose "llama.cpp" in the app's local server settings).
chcp 65001 >nul
setlocal
set LLAMA_DIR=%~dp0..\third_party\llama.cpp
set MODEL=%~dp0..\models\qwen2.5-3b-instruct-q4_k_m.gguf
REM -ngl 99: offload all layers to GPU. Lower it (e.g. 20) if CUDA runs out of memory.
REM -c 4096: context length. --host 127.0.0.1 keeps llama-server private; the phone talks to xiaoyu_server.
"%LLAMA_DIR%\llama-server.exe" -m "%MODEL%" -ngl 99 -c 4096 --host 127.0.0.1 --port 8080 %*
if errorlevel 1 pause
