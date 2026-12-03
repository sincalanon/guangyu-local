# 小遇本地模型服务 local_server

手机端「设置 → 模型来源 → 本地服务器」连接的电脑端服务。Python 3.10+，FastAPI + WebSocket。

本目录属于 [guangyu-local](https://github.com/sincalanon/guangyu-local)（[hsuehly/xiaoyu](https://github.com/hsuehly/xiaoyu) 的修改版本），以 AGPL-3.0-only 发布。

## 目录

```text
local_server/
  start_windows.bat / start_linux.sh      一键启动（创建 .venv、安装核心依赖、生成 config.yaml）
  scripts/start_llama_server_*.{bat,sh}   llama.cpp llama-server（CUDA）示例
  config.example.yaml                     全部配置项与默认值（复制为 config.yaml 修改）
  requirements.txt                        核心依赖（--mock、Ollama、llama-server、OpenAI 兼容）
  requirements-models.txt                 faster-whisper / FunASR / edge-tts
  requirements-llamacpp.txt               可选：进程内 llama-cpp-python
  xiaoyu_server/
    app.py        HTTP + WebSocket 路由
    session.py    单个手机连接：VAD/ASR、LLM 流式、TTS + 口型帧
    runtime.py    模型加载与按后端缓存 LLM
    protocol.py   二进制帧格式（与 App lib/data/services/local_server_protocol.dart 一致）
    providers/    base.py 接口；asr.py / llm.py / tts.py / avatar.py 各后端实现
  tests/test_smoke.py   离线冒烟测试（mock 模型，无需 GPU）
  third_party/          放置 CosyVoice、MuseTalk、llama.cpp（不纳入版本库）
  models/               放置 GGUF 等权重（不纳入版本库）
```

## 快速开始

```bat
cd local_server
start_windows.bat --mock      :: 不加载模型，先验证手机能连上
start_windows.bat             :: 按 config.yaml 加载真实模型
```

启动日志会打印 `手机端服务器地址: http://192.168.x.x:8765`，填入 App 后点「测试连接」。也可以在电脑浏览器访问 `http://127.0.0.1:8765/health` 查看各组件状态，`/health?backend=llamacpp` 可探测指定 LLM 后端。

设置 `server.token` 后，App 的「访问令牌」需要填写相同值。

## LLM 后端

| `llm.backend` | 说明 |
| --- | --- |
| `ollama` | Ollama 原生 `/api/chat` 流式接口，默认 `http://127.0.0.1:11434`，模型 `qwen2.5:7b` |
| `llamacpp` | `mode: server` 连接 llama-server（`/v1/chat/completions` + `/health`，默认 `http://127.0.0.1:8080`）；`mode: python` 用 llama-cpp-python 进程内加载 GGUF |
| `openai` | 任意 OpenAI 兼容端点（LM Studio、vLLM、云端 API） |
| `mock` | 测试用回声模型 |

App 中「LLM 后端」选择会随每次通话发送（`hello.llm_backend`），服务器使用 `config.yaml` 中对应段落的配置；「模型名称」覆盖该段的 `model`。

## ASR / TTS / 口型

- **faster-whisper**：`pip install faster-whisper`。`model` 可写 `small` / `large-v3`（自动从 Hugging Face 下载），国内网络可先从 ModelScope 镜像下载到 `models/faster-whisper-small` 再填目录。
- **SenseVoice**：`pip install funasr`，`model: iic/SenseVoiceSmall` 会从 ModelScope 下载。
- **CosyVoice2**：
  ```bat
  cd local_server\third_party
  git clone --recursive https://github.com/FunAudioLLM/CosyVoice.git
  cd CosyVoice && pip install -r requirements.txt
  ```
  再把 `CosyVoice2-0.5B` 下载到 `third_party/CosyVoice/pretrained_models/CosyVoice2-0.5B`。默认使用仓库自带的 `asset/zero_shot_prompt.wav` 作为零样本音色；可在 `tts.cosyvoice.voices` 按 App 音色名配置自己的参考音频。CosyVoice 加载失败时自动使用 `tts.fallback`（默认 edge-tts）。
- **MuseTalk 1.5**：
  ```bat
  cd local_server\third_party
  git clone https://github.com/TMElyralab/MuseTalk.git
  cd MuseTalk && pip install -r requirements.txt
  pip install --no-cache-dir -U openmim && mim install mmengine && mim install "mmcv==2.0.1" && mim install "mmdet==3.1.0" && mim install "mmpose==1.1.0"
  download_weights.bat
  ```
  需要 FFmpeg 在 PATH 中。服务器在每次通话开始时用角色照片做一次人脸检测与预处理（同一照片会缓存），之后每句话只跑 whisper 特征 + UNet + VAE。生成实时系数低于 `avatar.min_realtime_factor` 时本次通话自动切换为静态形象。MuseTalk 官方推荐 Python 3.10 + PyTorch 2.0.1/CUDA 11.8，与 CosyVoice 的依赖版本可能冲突（两者需在同一进程、同一虚拟环境中加载）。安装冲突时可改用 `tts.backend: edge`，或先关闭口型（`avatar.backend: static`），本组合尚未在实机验证。

## WebSocket 协议（/ws/session）

文本消息为带 `type` 的 JSON；二进制消息为 `1 字节类型 | 4 字节大端头长度 | JSON 头 | 数据`。

| 方向 | 消息 | 说明 |
| --- | --- | --- |
| App → 服务器 | `hello` | 角色 id/名称/音色、照片 base64、`llm_backend`、`llm_model`、`want_video` |
| 服务器 → App | `ready` | `avatar`（musetalk/static）、`fps`、`llm.ready` |
| App → 服务器 | 二进制 1 | 麦克风 PCM16 单声道 16 kHz |
| 服务器 → App | `vad` / `asr` | 开始说话（用于打断）/ 一句识别结果 |
| App → 服务器 | `chat` | `id` + 完整 messages（system 为角色人设） |
| 服务器 → App | `llm_delta` / `llm_done` | 流式回复 |
| App → 服务器 | `tts` | `id`、`text`、`voice`、`avatar` |
| 服务器 → App | 二进制 2 / 3、`tts_done` | 一句音频（wav/mp3）/ 口型 JPEG 帧 |
| App → 服务器 | `cancel` | 打断：取消进行中的回复与合成 |

HTTP：`GET /health`、`POST /v1/chat/completions`（OpenAI 兼容代理）、`GET /v1/models`、`POST /v1/tts`。

## 测试

```sh
pip install -r requirements-dev.txt
python -m pytest -q
```

测试使用 mock ASR/LLM/TTS 与假口型，验证配置、协议、VAD、HTTP、WebSocket 全流程，以及 Ollama / llama-server 客户端的请求格式（httpx MockTransport）。真实模型与 GPU 性能需要在你的电脑上验证。
