"""One phone connection (/ws/session).

The app orchestrates the conversation through its own ASR / LLM / TTS / Avatar
interfaces; this session exposes each stage as a request on one socket:

  hello            -> ready                      (load character, prepare avatar)
  binary kind 1    -> vad / asr                  (mic PCM, server-side VAD + ASR)
  chat {id, messages}    -> llm_delta* llm_done  (streamed LLM reply)
  tts {id, text, avatar} -> binary audio clip, binary video frames*, tts_done
  cancel {id?}     -> cancels running chat/tts (barge-in)
  ping             -> pong
"""

from __future__ import annotations

import asyncio
import base64
import json
import logging
from typing import Any

import numpy as np
from fastapi import WebSocket, WebSocketDisconnect

from . import PROTOCOL_VERSION
from .audio import EnergyVAD, pcm16_to_float
from .protocol import KIND_AUDIO_CLIP, KIND_MIC_PCM, KIND_VIDEO_FRAME, pack, unpack
from .runtime import Runtime

log = logging.getLogger("xiaoyu.session")


class Session:
    def __init__(self, ws: WebSocket, runtime: Runtime):
        self.ws = ws
        self.rt = runtime
        cfg = runtime.config
        self.llm_cfg = cfg["llm"]
        self.vad = EnergyVAD(**cfg["asr"]["vad"])
        self.avatar_key = ""
        self.video = False
        self.llm_backend: str | None = None
        self.llm_model: str | None = None
        self.voice: str | None = None
        self.tasks: dict[str, asyncio.Task] = {}
        self.tts_queue: asyncio.Queue = asyncio.Queue()
        self.send_lock = asyncio.Lock()
        self.asr_busy = asyncio.Lock()
        self.closed = False
        self._utterance = 0

    async def send_json(self, payload: dict[str, Any]) -> None:
        if self.closed:
            return
        async with self.send_lock:
            await self.ws.send_json(payload)

    async def send_bytes(self, data: bytes) -> None:
        if self.closed:
            return
        async with self.send_lock:
            await self.ws.send_bytes(data)

    async def run(self) -> None:
        tts_worker = asyncio.create_task(self._tts_worker())
        try:
            while True:
                message = await self.ws.receive()
                if message.get("type") == "websocket.disconnect":
                    break
                if message.get("bytes") is not None:
                    await self._on_binary(message["bytes"])
                elif message.get("text") is not None:
                    try:
                        await self._on_json(json.loads(message["text"]))
                    except (ValueError, KeyError, TypeError) as e:
                        await self.send_json({"type": "error", "code": "protocol", "message": str(e)})
        except WebSocketDisconnect:
            pass
        finally:
            self.closed = True
            tts_worker.cancel()
            for task in self.tasks.values():
                task.cancel()

    # ---------------------------------------------------------------- control
    async def _on_json(self, msg: dict[str, Any]) -> None:
        kind = msg.get("type")
        if kind == "hello":
            await self._hello(msg)
        elif kind == "chat":
            rid = str(msg["id"])
            self.tasks[rid] = asyncio.create_task(self._chat(rid, msg["messages"]))
        elif kind == "tts":
            await self.tts_queue.put(msg)
        elif kind == "cancel":
            self._cancel(msg.get("id"))
        elif kind == "ping":
            await self.send_json({"type": "pong", "t": msg.get("t")})
        elif kind == "end":
            self._cancel(None)
            await self.ws.close()
        else:
            await self.send_json({"type": "error", "code": "protocol", "message": f"unknown type {kind}"})

    def _cancel(self, rid: str | None) -> None:
        for key, task in list(self.tasks.items()):
            if rid is None or key == rid or key.startswith(f"{rid}:"):
                task.cancel()
                self.tasks.pop(key, None)
        if rid is None:
            while not self.tts_queue.empty():
                self.tts_queue.get_nowait()

    async def _hello(self, msg: dict[str, Any]) -> None:
        character = msg.get("character") or {}
        self.avatar_key = str(character.get("id") or "default")
        self.voice = character.get("voice") or None
        self.llm_backend = msg.get("llm_backend") or None
        self.llm_model = msg.get("llm_model") or None
        backend = self.llm_backend or self.rt.default_backend
        llm_ready, llm_detail = True, ""
        try:
            llm = self.rt.llm(backend, self.llm_model)
            status = await llm.health()
            llm_ready, llm_detail = status.ready, status.detail
            model = status.extra.get("model", "")
        except Exception as e:  # noqa: BLE001
            llm_ready, llm_detail, model = False, str(e), ""
        image = msg.get("image_b64")
        avatar = self.rt.avatar
        mode, reason = "static", getattr(avatar, "reason", "")
        if msg.get("want_video", True) and avatar is not None and avatar.renders_video:
            try:
                data = base64.b64decode(image) if image else None
                async with self.rt.gpu_lock:
                    ok = await asyncio.to_thread(avatar.prepare, self.avatar_key, data)
                if ok:
                    mode = avatar.backend
                else:
                    reason = "角色照片中未检测到人脸或未提供照片，使用静态形象"
            except Exception as e:  # noqa: BLE001
                reason = f"形象准备失败，使用静态形象: {e}"
        self.video = mode != "static"
        await self.send_json({
            "type": "ready",
            "protocol": PROTOCOL_VERSION,
            "avatar": mode,
            "avatar_reason": reason,
            "fps": getattr(avatar, "fps", 0) if self.video else 0,
            "asr": bool(self.rt.asr),
            "tts": self.rt.tts.backend if self.rt.tts else None,
            "llm": {"backend": backend, "model": model, "ready": llm_ready, "detail": llm_detail},
        })

    # -------------------------------------------------------------------- ASR
    async def _on_binary(self, data: bytes) -> None:
        kind, _header, payload = unpack(data)
        if kind != KIND_MIC_PCM or not payload:
            return
        was_speaking = self.vad.speaking
        utterance = self.vad.push(pcm16_to_float(payload))
        if self.vad.speaking and not was_speaking:
            await self.send_json({"type": "vad", "speaking": True})
        if utterance is not None:
            await self.send_json({"type": "vad", "speaking": False})
            self._utterance += 1
            asyncio.create_task(self._transcribe(f"u{self._utterance}", utterance))

    async def _transcribe(self, uid: str, audio: np.ndarray) -> None:
        if self.rt.asr is None:
            await self.send_json({"type": "error", "code": "asrUnavailable", "message": self.rt.asr_error})
            return
        try:
            async with self.asr_busy:
                text = await asyncio.to_thread(self.rt.asr.transcribe, audio, 16000)
        except Exception as e:  # noqa: BLE001
            log.exception("asr failed")
            await self.send_json({"type": "error", "code": "asrFailed", "message": str(e)})
            return
        if text:
            await self.send_json({"type": "asr", "id": uid, "text": text, "final": True})

    # -------------------------------------------------------------------- LLM
    async def _chat(self, rid: str, messages: list[dict[str, str]]) -> None:
        cfg = self.llm_cfg
        suffix = cfg.get("system_prompt_suffix") or ""
        msgs = [dict(m) for m in messages if m.get("role") in ("system", "user", "assistant")]
        if suffix:
            if msgs and msgs[0]["role"] == "system":
                msgs[0]["content"] = f"{msgs[0]['content']}\n\n{suffix}"
            else:
                msgs.insert(0, {"role": "system", "content": suffix})
        keep = int(cfg.get("history_turns", 12)) * 2
        if len(msgs) > keep + 1:
            msgs = msgs[:1] + msgs[-keep:] if msgs[0]["role"] == "system" else msgs[-keep:]
        try:
            llm = self.rt.llm(self.llm_backend, self.llm_model)
            async for delta in llm.stream_chat(msgs, temperature=float(cfg.get("temperature", 0.7)),
                                               max_tokens=int(cfg.get("max_tokens", 512))):
                await self.send_json({"type": "llm_delta", "id": rid, "delta": delta})
            await self.send_json({"type": "llm_done", "id": rid})
        except asyncio.CancelledError:
            await self.send_json({"type": "llm_done", "id": rid, "cancelled": True})
        except Exception as e:  # noqa: BLE001
            log.exception("llm failed")
            await self.send_json({"type": "error", "id": rid, "code": "llmFailed", "message": str(e)})
        finally:
            self.tasks.pop(rid, None)

    # -------------------------------------------------------------- TTS/Avatar
    async def _tts_worker(self) -> None:
        while True:
            msg = await self.tts_queue.get()
            rid = str(msg.get("id"))
            task = asyncio.create_task(self._speak(rid, str(msg.get("text", "")),
                                                   bool(msg.get("avatar", True))))
            self.tasks[f"{rid}:tts"] = task
            try:
                await task
            except asyncio.CancelledError:
                if self.closed:
                    return
            finally:
                self.tasks.pop(f"{rid}:tts", None)

    async def _speak(self, rid: str, text: str, want_avatar: bool) -> None:
        if not text.strip() or self.rt.tts is None:
            await self.send_json({"type": "tts_done", "id": rid, "frames": 0})
            return
        frames = 0
        try:
            async with self.rt.gpu_lock:
                clip = await self.rt.tts.synthesize(text, self.voice)
            video = self.video and want_avatar and self.rt.avatar is not None
            await self.send_bytes(pack(KIND_AUDIO_CLIP, {
                "id": rid, "format": clip.format, "sample_rate": clip.sample_rate,
                "duration": round(clip.duration_s, 3), "frames_pending": video,
                "fps": self.rt.avatar.fps if video else 0,
            }, clip.data))
            if video:
                frames = await self._render(rid, clip)
        except asyncio.CancelledError:
            raise
        except Exception as e:  # noqa: BLE001
            log.exception("tts failed")
            await self.send_json({"type": "error", "id": rid, "code": "ttsFailed", "message": str(e)})
        await self.send_json({"type": "tts_done", "id": rid, "frames": frames})

    async def _render(self, rid: str, clip) -> int:
        avatar = self.rt.avatar
        loop = asyncio.get_running_loop()
        queue: asyncio.Queue = asyncio.Queue()
        end = object()

        def work() -> None:
            try:
                for jpeg in avatar.render(self.avatar_key, clip):
                    loop.call_soon_threadsafe(queue.put_nowait, jpeg)
            except Exception as e:  # noqa: BLE001
                loop.call_soon_threadsafe(queue.put_nowait, e)
            finally:
                loop.call_soon_threadsafe(queue.put_nowait, end)

        count = 0
        async with self.rt.gpu_lock:
            fut = loop.run_in_executor(None, work)
            while True:
                item = await queue.get()
                if item is end:
                    break
                if isinstance(item, Exception):
                    log.warning("avatar render failed: %s", item)
                    break
                await self.send_bytes(pack(KIND_VIDEO_FRAME, {"id": rid, "index": count}, item))
                count += 1
            await fut
        cfg = self.rt.config["avatar"]
        factor = getattr(avatar, "last_realtime_factor", None)
        if (cfg.get("auto_fallback", True) and factor is not None
                and factor < float(cfg.get("min_realtime_factor", 0.9))):
            self.video = False
            await self.send_json({
                "type": "avatar_mode", "mode": "static",
                "reason": f"GPU 生成速度 {factor:.2f}x 低于实时，已切换为静态形象",
            })
        return count
