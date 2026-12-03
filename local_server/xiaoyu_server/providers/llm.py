"""LLM backends: Ollama, llama.cpp (llama-server or in-process llama-cpp-python),
any OpenAI-compatible endpoint, and a mock for tests."""

from __future__ import annotations

import asyncio
import json
import threading
from typing import AsyncIterator

import httpx

from .base import LLMProvider, ProviderStatus


def _timeout() -> httpx.Timeout:
    return httpx.Timeout(connect=5.0, read=120.0, write=30.0, pool=5.0)


def _is_local(url: str) -> bool:
    host = httpx.URL(url).host
    return (host in ("localhost", "127.0.0.1", "::1") or host.startswith("192.168.")
            or host.startswith("10.") or host.endswith(".local")
            or any(host.startswith(f"172.{n}.") for n in range(16, 32)))


def _client_for(url: str) -> httpx.AsyncClient:
    # A system proxy (common with VPN tools on Windows) must not capture LAN /
    # loopback model servers, so environment proxies apply only to remote URLs.
    return httpx.AsyncClient(timeout=_timeout(), trust_env=not _is_local(url))


class OllamaLLM(LLMProvider):
    """Ollama native API (POST /api/chat, NDJSON stream)."""

    backend = "ollama"

    def __init__(self, cfg: dict, client: httpx.AsyncClient | None = None):
        self.base_url = cfg.get("base_url", "http://127.0.0.1:11434").rstrip("/")
        self.model = cfg.get("model", "qwen2.5:7b")
        self.keep_alive = cfg.get("keep_alive", "30m")
        self.num_ctx = int(cfg.get("num_ctx", 4096))
        self._client = client or _client_for(self.base_url)

    async def stream_chat(self, messages, *, temperature, max_tokens) -> AsyncIterator[str]:
        body = {
            "model": self.model,
            "messages": messages,
            "stream": True,
            "keep_alive": self.keep_alive,
            "options": {
                "temperature": temperature,
                "num_predict": max_tokens,
                "num_ctx": self.num_ctx,
            },
        }
        async with self._client.stream("POST", f"{self.base_url}/api/chat", json=body) as r:
            r.raise_for_status()
            async for line in r.aiter_lines():
                if not line.strip():
                    continue
                data = json.loads(line)
                if data.get("error"):
                    raise RuntimeError(data["error"])
                delta = (data.get("message") or {}).get("content") or ""
                if delta:
                    yield delta
                if data.get("done"):
                    break

    async def health(self) -> ProviderStatus:
        try:
            r = await self._client.get(f"{self.base_url}/api/tags", timeout=5)
            r.raise_for_status()
            names = [m.get("name", "") for m in r.json().get("models", [])]
            found = any(n == self.model or n.split(":")[0] == self.model for n in names)
            detail = "" if found else f"模型 {self.model} 未拉取，请运行: ollama pull {self.model}"
            return ProviderStatus("llm", self.backend, found, detail,
                                  {"model": self.model, "url": self.base_url, "installed": names[:20]})
        except Exception as e:  # noqa: BLE001
            return ProviderStatus("llm", self.backend, False,
                                  f"无法连接 Ollama ({self.base_url}): {e}", {"model": self.model})

    async def aclose(self) -> None:
        await self._client.aclose()


class OpenAICompatLLM(LLMProvider):
    """Any OpenAI-compatible /v1/chat/completions endpoint (SSE stream)."""

    backend = "openai"

    def __init__(self, cfg: dict, client: httpx.AsyncClient | None = None):
        base = cfg.get("base_url", "http://127.0.0.1:1234/v1").rstrip("/")
        self.base_url = base if base.endswith("/v1") else f"{base}/v1"
        self.model = cfg.get("model", "")
        self.api_key = cfg.get("api_key") or ""
        self._client = client or _client_for(self.base_url)

    def _headers(self) -> dict:
        return {"Authorization": f"Bearer {self.api_key}"} if self.api_key else {}

    async def stream_chat(self, messages, *, temperature, max_tokens) -> AsyncIterator[str]:
        body = {
            "model": self.model,
            "messages": messages,
            "stream": True,
            "temperature": temperature,
            "max_tokens": max_tokens,
        }
        async with self._client.stream(
            "POST", f"{self.base_url}/chat/completions", json=body, headers=self._headers()
        ) as r:
            r.raise_for_status()
            async for line in r.aiter_lines():
                line = line.strip()
                if not line.startswith("data:"):
                    continue
                payload = line[5:].strip()
                if payload == "[DONE]":
                    break
                data = json.loads(payload)
                choices = data.get("choices") or []
                if not choices:
                    continue
                delta = (choices[0].get("delta") or {}).get("content") or ""
                if delta:
                    yield delta

    async def health(self) -> ProviderStatus:
        try:
            r = await self._client.get(f"{self.base_url}/models", headers=self._headers(), timeout=5)
            r.raise_for_status()
            ids = [m.get("id", "") for m in (r.json().get("data") or [])]
            return ProviderStatus("llm", self.backend, True, "",
                                  {"model": self.model, "url": self.base_url, "installed": ids[:20]})
        except Exception as e:  # noqa: BLE001
            return ProviderStatus("llm", self.backend, False,
                                  f"无法连接 {self.base_url}: {e}", {"model": self.model})

    async def aclose(self) -> None:
        await self._client.aclose()


class LlamaCppServerLLM(OpenAICompatLLM):
    """llama.cpp ``llama-server`` (default http://127.0.0.1:8080).

    Uses its OpenAI-compatible /v1/chat/completions and its native /health
    endpoint, which reports "loading model" while weights are still loading.
    """

    backend = "llamacpp"

    def __init__(self, cfg: dict, client: httpx.AsyncClient | None = None):
        cfg = {"base_url": "http://127.0.0.1:8080", **cfg}
        super().__init__(cfg, client)
        self.root_url = self.base_url[: -len("/v1")]
        self.model = self.model or "llama.cpp"

    async def health(self) -> ProviderStatus:
        try:
            r = await self._client.get(f"{self.root_url}/health", headers=self._headers(), timeout=5)
            if r.status_code == 503:
                return ProviderStatus("llm", self.backend, False, "llama-server 正在加载模型…",
                                      {"model": self.model, "url": self.root_url, "mode": "server"})
            r.raise_for_status()
            return ProviderStatus("llm", self.backend, True, "",
                                  {"model": self.model, "url": self.root_url, "mode": "server"})
        except Exception as e:  # noqa: BLE001
            return ProviderStatus(
                "llm", self.backend, False,
                f"无法连接 llama-server ({self.root_url})，请先运行 scripts/start_llama_server_windows.bat: {e}",
                {"model": self.model, "mode": "server"},
            )


class LlamaCppPythonLLM(LLMProvider):
    """In-process llama.cpp through llama-cpp-python (loads a GGUF directly)."""

    backend = "llamacpp"

    def __init__(self, cfg: dict):
        from llama_cpp import Llama  # imported lazily: optional dependency

        from ..config import resolve_path

        path = resolve_path(cfg.get("model_path"))
        if path is None or not path.exists():
            raise FileNotFoundError(f"GGUF 模型不存在: {path}")
        self.model = path.name
        kwargs = {
            "model_path": str(path),
            "n_gpu_layers": int(cfg.get("n_gpu_layers", -1)),
            "n_ctx": int(cfg.get("n_ctx", 4096)),
            "verbose": False,
        }
        if cfg.get("chat_format"):
            kwargs["chat_format"] = cfg["chat_format"]
        self._llm = Llama(**kwargs)
        self._lock = threading.Lock()  # llama.cpp contexts are not re-entrant

    async def stream_chat(self, messages, *, temperature, max_tokens) -> AsyncIterator[str]:
        loop = asyncio.get_running_loop()
        queue: asyncio.Queue = asyncio.Queue()
        done = object()

        def work() -> None:
            try:
                with self._lock:
                    for chunk in self._llm.create_chat_completion(
                        messages=messages, temperature=temperature,
                        max_tokens=max_tokens, stream=True,
                    ):
                        delta = (chunk["choices"][0].get("delta") or {}).get("content") or ""
                        if delta:
                            loop.call_soon_threadsafe(queue.put_nowait, delta)
            except Exception as e:  # noqa: BLE001
                loop.call_soon_threadsafe(queue.put_nowait, e)
            finally:
                loop.call_soon_threadsafe(queue.put_nowait, done)

        threading.Thread(target=work, daemon=True).start()
        while True:
            item = await queue.get()
            if item is done:
                break
            if isinstance(item, Exception):
                raise item
            yield item

    async def health(self) -> ProviderStatus:
        return ProviderStatus("llm", self.backend, True, "",
                              {"model": self.model, "mode": "python"})


class MockLLM(LLMProvider):
    backend = "mock"
    model = "mock"

    async def stream_chat(self, messages, *, temperature, max_tokens) -> AsyncIterator[str]:
        last = next((m["content"] for m in reversed(messages) if m["role"] == "user"), "")
        for part in ("我听到了：", last[:40] or "你好", "。很高兴和你聊天！"):
            await asyncio.sleep(0)
            yield part


def build_llm(cfg: dict, backend: str | None = None) -> LLMProvider:
    backend = backend or cfg.get("backend", "ollama")
    section = cfg.get(backend, {}) or {}
    if backend == "ollama":
        return OllamaLLM(section)
    if backend == "llamacpp":
        if section.get("mode", "server") == "python":
            return LlamaCppPythonLLM(section)
        return LlamaCppServerLLM(section)
    if backend == "openai":
        return OpenAICompatLLM(section)
    if backend == "mock":
        return MockLLM()
    raise ValueError(f"unknown llm backend {backend!r}")
