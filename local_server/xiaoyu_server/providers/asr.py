"""ASR backends: faster-whisper, FunASR SenseVoice, mock."""

from __future__ import annotations

import numpy as np

from ..config import resolve_path
from .base import ASRProvider, ProviderStatus


def _model_ref(value: str) -> str:
    path = resolve_path(value)
    return str(path) if path is not None and path.exists() else value


class FasterWhisperASR(ASRProvider):
    backend = "faster_whisper"

    def __init__(self, cfg: dict, language: str | None):
        from faster_whisper import WhisperModel  # optional dependency

        self.model_name = cfg.get("model", "small")
        self.language = language or None
        self.beam_size = int(cfg.get("beam_size", 1))
        device = cfg.get("device", "cuda")
        compute = cfg.get("compute_type", "int8_float16" if device == "cuda" else "int8")
        self._model = WhisperModel(_model_ref(self.model_name), device=device, compute_type=compute)
        self.device = device

    def transcribe(self, audio: np.ndarray, sample_rate: int = 16000) -> str:
        segments, _ = self._model.transcribe(
            audio.astype(np.float32), language=self.language, beam_size=self.beam_size,
            vad_filter=False, condition_on_previous_text=False,
        )
        return "".join(s.text for s in segments).strip()

    def status(self) -> ProviderStatus:
        return ProviderStatus("asr", self.backend, True, "",
                              {"model": self.model_name, "device": self.device})


class SenseVoiceASR(ASRProvider):
    backend = "sensevoice"

    def __init__(self, cfg: dict, language: str | None):
        from funasr import AutoModel  # optional dependency
        from funasr.utils.postprocess_utils import rich_transcription_postprocess

        self.model_name = cfg.get("model", "iic/SenseVoiceSmall")
        self.language = language or "auto"
        self._post = rich_transcription_postprocess
        self._model = AutoModel(model=_model_ref(self.model_name), device=cfg.get("device", "cuda:0"),
                                disable_update=True)

    def transcribe(self, audio: np.ndarray, sample_rate: int = 16000) -> str:
        res = self._model.generate(input=audio.astype(np.float32), cache={},
                                   language=self.language, use_itn=True)
        if not res:
            return ""
        return self._post(res[0].get("text", "")).strip()

    def status(self) -> ProviderStatus:
        return ProviderStatus("asr", self.backend, True, "", {"model": self.model_name})


class MockASR(ASRProvider):
    backend = "mock"

    def transcribe(self, audio: np.ndarray, sample_rate: int = 16000) -> str:
        return f"（测试语音 {audio.size / sample_rate:.1f} 秒）"


def build_asr(cfg: dict) -> ASRProvider:
    backend = cfg.get("backend", "faster_whisper")
    language = cfg.get("language")
    if backend == "faster_whisper":
        return FasterWhisperASR(cfg.get("faster_whisper", {}), language)
    if backend == "sensevoice":
        return SenseVoiceASR(cfg.get("sensevoice", {}), language)
    if backend == "mock":
        return MockASR()
    raise ValueError(f"unknown asr backend {backend!r}")
