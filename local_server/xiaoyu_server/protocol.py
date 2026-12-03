"""Wire format shared with the app (lib/data/services/local_server_protocol.dart).

Text WebSocket messages are JSON objects with a ``type`` field.
Binary messages: 1 byte kind | 4 bytes big-endian header length | JSON header | payload.
"""

from __future__ import annotations

import json
import struct

KIND_MIC_PCM = 1      # app -> server: PCM16 mono 16 kHz
KIND_AUDIO_CLIP = 2   # server -> app: one synthesized sentence (wav/mp3)
KIND_VIDEO_FRAME = 3  # server -> app: one JPEG lip-sync frame


def pack(kind: int, header: dict | None, payload: bytes) -> bytes:
    head = json.dumps(header or {}, ensure_ascii=False).encode("utf-8") if header else b""
    return struct.pack(">BI", kind, len(head)) + head + payload


def unpack(data: bytes) -> tuple[int, dict, bytes]:
    if len(data) < 5:
        raise ValueError("binary frame too short")
    kind, length = struct.unpack(">BI", data[:5])
    if 5 + length > len(data):
        raise ValueError("binary header length out of range")
    header = json.loads(data[5:5 + length].decode("utf-8")) if length else {}
    return kind, header, data[5 + length:]
