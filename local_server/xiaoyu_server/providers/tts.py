"""TTS backends: CosyVoice2 (local GPU), edge-tts (lightweight online fallback), mock."""

from __future__ import annotations

import asyncio
import shutil
import subprocess
import sys
import threading

import numpy as np

from ..audio import float_to_wav, resample
from ..config import resolve_path
from .base import AudioClip, ProviderStatus, TTSProvider


def decode_with_ffmpeg(data: bytes, sample_rate: int = 16000) -> np.ndarray | None:
    """Decodes compressed audio to float32 mono with ffmpeg when it is installed."""
    exe = shutil.which("ffmpeg")
    if exe is None:
        return None
    proc = subprocess.run(
        [exe, "-v", "quiet", "-i", "pipe:0", "-f", "s16le", "-ac", "1", "-ar", str(sample_rate), "pipe:1"],
        input=data, capture_output=True, check=False,
    )
    if proc.returncode != 0:
        return None
    return np.frombuffer(proc.stdout, dtype="<i2").astype(np.float32) / 32768.0


class CosyVoiceTTS(TTSProvider):
    backend = "cosyvoice"

    def __init__(self, cfg: dict):
        repo = resolve_path(cfg.get("repo_dir", "third_party/CosyVoice"))
        if repo is None or not repo.exists():
            raise FileNotFoundError(f"CosyVoice 仓库不存在: {repo}")
        for extra in (repo, repo / "third_party" / "Matcha-TTS"):
            if str(extra) not in sys.path:
                sys.path.append(str(extra))
        from cosyvoice.cli.cosyvoice import CosyVoice2  # type: ignore
        from cosyvoice.utils.file_utils import load_wav  # type: ignore

        model_dir = resolve_path(cfg.get("model_dir"))
        self._model = CosyVoice2(str(model_dir), load_jit=False, load_trt=False,
                                 fp16=bool(cfg.get("fp16", True)))
        self.sample_rate = int(self._model.sample_rate)
        self._load_wav = load_wav
        self._default = (cfg.get("prompt_wav"), cfg.get("prompt_text", ""))
        self._voices = cfg.get("voices") or {}
        self._prompts: dict[str, tuple] = {}
        self._lock = threading.Lock()

    def _prompt(self, voice: str | None):
        spec = self._voices.get(voice or "") or {}
        wav = spec.get("prompt_wav") or self._default[0]
        text = spec.get("prompt_text") or self._default[1]
        key = f"{wav}|{text}"
        if key not in self._prompts:
            self._prompts[key] = (self._load_wav(str(resolve_path(wav)), 16000), text)
        return self._prompts[key]

    def _run(self, text: str, voice: str | None) -> np.ndarray:
        speech, prompt_text = self._prompt(voice)
        parts = []
        with self._lock:
            for out in self._model.inference_zero_shot(text, prompt_text, speech, stream=False):
                parts.append(out["tts_speech"].squeeze(0).cpu().numpy())
        return np.concatenate(parts) if parts else np.zeros(0, dtype=np.float32)

    async def synthesize(self, text: str, voice: str | None = None) -> AudioClip:
        pcm = await asyncio.to_thread(self._run, text, voice)
        return AudioClip(float_to_wav(pcm, self.sample_rate), "wav", self.sample_rate,
                         pcm.size / self.sample_rate, resample(pcm, self.sample_rate, 16000))


class EdgeTTS(TTSProvider):
    """Microsoft Edge online voices via edge-tts. Needs internet, no GPU."""

    backend = "edge"

    def __init__(self, cfg: dict):
        import edge_tts  # optional dependency

        self._edge = edge_tts
        self.voice = cfg.get("voice", "zh-CN-XiaoxiaoNeural")
        self.rate = cfg.get("rate", "+0%")

    async def synthesize(self, text: str, voice: str | None = None) -> AudioClip:
        voice_name = voice if voice and "Neural" in voice else self.voice
        audio = bytearray()
        async for chunk in self._edge.Communicate(text, voice_name, rate=self.rate).stream():
            if chunk["type"] == "audio":
                audio.extend(chunk["data"])
        data = bytes(audio)
        pcm = await asyncio.to_thread(decode_with_ffmpeg, data)
        # edge-tts default output is 24 kHz / 48 kbit/s mono MP3 (6000 bytes per second).
        duration = pcm.size / 16000 if pcm is not None else len(data) / 6000
        return AudioClip(data, "mp3", 24000, duration, pcm)


class MockTTS(TTSProvider):
    """Generates a short tone per character; lets the pipeline run without models."""

    backend = "mock"

    async def synthesize(self, text: str, voice: str | None = None) -> AudioClip:
        sr = 16000
        seconds = min(0.12 * max(len(text), 1), 6.0)
        t = np.arange(int(sr * seconds), dtype=np.float32) / sr
        pcm = (0.15 * np.sin(2 * np.pi * 220 * t)).astype(np.float32)
        return AudioClip(float_to_wav(pcm, sr), "wav", sr, seconds, pcm)


def build_tts(cfg: dict) -> tuple[TTSProvider, str]:
    """Returns the configured backend, falling back when it cannot load."""
    errors = []
    for backend in dict.fromkeys([cfg.get("backend", "cosyvoice"), cfg.get("fallback") or "mock", "mock"]):
        try:
            if backend == "cosyvoice":
                return CosyVoiceTTS(cfg.get("cosyvoice", {})), "; ".join(errors)
            if backend == "edge":
                return EdgeTTS(cfg.get("edge", {})), "; ".join(errors)
            if backend == "mock":
                return MockTTS(), "; ".join(errors)
        except Exception as e:  # noqa: BLE001
            errors.append(f"{backend}: {e}")
    raise RuntimeError("no tts backend available")


__all__ = ["build_tts", "CosyVoiceTTS", "EdgeTTS", "MockTTS", "ProviderStatus"]
