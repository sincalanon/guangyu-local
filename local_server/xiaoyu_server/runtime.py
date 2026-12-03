"""Owns the loaded providers. Heavy models load once at startup."""

from __future__ import annotations

import asyncio
import logging
from typing import Any

from .providers.asr import build_asr
from .providers.avatar import StaticAvatar, build_avatar
from .providers.base import ASRProvider, AvatarProvider, LLMProvider, ProviderStatus, TTSProvider
from .providers.llm import build_llm
from .providers.tts import build_tts

log = logging.getLogger("xiaoyu.runtime")


class Runtime:
    def __init__(self, config: dict[str, Any], *, asr: ASRProvider | None = None,
                 tts: TTSProvider | None = None, avatar: AvatarProvider | None = None,
                 llms: dict[str, LLMProvider] | None = None):
        self.config = config
        self.asr = asr
        self.asr_error = ""
        self.tts = tts
        self.tts_note = ""
        self.avatar = avatar
        self._llms: dict[tuple[str, str], LLMProvider] = {}
        self.llm_errors: dict[str, str] = {}
        for backend, provider in (llms or {}).items():
            self._llms[(backend, "")] = provider
        self.gpu_lock = asyncio.Lock()  # TTS and MuseTalk share one 8 GB GPU

    def load(self) -> None:
        cfg = self.config
        if self.asr is None:
            try:
                self.asr = build_asr(cfg["asr"])
            except Exception as e:  # noqa: BLE001
                self.asr_error = str(e)
                log.warning("ASR unavailable: %s", e)
        if self.tts is None:
            self.tts, self.tts_note = build_tts(cfg["tts"])
            if self.tts_note:
                log.warning("TTS fallback in use (%s): %s", self.tts.backend, self.tts_note)
        if self.avatar is None:
            self.avatar = build_avatar(cfg["avatar"])
            log.info("avatar backend: %s", self.avatar.backend)
        try:
            self.llm()
        except Exception as e:  # noqa: BLE001
            log.warning("LLM %s unavailable: %s", cfg["llm"]["backend"], e)

    @property
    def default_backend(self) -> str:
        return self.config["llm"]["backend"]

    def llm(self, backend: str | None = None, model: str | None = None) -> LLMProvider:
        backend = backend or self.default_backend
        key = (backend, model or "")
        if key in self._llms:
            return self._llms[key]
        if (backend, "") in self._llms and not model:
            return self._llms[(backend, "")]
        section = dict(self.config["llm"].get(backend, {}) or {})
        if model:
            section["model"] = model
        cfg = {**self.config["llm"], backend: section}
        try:
            provider = build_llm(cfg, backend)
        except Exception as e:  # noqa: BLE001
            self.llm_errors[backend] = str(e)
            raise
        self._llms[key] = provider
        return provider

    async def health(self, backend: str | None = None) -> dict[str, Any]:
        backend = backend or self.default_backend
        try:
            llm_status = (await self.llm(backend).health()).to_json()
        except Exception as e:  # noqa: BLE001
            llm_status = ProviderStatus("llm", backend, False, str(e)).to_json()
        asr = (self.asr.status().to_json() if self.asr else
               ProviderStatus("asr", self.config["asr"]["backend"], False, self.asr_error).to_json())
        tts = self.tts.status().to_json() if self.tts else ProviderStatus("tts", "none", False).to_json()
        if self.tts_note:
            tts["detail"] = f"已使用备用 TTS（{self.tts_note}）"
        avatar = (self.avatar or StaticAvatar()).status().to_json()
        avatar["video"] = bool(self.avatar and self.avatar.renders_video)
        return {
            "llm": llm_status,
            "asr": asr,
            "tts": tts,
            "avatar": avatar,
            "llm_backends": {
                name: name in self.config["llm"] or name == "mock"
                for name in ("ollama", "llamacpp", "openai")
            },
        }

    async def aclose(self) -> None:
        for provider in self._llms.values():
            try:
                await provider.aclose()
            except Exception:  # noqa: BLE001
                pass
