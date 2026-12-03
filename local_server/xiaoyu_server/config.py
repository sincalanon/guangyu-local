"""Configuration loading: config.example.yaml supplies defaults, config.yaml overrides."""

from __future__ import annotations

import copy
import os
from pathlib import Path
from typing import Any

import yaml

ROOT = Path(__file__).resolve().parent.parent
EXAMPLE = ROOT / "config.example.yaml"
LLM_BACKENDS = ("ollama", "llamacpp", "openai", "mock")
ASR_BACKENDS = ("faster_whisper", "sensevoice", "mock")
TTS_BACKENDS = ("cosyvoice", "edge", "mock")
AVATAR_BACKENDS = ("musetalk", "static")


def _merge(base: dict[str, Any], override: dict[str, Any]) -> dict[str, Any]:
    out = copy.deepcopy(base)
    for key, value in (override or {}).items():
        if isinstance(value, dict) and isinstance(out.get(key), dict):
            out[key] = _merge(out[key], value)
        else:
            out[key] = value
    return out


def load_config(path: str | os.PathLike[str] | None = None) -> dict[str, Any]:
    """Loads defaults plus an optional user file.

    Lookup order: explicit ``path``, ``$XIAOYU_CONFIG``, ``local_server/config.yaml``.
    A missing user file is allowed (defaults are used) so the health endpoint can
    still explain what is missing.
    """
    with open(EXAMPLE, encoding="utf-8") as f:
        config = yaml.safe_load(f) or {}
    candidate = path or os.environ.get("XIAOYU_CONFIG") or ROOT / "config.yaml"
    candidate = Path(candidate)
    if candidate.exists():
        with open(candidate, encoding="utf-8") as f:
            config = _merge(config, yaml.safe_load(f) or {})
        config["_source"] = str(candidate)
    else:
        config["_source"] = str(EXAMPLE)
    _validate(config)
    return config


def _validate(config: dict[str, Any]) -> None:
    checks = (
        ("llm", LLM_BACKENDS),
        ("asr", ASR_BACKENDS),
        ("tts", TTS_BACKENDS),
        ("avatar", AVATAR_BACKENDS),
    )
    for section, allowed in checks:
        backend = config.get(section, {}).get("backend")
        if backend not in allowed:
            raise ValueError(f"{section}.backend must be one of {allowed}, got {backend!r}")


def resolve_path(value: str | None) -> Path | None:
    """Resolves relative paths against the local_server directory."""
    if not value:
        return None
    p = Path(value)
    return p if p.is_absolute() else ROOT / p
