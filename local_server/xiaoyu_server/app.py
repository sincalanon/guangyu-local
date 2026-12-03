"""FastAPI application: HTTP health/test endpoints + the phone WebSocket."""

from __future__ import annotations

import json
import logging
import secrets
import socket
import time
from contextlib import asynccontextmanager
from typing import Any

from fastapi import FastAPI, HTTPException, Query, Request, WebSocket
from fastapi.responses import JSONResponse, Response, StreamingResponse

from . import PROTOCOL_VERSION, __version__
from .config import load_config
from .runtime import Runtime
from .session import Session

log = logging.getLogger("xiaoyu.app")


def lan_addresses() -> list[str]:
    found: set[str] = set()
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("10.255.255.255", 1))  # no packet is sent; picks the LAN interface
            found.add(s.getsockname()[0])
    except OSError:
        pass
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            found.add(info[4][0])
    except OSError:
        pass
    return sorted(a for a in found if not a.startswith("127."))


def create_app(config: dict[str, Any] | None = None, runtime: Runtime | None = None,
               load_models: bool = True) -> FastAPI:
    config = config or load_config()
    rt = runtime or Runtime(config)
    token = str(config["server"].get("token") or "")

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        if load_models:
            rt.load()
        port = config["server"].get("port", 8765)
        for addr in lan_addresses():
            log.info("手机端服务器地址: http://%s:%s", addr, port)
        yield
        await rt.aclose()

    app = FastAPI(title="Xiaoyu local model server", version=__version__, lifespan=lifespan)
    app.state.runtime = rt

    def authorized(supplied: str | None) -> bool:
        return not token or (supplied is not None and secrets.compare_digest(supplied, token))

    def check(request: Request) -> None:
        supplied = request.headers.get("x-xiaoyu-token") or request.query_params.get("token")
        auth = request.headers.get("authorization", "")
        if auth.lower().startswith("bearer "):
            supplied = supplied or auth[7:]
        if not authorized(supplied):
            raise HTTPException(status_code=401, detail="invalid token")

    @app.get("/health")
    async def health(request: Request, backend: str | None = Query(default=None)):
        """"测试连接" endpoint used by the app. ``backend`` probes ollama/llamacpp/openai."""
        check(request)
        started = time.perf_counter()
        status = await rt.health(backend)
        return {
            "ok": status["llm"]["ready"],
            "name": "guangyu-local-server",
            "version": __version__,
            "protocol": PROTOCOL_VERSION,
            "latency_ms": round((time.perf_counter() - started) * 1000),
            "lan": lan_addresses(),
            **status,
        }

    @app.post("/v1/chat/completions")
    async def chat_completions(request: Request):
        """OpenAI-compatible proxy to the configured LLM backend (text chat, other clients)."""
        check(request)
        body = await request.json()
        backend = request.headers.get("x-llm-backend") or None
        llm = rt.llm(backend)
        cfg = config["llm"]
        kwargs = {
            "temperature": float(body.get("temperature", cfg.get("temperature", 0.7))),
            "max_tokens": int(body.get("max_tokens", cfg.get("max_tokens", 512))),
        }
        messages = body.get("messages") or []
        created = int(time.time())
        if body.get("stream"):
            async def events():
                async for delta in llm.stream_chat(messages, **kwargs):
                    chunk = {"object": "chat.completion.chunk", "created": created, "model": llm.model,
                             "choices": [{"index": 0, "delta": {"content": delta}, "finish_reason": None}]}
                    yield f"data: {json.dumps(chunk, ensure_ascii=False)}\n\n"
                yield "data: [DONE]\n\n"

            return StreamingResponse(events(), media_type="text/event-stream")
        text = "".join([d async for d in llm.stream_chat(messages, **kwargs)])
        return {"object": "chat.completion", "created": created, "model": llm.model,
                "choices": [{"index": 0, "finish_reason": "stop",
                             "message": {"role": "assistant", "content": text}}]}

    @app.get("/v1/models")
    async def models(request: Request):
        check(request)
        llm = rt.llm()
        return {"object": "list", "data": [{"id": llm.model, "object": "model", "owned_by": llm.backend}]}

    @app.post("/v1/tts")
    async def tts(request: Request):
        """Synthesizes one sentence; handy for checking TTS from a browser or curl."""
        check(request)
        body = await request.json()
        if rt.tts is None:
            return JSONResponse({"error": "tts unavailable"}, status_code=503)
        clip = await rt.tts.synthesize(str(body.get("text", "你好")), body.get("voice"))
        return Response(clip.data, media_type="audio/wav" if clip.format == "wav" else "audio/mpeg")

    @app.websocket("/ws/session")
    async def session(ws: WebSocket):
        supplied = ws.headers.get("x-xiaoyu-token") or ws.query_params.get("token")
        if not authorized(supplied):
            await ws.close(code=4401)
            return
        await ws.accept()
        await Session(ws, rt).run()

    return app
