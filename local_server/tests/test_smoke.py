"""Offline smoke tests: no GPU, no model downloads, no network.

Run: cd local_server && python -m pytest -q
"""

from __future__ import annotations

import asyncio
import base64
import json
import sys
from pathlib import Path

import httpx
import numpy as np
import pytest
from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from xiaoyu_server.app import create_app  # noqa: E402
from xiaoyu_server.audio import EnergyVAD, float_to_wav, wav_to_float  # noqa: E402
from xiaoyu_server.config import load_config  # noqa: E402
from xiaoyu_server.protocol import KIND_AUDIO_CLIP, KIND_MIC_PCM, KIND_VIDEO_FRAME, pack, unpack  # noqa: E402
from xiaoyu_server.providers.asr import MockASR  # noqa: E402
from xiaoyu_server.providers.avatar import StaticAvatar  # noqa: E402
from xiaoyu_server.providers.base import AvatarProvider  # noqa: E402
from xiaoyu_server.providers.llm import (  # noqa: E402
    LlamaCppServerLLM, MockLLM, OllamaLLM, OpenAICompatLLM, build_llm)
from xiaoyu_server.providers.tts import MockTTS  # noqa: E402
from xiaoyu_server.runtime import Runtime  # noqa: E402


class FakeVideoAvatar(AvatarProvider):
    backend = "fake"
    fps = 10

    @property
    def renders_video(self) -> bool:
        return True

    def prepare(self, avatar_key, image_bytes):
        return image_bytes is not None

    def render(self, avatar_key, clip):
        for i in range(3):
            yield b"\xff\xd8jpeg%d" % i


def mock_runtime(config, avatar=None):
    return Runtime(config, asr=MockASR(), tts=MockTTS(), avatar=avatar or StaticAvatar(),
                   llms={"mock": MockLLM()})


@pytest.fixture()
def config():
    cfg = load_config("/nonexistent.yaml")
    cfg["llm"]["backend"] = "mock"
    return cfg


def test_config_defaults_offer_three_llm_backends(config):
    for backend in ("ollama", "llamacpp", "openai"):
        assert backend in config["llm"]
    assert config["llm"]["llamacpp"]["base_url"] == "http://127.0.0.1:8080"


def test_protocol_roundtrip():
    kind, header, payload = unpack(pack(KIND_AUDIO_CLIP, {"id": "a", "format": "wav"}, b"xyz"))
    assert (kind, header, payload) == (KIND_AUDIO_CLIP, {"id": "a", "format": "wav"}, b"xyz")
    assert unpack(pack(KIND_MIC_PCM, None, b"\x00\x01")) == (KIND_MIC_PCM, {}, b"\x00\x01")


def test_vad_segments_one_utterance():
    vad = EnergyVAD(silence_ms=200, min_speech_ms=100)
    t = np.arange(1600, dtype=np.float32) / 16000
    loud = 0.3 * np.sin(2 * np.pi * 300 * t)
    quiet = np.zeros(1600, dtype=np.float32)
    outputs = [vad.push(c) for c in [loud] * 5 + [quiet] * 3]
    finished = [o for o in outputs if o is not None]
    assert len(finished) == 1 and finished[0].size >= 8000


def test_wav_helpers_roundtrip():
    pcm = np.linspace(-0.5, 0.5, 800, dtype=np.float32)
    back, rate = wav_to_float(float_to_wav(pcm, 16000))
    assert rate == 16000 and np.allclose(back, pcm, atol=1e-3)


def test_health_and_chat_proxy(config):
    app = create_app(config, mock_runtime(config), load_models=False)
    with TestClient(app) as client:
        health = client.get("/health").json()
        assert health["ok"] is True
        assert health["llm"]["backend"] == "mock"
        assert set(health["llm_backends"]) == {"ollama", "llamacpp", "openai"}
        r = client.post("/v1/chat/completions", json={"messages": [{"role": "user", "content": "你好"}]})
        assert "你好" in r.json()["choices"][0]["message"]["content"]
        assert client.post("/v1/tts", json={"text": "测试"}).headers["content-type"] == "audio/wav"


def test_token_is_enforced(config):
    config["server"]["token"] = "secret"
    app = create_app(config, mock_runtime(config), load_models=False)
    with TestClient(app) as client:
        assert client.get("/health").status_code == 401
        assert client.get("/health?token=secret").status_code == 200


def _drain_until(ws, wanted):
    seen = []
    while True:
        msg = ws.receive()
        if msg.get("bytes") is not None:
            seen.append(unpack(msg["bytes"]))
            continue
        data = json.loads(msg["text"])
        seen.append(data)
        if data.get("type") == wanted:
            return seen


def test_websocket_session_text_voice_and_video(config):
    app = create_app(config, mock_runtime(config, FakeVideoAvatar()), load_models=False)
    with TestClient(app) as client, client.websocket_connect("/ws/session") as ws:
        ws.send_json({"type": "hello", "character": {"id": "c1", "name": "小遇"},
                      "image_b64": base64.b64encode(b"img").decode(), "llm_backend": "mock"})
        ready = _drain_until(ws, "ready")[-1]
        assert ready["avatar"] == "fake" and ready["llm"]["ready"]

        ws.send_json({"type": "chat", "id": "r1", "messages": [
            {"role": "system", "content": "你是小遇"}, {"role": "user", "content": "今天好累"}]})
        events = _drain_until(ws, "llm_done")
        assert "今天好累" in "".join(e["delta"] for e in events if isinstance(e, dict) and e.get("type") == "llm_delta")

        ws.send_json({"type": "tts", "id": "r1-0", "text": "辛苦啦。", "avatar": True})
        events = _drain_until(ws, "tts_done")
        binaries = [e for e in events if isinstance(e, tuple)]
        assert binaries[0][0] == KIND_AUDIO_CLIP and binaries[0][1]["frames_pending"] is True
        assert [b[0] for b in binaries[1:]] == [KIND_VIDEO_FRAME] * 3
        assert events[-1]["frames"] == 3

        t = np.arange(16000, dtype=np.float32) / 16000
        speech = (0.3 * np.sin(2 * np.pi * 300 * t) * 32767).astype("<i2").tobytes()
        silence = np.zeros(16000, dtype="<i2").tobytes()
        for chunk in (speech[i:i + 3200] for i in range(0, len(speech), 3200)):
            ws.send_bytes(pack(KIND_MIC_PCM, None, chunk))
        for chunk in (silence[i:i + 3200] for i in range(0, len(silence), 3200)):
            ws.send_bytes(pack(KIND_MIC_PCM, None, chunk))
        asr = _drain_until(ws, "asr")[-1]
        assert asr["final"] and "测试语音" in asr["text"]


def _transport(handler):
    return httpx.AsyncClient(transport=httpx.MockTransport(handler))


def test_ollama_native_stream():
    def handler(request):
        assert request.url.path == "/api/chat"
        body = json.loads(request.content)
        assert body["model"] == "qwen2.5:7b" and body["stream"] is True
        lines = [{"message": {"content": "你"}}, {"message": {"content": "好"}}, {"done": True}]
        return httpx.Response(200, text="\n".join(json.dumps(x) for x in lines))

    llm = OllamaLLM({"model": "qwen2.5:7b"}, _transport(handler))

    async def run():
        return "".join([d async for d in llm.stream_chat([], temperature=0.5, max_tokens=8)])

    assert asyncio.run(run()) == "你好"


def test_llamacpp_server_backend_uses_openai_route_and_health():
    calls = []

    def handler(request):
        calls.append(request.url.path)
        if request.url.path == "/health":
            return httpx.Response(200, json={"status": "ok"})
        assert request.url.path == "/v1/chat/completions"
        sse = "".join(f"data: {json.dumps({'choices': [{'delta': {'content': c}}]})}\n\n" for c in "嗨!")
        return httpx.Response(200, text=sse + "data: [DONE]\n\n")

    llm = LlamaCppServerLLM({}, _transport(handler))
    assert llm.base_url == "http://127.0.0.1:8080/v1"

    async def run():
        status = await llm.health()
        text = "".join([d async for d in llm.stream_chat([], temperature=0.5, max_tokens=8)])
        return status, text

    status, text = asyncio.run(run())
    assert status.ready and status.backend == "llamacpp" and text == "嗨!"
    assert calls == ["/health", "/v1/chat/completions"]


def test_llamacpp_loading_reports_not_ready():
    llm = LlamaCppServerLLM({}, _transport(lambda r: httpx.Response(503, json={"error": "loading"})))
    status = asyncio.run(llm.health())
    assert not status.ready and "加载" in status.detail


def test_build_llm_backends(config):
    assert isinstance(build_llm(config["llm"], "ollama"), OllamaLLM)
    assert isinstance(build_llm(config["llm"], "llamacpp"), LlamaCppServerLLM)
    openai = build_llm(config["llm"], "openai")
    assert isinstance(openai, OpenAICompatLLM) and not isinstance(openai, LlamaCppServerLLM)
