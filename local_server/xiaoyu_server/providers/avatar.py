"""Talking-avatar backends.

* ``StaticAvatar``: no video; the app shows the character photo with an idle /
  speaking animation. Always available, used as the fallback.
* ``MuseTalkAvatar``: real-time lip-sync from a single photo using MuseTalk 1.5.
  The adapter follows ``scripts/realtime_inference.py`` of TMElyralab/MuseTalk:
  per-character material (face box, latents, blend mask) is prepared once, then
  each TTS clip only runs whisper features + UNet + VAE decode.
"""

from __future__ import annotations

import hashlib
import os
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Iterator

import numpy as np

from ..audio import float_to_wav
from ..config import resolve_path
from .base import AudioClip, AvatarProvider, ProviderStatus


class StaticAvatar(AvatarProvider):
    backend = "static"

    def __init__(self, reason: str = ""):
        self.reason = reason

    def status(self) -> ProviderStatus:
        return ProviderStatus("avatar", self.backend, True, self.reason)


class MuseTalkAvatar(AvatarProvider):
    backend = "musetalk"

    def __init__(self, cfg: dict):
        repo = resolve_path(cfg.get("repo_dir", "third_party/MuseTalk"))
        if repo is None or not repo.exists():
            raise FileNotFoundError(f"MuseTalk 仓库不存在: {repo}")
        if str(repo) not in sys.path:
            sys.path.insert(0, str(repo))
        import torch  # noqa: F401
        from transformers import WhisperModel
        from musetalk.utils.audio_processor import AudioProcessor  # type: ignore
        from musetalk.utils.blending import get_image_blending, get_image_prepare_material  # type: ignore
        from musetalk.utils.face_parsing import FaceParsing  # type: ignore
        from musetalk.utils.preprocessing import get_landmark_and_bbox  # type: ignore
        from musetalk.utils.utils import datagen, load_all_model  # type: ignore

        if not torch.cuda.is_available():
            raise RuntimeError("未检测到 CUDA GPU，MuseTalk 不可用")
        self._torch = torch
        self._cv2 = __import__("cv2")
        self._datagen = datagen
        self._blend = get_image_blending
        self._prepare_material = get_image_prepare_material
        self._landmarks = get_landmark_and_bbox
        self.version = cfg.get("version", "v15")
        self.fps = int(cfg.get("fps", 20))
        self.batch_size = int(cfg.get("batch_size", 8))
        self.max_side = int(cfg.get("resolution", 512))
        self.quality = int(cfg.get("jpeg_quality", 75))
        self.extra_margin = int(cfg.get("extra_margin", 10))
        self.cache_dir = resolve_path(cfg.get("cache_dir", "cache/avatars"))
        self.device = torch.device("cuda:0")
        cwd = os.getcwd()
        os.chdir(repo)  # MuseTalk resolves some weights (dwpose, face-parse) relative to its repo
        try:
            vae, unet, pe = load_all_model(
                unet_model_path=str(resolve_path(cfg.get("unet_model_path"))),
                vae_type=cfg.get("vae_type", "sd-vae"),
                unet_config=str(resolve_path(cfg.get("unet_config"))),
                device=self.device,
            )
            self._fp = FaceParsing() if self.version != "v15" else FaceParsing(
                left_cheek_width=90, right_cheek_width=90)
        finally:
            os.chdir(cwd)
        self._pe = pe.half().to(self.device)
        vae.vae = vae.vae.half().to(self.device)
        unet.model = unet.model.half().to(self.device)
        self._vae, self._unet = vae, unet
        self._timesteps = torch.tensor([0], device=self.device)
        whisper_dir = str(resolve_path(cfg.get("whisper_dir")))
        self._audio = AudioProcessor(feature_extractor_path=whisper_dir)
        self._whisper = WhisperModel.from_pretrained(whisper_dir).to(
            device=self.device, dtype=unet.model.dtype).eval()
        self._whisper.requires_grad_(False)
        self._materials: dict[str, dict] = {}
        self._lock = threading.Lock()
        self.last_realtime_factor: float | None = None

    @property
    def renders_video(self) -> bool:
        return True

    def prepare(self, avatar_key: str, image_bytes: bytes | None) -> bool:
        if not image_bytes:
            return False
        key = hashlib.sha1(image_bytes).hexdigest()[:16]
        if key in self._materials:
            self._materials[avatar_key] = self._materials[key]
            return True
        cv2 = self._cv2
        frame = cv2.imdecode(np.frombuffer(image_bytes, np.uint8), cv2.IMREAD_COLOR)
        if frame is None:
            return False
        scale = min(1.0, 720 / max(frame.shape[:2]))
        if scale < 1.0:
            frame = cv2.resize(frame, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA)
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        img_path = self.cache_dir / f"{key}.png"
        cv2.imwrite(str(img_path), frame)
        with self._lock, self._torch.no_grad():
            coords, frames = self._landmarks([str(img_path)], 0)
            x1, y1, x2, y2 = coords[0]
            if (x1, y1, x2, y2) == (0.0, 0.0, 0.0, 0.0):
                return False  # no face found
            if self.version == "v15":
                y2 = min(y2 + self.extra_margin, frames[0].shape[0])
            crop = cv2.resize(frames[0][y1:y2, x1:x2], (256, 256), interpolation=cv2.INTER_LANCZOS4)
            latent = self._vae.get_latents_for_unet(crop)
            mode = "jaw" if self.version == "v15" else "raw"
            mask, crop_box = self._prepare_material(frames[0], [x1, y1, x2, y2], fp=self._fp, mode=mode)
        material = {"frame": frames[0], "bbox": (x1, y1, x2, y2), "latent": latent,
                    "mask": mask, "crop_box": crop_box}
        self._materials[key] = self._materials[avatar_key] = material
        return True

    def _encode(self, frame: np.ndarray) -> bytes:
        cv2 = self._cv2
        h, w = frame.shape[:2]
        scale = min(1.0, self.max_side / max(h, w))
        if scale < 1.0:
            frame = cv2.resize(frame, (int(w * scale), int(h * scale)), interpolation=cv2.INTER_AREA)
        ok, buf = cv2.imencode(".jpg", frame, [int(cv2.IMWRITE_JPEG_QUALITY), self.quality])
        return buf.tobytes() if ok else b""

    def render(self, avatar_key: str, clip: AudioClip) -> Iterator[bytes]:
        material = self._materials.get(avatar_key)
        if material is None or clip.pcm is None or clip.pcm.size == 0:
            return
        torch, cv2 = self._torch, self._cv2
        with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as f:
            f.write(float_to_wav(clip.pcm, 16000))
            wav_path = f.name
        started = time.perf_counter()
        frames = 0
        try:
            with self._lock, torch.no_grad():
                dtype = self._unet.model.dtype
                features, length = self._audio.get_audio_feature(wav_path, weight_dtype=dtype)
                chunks = self._audio.get_whisper_chunk(
                    features, self.device, dtype, self._whisper, length, fps=self.fps,
                    audio_padding_length_left=2, audio_padding_length_right=2)
                x1, y1, x2, y2 = material["bbox"]
                for whisper_batch, latent_batch in self._datagen(chunks, [material["latent"]], self.batch_size):
                    audio_feat = self._pe(whisper_batch.to(self.device))
                    latent_batch = latent_batch.to(device=self.device, dtype=dtype)
                    pred = self._unet.model(latent_batch, self._timesteps,
                                            encoder_hidden_states=audio_feat).sample
                    recon = self._vae.decode_latents(pred.to(device=self.device, dtype=self._vae.vae.dtype))
                    for face in recon:
                        face = cv2.resize(face.astype(np.uint8), (x2 - x1, y2 - y1))
                        combined = self._blend(material["frame"].copy(), face, material["bbox"],
                                               material["mask"], material["crop_box"])
                        frames += 1
                        yield self._encode(combined)
        finally:
            elapsed = time.perf_counter() - started
            if frames:
                self.last_realtime_factor = (frames / self.fps) / max(elapsed, 1e-6)
            Path(wav_path).unlink(missing_ok=True)

    def status(self) -> ProviderStatus:
        extra = {"fps": self.fps}
        if self.last_realtime_factor is not None:
            extra["realtime_factor"] = round(self.last_realtime_factor, 2)
        return ProviderStatus("avatar", self.backend, True, "", extra)


def build_avatar(cfg: dict) -> AvatarProvider:
    if cfg.get("backend") == "musetalk":
        try:
            return MuseTalkAvatar(cfg.get("musetalk", {}))
        except Exception as e:  # noqa: BLE001
            return StaticAvatar(f"MuseTalk 未启用，已降级为静态形象: {e}")
    return StaticAvatar()
