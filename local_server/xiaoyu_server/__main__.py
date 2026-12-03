"""Entry point: ``python -m xiaoyu_server [--config config.yaml] [--mock]``."""

from __future__ import annotations

import argparse
import logging

import uvicorn

from .app import create_app
from .config import load_config


def main() -> None:
    parser = argparse.ArgumentParser(description="小遇本地模型服务")
    parser.add_argument("--config", help="config.yaml path (default: local_server/config.yaml)")
    parser.add_argument("--host")
    parser.add_argument("--port", type=int)
    parser.add_argument("--mock", action="store_true",
                        help="use mock ASR/LLM/TTS and static avatar (no GPU / models; for testing the app)")
    args = parser.parse_args()
    config = load_config(args.config)
    if args.mock:
        config["llm"]["backend"] = "mock"
        config["asr"]["backend"] = "mock"
        config["tts"]["backend"] = config["tts"]["fallback"] = "mock"
        config["avatar"]["backend"] = "static"
    server = config["server"]
    logging.basicConfig(level=server.get("log_level", "info").upper(),
                        format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    logging.getLogger("xiaoyu").info("config: %s", config.get("_source"))
    uvicorn.run(create_app(config), host=args.host or server.get("host", "0.0.0.0"),
                port=args.port or int(server.get("port", 8765)),
                log_level=server.get("log_level", "info"))


if __name__ == "__main__":
    main()
