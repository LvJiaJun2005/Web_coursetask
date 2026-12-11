#!/usr/bin/env python3
"""Generate tiny synthetic PNG and hostile-name fixtures for isolated D2-4 CI."""
import pathlib
import struct
import sys
import zlib

def chunk(kind: bytes, payload: bytes) -> bytes:
    return (struct.pack(">I", len(payload)) + kind + payload
            + struct.pack(">I", zlib.crc32(kind + payload) & 0xffffffff))

def png(red: int, green: int, blue: int) -> bytes:
    raw = b"\x00" + bytes((red, green, blue))
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw))
            + chunk(b"IEND", b""))

root = pathlib.Path(sys.argv[1])
root.mkdir(parents=True, exist_ok=True)
valid = png(220, 30, 40)
(root / "evidence.png").write_bytes(valid)
(root / "other.png").write_bytes(png(20, 180, 70))
(root / "polyglot.png").write_bytes(valid + b"<script>alert(1)</script>")
(root / "fake.png").write_text("<html><script>alert(1)</script></html>", encoding="utf-8")
(root / "mismatch.jpg").write_bytes(valid)
(root / "svg.png").write_text('<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>', encoding="utf-8")
