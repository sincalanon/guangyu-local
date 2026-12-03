"""Provider interfaces. Each pipeline stage is replaceable independently.

ASR  : 16 kHz mono float32 audio  -> text
LLM  : chat messages              -> streamed text deltas
TTS  : text                       -> audio clip (wav/mp3 bytes)
Avatar: audio clip + photo        -> JPEG frames (lip-sync) or nothing (static)
"""

from __future__ import annotations

import abc
from dataclasses import dataclass, field
from typing import AsyncIterator, Iterator

import numpy as np


@dataclass
class ProviderStatus:
    name: str
    backend: str
    ready: bool
    detail: str = ""
    extra: dict = field(default_factory=dict)

    def to_json(self) -> dict:
        return {
            "name": self.name,
            "backend": self.backend,
            "ready": self.ready,
            "detail": self.detail,
            **self.extra,
        }


@dataclass
class AudioClip:
    data: bytes
    format: str  # "wav" or "mp3"
    sample_rate: int
    duration_s: float
    pcm: np.ndarray | None = None  # float32 mono, used by the avatar stage


class ASRProvider(abc.ABC):
    backend = "asr"

    @abc.abstractmethod
    def transcribe(self, audio: np.ndarray, sample_rate: int = 16000) -> str:
        """Blocking transcription; called from a worker thread."""

    def status(self) -> ProviderStatus:
        return ProviderStatus("asr", self.backend, True)


class LLMProvider(abc.ABC):
    backend = "llm"
    model = ""

    @abc.abstractmethod
    def stream_chat(
        self, messages: list[dict], *, temperature: float, max_tokens: int
    ) -> AsyncIterator[str]:
        """Yields text deltas."""

    async def health(self) -> ProviderStatus:
        return ProviderStatus("llm", self.backend, True, extra={"model": self.model})

    async def aclose(self) -> None:  # pragma: no cover - optional
        return None


class TTSProvider(abc.ABC):
    backend = "tts"

    @abc.abstractmethod
    async def synthesize(self, text: str, voice: str | None = None) -> AudioClip:
        """Returns a complete clip for one sentence."""

    def status(self) -> ProviderStatus:
        return ProviderStatus("tts", self.backend, True)


class AvatarProvider(abc.ABC):
    backend = "static"
    fps = 0

    @property
    def renders_video(self) -> bool:
        return False

    def prepare(self, avatar_key: str, image_bytes: bytes | None) -> bool:
        """Prepares per-character material. Returns True when video is available."""
        return False

    def render(self, avatar_key: str, clip: AudioClip) -> Iterator[bytes]:
        """Yields JPEG frames for the clip at ``fps``."""
        return iter(())

    def status(self) -> ProviderStatus:
        return ProviderStatus("avatar", self.backend, True)
