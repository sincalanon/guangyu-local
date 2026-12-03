"""Small audio helpers with no heavy dependencies (numpy + stdlib wave)."""

from __future__ import annotations

import io
import wave

import numpy as np


def pcm16_to_float(data: bytes) -> np.ndarray:
    return np.frombuffer(data, dtype="<i2").astype(np.float32) / 32768.0


def float_to_wav(samples: np.ndarray, sample_rate: int) -> bytes:
    samples = np.clip(np.asarray(samples, dtype=np.float32).reshape(-1), -1.0, 1.0)
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(sample_rate)
        w.writeframes((samples * 32767.0).astype("<i2").tobytes())
    return buf.getvalue()


def wav_to_float(data: bytes) -> tuple[np.ndarray, int]:
    with wave.open(io.BytesIO(data), "rb") as w:
        rate, width, channels = w.getframerate(), w.getsampwidth(), w.getnchannels()
        raw = w.readframes(w.getnframes())
    if width != 2:
        raise ValueError("only 16-bit wav is supported")
    pcm = np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0
    if channels > 1:
        pcm = pcm.reshape(-1, channels).mean(axis=1)
    return pcm, rate


def resample(samples: np.ndarray, src: int, dst: int) -> np.ndarray:
    if src == dst or samples.size == 0:
        return samples
    n = int(round(samples.size * dst / src))
    x_old = np.linspace(0.0, 1.0, samples.size, endpoint=False)
    x_new = np.linspace(0.0, 1.0, n, endpoint=False)
    return np.interp(x_new, x_old, samples).astype(np.float32)


class EnergyVAD:
    """Utterance segmentation by RMS energy.

    Feed 16 kHz float32 chunks; ``push`` returns a finished utterance (or None).
    ``speaking`` flips True as soon as speech starts, used for barge-in.
    """

    def __init__(self, sample_rate=16000, energy_threshold=0.012, silence_ms=700,
                 min_speech_ms=300, max_utterance_s=20):
        self.sr = sample_rate
        self.threshold = float(energy_threshold)
        self.silence = int(sample_rate * silence_ms / 1000)
        self.min_speech = int(sample_rate * min_speech_ms / 1000)
        self.max_len = int(sample_rate * max_utterance_s)
        self.reset()

    def reset(self) -> None:
        self._buf: list[np.ndarray] = []
        self._voiced = 0
        self._quiet = 0
        self._length = 0
        self.speaking = False

    def push(self, chunk: np.ndarray) -> np.ndarray | None:
        if chunk.size == 0:
            return None
        rms = float(np.sqrt(np.mean(chunk * chunk)))
        loud = rms >= self.threshold
        if not self.speaking:
            if loud:
                self.speaking = True
                self._buf = [chunk]
                self._length = chunk.size
                self._voiced = chunk.size
                self._quiet = 0
            return None
        self._buf.append(chunk)
        self._length += chunk.size
        if loud:
            self._voiced += chunk.size
            self._quiet = 0
        else:
            self._quiet += chunk.size
        if self._quiet >= self.silence or self._length >= self.max_len:
            audio = np.concatenate(self._buf)
            enough = self._voiced >= self.min_speech
            self.reset()
            return audio if enough else None
        return None
