<p align="center"><img src="assets/branding/guangyu/png/guangyu_horizontal_1280x720.png" alt="光遇 Guangyu" width="640"></p>

# 光遇 Guangyu Local

**简体中文** | [English](README.en.md)

一款使用 Flutter 开发的数字人陪伴 App，支持定制形象、人设和声音，进行实时语音与视频互动。

支持 **iOS / Android** · 当前版本 `0.1.0+1` · **内测中** · 接入 Vidu S2-Avatar 实时版

> **guangyu-local 修改版**：本仓库是 [hsuehly/xiaoyu](https://github.com/hsuehly/xiaoyu) 的修改版本（modified version），在保留原有云端 Vidu 功能的基础上，重构了可插拔的模型提供者架构（ASR / LLM / TTS / 口型），并新增在局域网电脑上运行的[本地模型服务](#本地模型)（Ollama / llama.cpp / faster-whisper / SenseVoice / CosyVoice2 / MuseTalk）。感谢原作者 hsuehly。

## 界面预览

深色背景搭配淡紫色强调色，包含品牌启动图、浮动双 Tab 导航、横向角色列表、全屏通话和文字／动作输入面板。

以下为 iOS 界面截图，展示首页、我的、角色创建和通话界面。

| 首页 | 我的 | 创建角色 |
| --- | --- | --- |
| ![iOS 首页](docs/images/ios-home.png) | ![iOS 我的](docs/images/ios-me.png) | ![iOS 创建角色](docs/images/ios-edit.png) |

| 通话画面一 | 通话画面二 | 通话画面三 | 通话画面四 |
| --- | --- | --- | --- |
| ![iOS 通话画面一](docs/images/ios-live1.png) | ![iOS 通话画面二](docs/images/ios-live2.png) | ![iOS 通话画面三](docs/images/ios-live3.png) | ![iOS 通话画面四](docs/images/ios-live4.png) |

## 核心功能

- **角色定制**：选择官方形象或上传照片，设置人设，支持编辑和保存草稿。
- **音色选择**：提供千问与豆包音色，支持分类选择和试听。
- **实时通话**：全屏数字人互动，支持麦克风静音、播放开关、输出路由和挂断。
- **文字与动作**：千问支持文字对话；千问与豆包均支持分类快捷动作。
- **历史记录**：本地保存角色、通话及消息，支持查看详情和核对平台结束状态。
- **本地模型（修改版新增）**：设置中可切换「云端 Vidu / 本地服务器 / 自定义 OpenAI 兼容 API」，本地服务器支持 Ollama、llama.cpp、faster-whisper、SenseVoice、CosyVoice2 与 MuseTalk 口型。

## 快速开始

[下载 Android APK](https://github.com/hsuehly/xiaoyu/releases) · [自动发布说明](docs/ANDROID_RELEASE.md)

[iOS 未签名 IPA](https://github.com/hsuehly/xiaoyu/releases) · [构建与重签说明](docs/IOS_RELEASE.md)（需要自行重签后安装）

开发环境使用 Flutter `3.50.0` / Dart `3.14.0`；支持 Android 8.0+、iOS 15+。平台 SDK 与签名配置见[开发指南](docs/DEVELOPMENT.md)。

```sh
git clone https://github.com/sincalanon/guangyu-local.git
cd guangyu-local
flutter pub get
flutter devices
flutter run -d DEVICE_ID
```

将 `DEVICE_ID` 替换为设备列表中的 ID。运行后：

1. 在“我的 → 右上角设置 → 账号设置”配置并检查 Vidu API Key（使用本地模型时跳过此步，改在“设置 → 模型来源”选择本地服务器，见[本地模型](#本地模型)）。
2. 选择官方形象或上传照片，填写人设、选择音色，等待形象就绪。
3. 点击“我的数字人”中的角色图片，确认计费并允许麦克风访问后开始通话。

真实通话需要 [Vidu](https://platform.vidu.cn/) 实时调用权限及余额，费用和结束状态以平台记录为准。出现“待核对”时，请到历史记录继续核对。

豆包国内版支持语音与快捷动作，暂不支持文字对话及通话中换音色。通话需保持 App 在前台。

当前处于内测阶段，组件版、知识库导入、记忆管理及 App 内声音克隆尚未开放，完整范围见[使用说明](docs/USAGE.md)。

## 本地模型

除了原有的云端 Vidu 实时数字人，本修改版增加了**本地模型模式**：在你自己的 Windows / Linux 电脑上运行 `local_server/`，手机通过局域网连接，语音识别（ASR）、大模型（LLM）、语音合成（TTS）和口型视频（Avatar）全部在本地完成，不经过 Vidu、不产生平台计费。

App 内路径：**我的 → 设置 → 模型来源**，三选一：

| 模型来源 | 说明 |
| --- | --- |
| 云端 Vidu | 原有行为：Vidu S2-Avatar 实时版 + 声网，需要 Vidu API Key |
| 本地服务器 | 填写电脑的局域网地址（如 `192.168.1.10:8765`），点「测试连接」；可选择 LLM 后端（服务器默认 / Ollama / llama.cpp / OpenAI 兼容）、模型名以及是否启用实时口型视频 |
| 自定义 OpenAI 兼容 API | 只做文字对话：填写 Base URL、Key、模型名，回复以字幕显示（适合直接连 LM Studio、llama-server 或任意兼容 API） |

本地模式的通话流程：手机麦克风（PCM16/16 kHz）→ 服务器端 VAD + ASR → 手机把识别文字和人设发给 LLM（流式）→ 按句送 TTS → 手机播放音频；开启口型时服务器用 MuseTalk 根据角色照片生成 JPEG 帧并与音频同步显示。显卡跟不上实时（实时系数低于 0.9）时自动降级为「音频 + 角色照片」。通话中的文字输入和快捷动作在本地模式同样可用（动作会作为场景提示交给大模型）。

### 安装步骤（Windows + NVIDIA 显卡）

1. 安装 [Python 3.10/3.11](https://www.python.org/downloads/windows/)（勾选 Add to PATH）、最新 NVIDIA 驱动；需要 MuseTalk / CosyVoice 时再安装 [CUDA Toolkit](https://developer.nvidia.com/cuda-downloads) 和 [FFmpeg](https://github.com/BtbN/FFmpeg-Builds/releases)（加入 PATH）。
2. 准备 LLM（二选一，详见下方 llama.cpp 小节）：
   - **Ollama**：安装 [Ollama](https://ollama.com/download)，运行 `ollama pull qwen2.5:7b`（8 GB 显存同时跑口型时建议 `qwen2.5:3b`）。
   - **llama.cpp**：下载 llama-server 和 GGUF 模型，运行 `local_server\scripts\start_llama_server_windows.bat`。
3. 双击 `local_server\start_windows.bat`：首次会创建 `.venv`、安装核心依赖、生成 `config.yaml`，并放行 8765 端口。可先用 `start_windows.bat --mock` 不加载任何模型，验证手机能否连通。
4. 按需安装模型依赖：`.venv\Scripts\pip install -r requirements-models.txt`（faster-whisper、FunASR、edge-tts）。CosyVoice2 与 MuseTalk 依赖较重，请把它们的仓库克隆到 `local_server\third_party\` 并按各自 README 安装（详见 [local_server/README.md](local_server/README.md)）。
5. 编辑 `config.yaml` 选择各阶段后端，重新运行脚本。窗口里会打印 `手机端服务器地址: http://192.168.x.x:8765`。
6. 手机与电脑连同一 Wi-Fi，在 App「模型来源 → 本地服务器」填写该地址，点「测试连接」，保存后点击角色即可通话。

Linux 使用 `local_server/start_linux.sh`、`scripts/start_llama_server_linux.sh`，步骤相同。服务器提供 `GET /health`（测试连接）、`POST /v1/chat/completions`（OpenAI 兼容代理）、`POST /v1/tts` 和 `WS /ws/session`。

### llama.cpp

llama.cpp 是一等公民后端（`config.yaml` 中 `llm.backend: llamacpp`），两种模式：

- `mode: server`（默认，推荐）：连接官方 `llama-server` 的 OpenAI 兼容接口 `/v1/chat/completions`，默认地址 `http://127.0.0.1:8080`，并用其 `/health` 判断模型是否加载完毕。
- `mode: python`：通过 `llama-cpp-python` 在服务进程内直接加载 GGUF（`pip install -r requirements-llamacpp.txt`，需选择与 CUDA 匹配的预编译轮子）。

Windows CUDA 示例：在 [llama.cpp Releases](https://github.com/ggml-org/llama.cpp/releases) 下载 `llama-bXXXX-bin-win-cuda-12.4-x64.zip` 和 `cudart-llama-bin-win-cuda-12.4-x64.zip`（驱动较新也可选 cuda-13.x），解压到同一目录，然后：

```bat
llama-server -m qwen2.5-7b-instruct-q4_k_m.gguf -ngl 99 -c 4096 --port 8080
```

Qwen2.5-7B 的 Q4_K_M 在 Hugging Face 上分成两个分片（`qwen2.5-7b-instruct-q4_k_m-00001-of-00002.gguf` / `-00002-of-00002.gguf`），下载两个文件后 `-m` 指向第一个分片即可。显存不足时降低 `-ngl`（如 20）让部分层留在内存。App 中「LLM 后端」选 **llama.cpp** 即可让本次通话使用它。

### 模型下载

以下链接均已在 2026-12-03 逐一访问确认可打开。

| 用途 | 模型 / 软件 | 下载地址 |
| --- | --- | --- |
| LLM | Ollama | [ollama.com/download](https://ollama.com/download) · 模型页 [qwen2.5](https://ollama.com/library/qwen2.5) · [qwen3](https://ollama.com/library/qwen3) |
| LLM | llama.cpp（llama-server） | [GitHub 仓库](https://github.com/ggml-org/llama.cpp) · [Releases（选 win-cuda 版本）](https://github.com/ggml-org/llama.cpp/releases) · 可选 [llama-cpp-python](https://github.com/abetlen/llama-cpp-python) |
| LLM | Qwen2.5-7B-Instruct GGUF | [Hugging Face](https://huggingface.co/Qwen/Qwen2.5-7B-Instruct-GGUF) · [ModelScope 镜像](https://modelscope.cn/models/Qwen/Qwen2.5-7B-Instruct-GGUF) |
| LLM（8 GB 共用推荐） | Qwen2.5-3B-Instruct GGUF（`qwen2.5-3b-instruct-q4_k_m.gguf` 单文件） | [Hugging Face](https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF) · [ModelScope 镜像](https://modelscope.cn/models/Qwen/Qwen2.5-3B-Instruct-GGUF) |
| LLM（可选） | LM Studio | [lmstudio.ai](https://lmstudio.ai/)（作为 OpenAI 兼容服务，默认 `http://127.0.0.1:1234/v1`） |
| ASR | faster-whisper | [GitHub](https://github.com/SYSTRAN/faster-whisper) · small：[Hugging Face](https://huggingface.co/Systran/faster-whisper-small) / [ModelScope](https://modelscope.cn/models/Systran/faster-whisper-small) · large-v3：[Hugging Face](https://huggingface.co/Systran/faster-whisper-large-v3) / [ModelScope](https://modelscope.cn/models/Systran/faster-whisper-large-v3) |
| ASR | SenseVoiceSmall（FunASR） | [FunASR](https://github.com/modelscope/FunASR) · [Hugging Face FunAudioLLM/SenseVoiceSmall](https://huggingface.co/FunAudioLLM/SenseVoiceSmall) · [ModelScope iic/SenseVoiceSmall](https://modelscope.cn/models/iic/SenseVoiceSmall) |
| TTS | CosyVoice2-0.5B | [CosyVoice 仓库](https://github.com/FunAudioLLM/CosyVoice) · [Hugging Face FunAudioLLM/CosyVoice2-0.5B](https://huggingface.co/FunAudioLLM/CosyVoice2-0.5B) · [ModelScope iic/CosyVoice2-0.5B](https://modelscope.cn/models/iic/CosyVoice2-0.5B) |
| TTS 备用 | edge-tts（需联网，不占显存） | [GitHub](https://github.com/rany2/edge-tts) |
| 口型 | MuseTalk 1.5 | [仓库](https://github.com/TMElyralab/MuseTalk) · [权重 TMElyralab/MuseTalk](https://huggingface.co/TMElyralab/MuseTalk/tree/main) |
| 口型依赖（MuseTalk README 所列） | sd-vae-ft-mse | [Hugging Face](https://huggingface.co/stabilityai/sd-vae-ft-mse/tree/main) |
| 〃 | whisper-tiny | [Hugging Face](https://huggingface.co/openai/whisper-tiny/tree/main) |
| 〃 | DWPose | [Hugging Face](https://huggingface.co/yzd-v/DWPose/tree/main) |
| 〃 | SyncNet（LatentSync，README 列出，主要用于训练） | [Hugging Face](https://huggingface.co/ByteDance/LatentSync/tree/main) |
| 〃 | face-parse-bisent `79999_iter.pth` | [Google Drive](https://drive.google.com/file/d/154JgKpzCPW82qINcVieuPH3fZ2e0P812/view) |
| 〃 | resnet18 | [download.pytorch.org](https://download.pytorch.org/models/resnet18-5c106cde.pth) |

MuseTalk 也提供 `download_weights.bat` / `download_weights.sh` 一键下载，权重目录结构以其 README 为准。

### 8 GB 显存（RTX 3050）硬件建议

以下显存占用为按模型大小估算的参考值，**尚未在 RTX 3050 实机测量**，请以任务管理器 / `nvidia-smi` 实际读数为准：

| 组件 | 约占显存 | 建议 |
| --- | --- | --- |
| Qwen2.5-7B Q4_K_M | ~5–5.5 GB（4K 上下文） | 单独跑 LLM 时流畅；与 MuseTalk 同时运行会不够 |
| Qwen2.5-3B Q4_K_M | ~2.5 GB | 与 TTS / 口型共用显卡时推荐 |
| faster-whisper small（int8） | ~1 GB；也可 `device: cpu`（32 GB 内存足够） | 推荐 small；large-v3 更准但占 3 GB 左右 |
| SenseVoiceSmall | ~1 GB，CPU 也很快 | 中文识别快，推荐放 CPU |
| CosyVoice2-0.5B（fp16） | ~2–3 GB | 显存紧张时改 `tts.backend: edge` |
| MuseTalk 1.5（fp16） | ~3–4 GB | `fps: 15~20`、`batch_size: 4~8`；跟不上会自动降级 |

推荐组合：
- **方案 A（完整口型）**：LLM 用 `qwen2.5:3b`（或 llama.cpp 3B GGUF）+ ASR 放 CPU + CosyVoice2 + MuseTalk。
- **方案 B（对话质量优先）**：LLM 用 `qwen2.5:7b` + ASR 放 CPU + CosyVoice2 或 edge-tts + 关闭口型（App 中关掉「实时口型视频」），画面为角色照片。
- 显存仍不足时，llama.cpp 降低 `-ngl`，把部分层放到 32 GB 内存中，速度会变慢。

## 详细文档

| 文档 | 内容 |
| --- | --- |
| [使用说明](docs/USAGE.md) | 账号配置、创建角色、通话操作、功能限制与数据说明 |
| [开发指南](docs/DEVELOPMENT.md) | 开发环境、iOS 签名、生成代码、构建与项目结构 |
| [本地模型服务](local_server/README.md) | local_server 配置、协议、MuseTalk / CosyVoice 安装 |
| [工程约束](AGENTS.md) · [Harness](docs/HARNESS.md) | 开发流程、测试、覆盖率及设备验收 |
| [产品需求](docs/PRD.md) · [技术架构](docs/TECHNICAL_ARCHITECTURE.md) · [实施决策](docs/DECISIONS.md) | 产品行为、分层设计与技术选型 |
| [音色目录](docs/VOICE_CATALOG.md) · [快捷动作](docs/QUICK_ACTIONS.md) | 供应商能力、目录映射与维护 |
| [设计参考](design.html) · [设计说明](DESIGN.md) · [玻璃组件迁移](docs/LIQUID_GLASS_EASY_MIGRATION.md) | 页面外观与组件约定 |

## 相关链接

[Vidu 开发平台](https://platform.vidu.cn/) · [Flutter 官网](https://flutter.dev/) · [LINUX DO 社区](https://linux.do/)

## 许可证

Copyright (c) 2026 hsuehly. 原创代码采用 [AGPL-3.0-only](LICENSE)，使用、修改及分发须遵守协议中的源码提供义务。

本仓库为修改版本：2026-12 起由 sincalanon 修改（新增模型提供者抽象、本地模型模式与 `local_server/`），修改部分同样以 AGPL-3.0-only 发布，原版权声明保持不变。原项目：<https://github.com/hsuehly/xiaoyu>。本地模型（Qwen、Whisper、SenseVoice、CosyVoice、MuseTalk 等）及其权重遵循各自许可证，需用户自行下载。

品牌标识和第三方素材不包含在上述代码授权中；第三方依赖与 SDK 遵循各自许可证及服务条款。
