#!/usr/bin/env -S uv run --no-project python
"""Write deterministic raw RGBA8 test images for the BC7 comparison.

    uv run --no-project tools/make_test_images.py OUTDIR

Each image is pure RGBA bytes with no header. The patterns cover smooth
gradients with alpha, noise, flat blocks, hard edges and an opaque image.
"""

from __future__ import annotations

import pathlib
import sys


def lcg(seed: int):
    state = seed & 0xFFFFFFFF

    def nxt() -> int:
        nonlocal state
        state = (1664525 * state + 1013904223) & 0xFFFFFFFF
        return (state >> 16) & 0xFF

    return nxt


def gradient_alpha(w: int, h: int) -> bytes:
    out = bytearray()
    for y in range(h):
        for x in range(w):
            out += bytes(((x * 255) // (w - 1), (y * 255) // (h - 1), ((x + y) * 255) // (w + h - 2), (x * 255) // (w - 1)))
    return bytes(out)


def noise_rgba(w: int, h: int) -> bytes:
    rnd = lcg(0x12345678)
    return bytes(rnd() for _ in range(w * h * 4))


def mixed(w: int, h: int) -> bytes:
    out = bytearray(w * h * 4)
    for y in range(h):
        for x in range(w):
            q = (1 if x >= w // 2 else 0) + (2 if y >= h // 2 else 0)
            i = (y * w + x) * 4
            if q == 0:
                out[i + 0] = (x * 255) // (w - 1)
                out[i + 1] = (y * 255) // (h - 1)
                out[i + 2] = 128
                out[i + 3] = 255
            elif q == 1:
                out[i + 0] = 200
                out[i + 1] = 30
                out[i + 2] = 60
                out[i + 3] = (x * 255) // (w - 1)
            elif q == 2:
                c = 255 if ((x // 4) + (y // 4)) & 1 else 0
                out[i + 0] = c
                out[i + 1] = 255 - c
                out[i + 2] = c // 2
                out[i + 3] = 255
            else:
                out[i + 0] = 17
                out[i + 1] = 34
                out[i + 2] = 51
                out[i + 3] = (y * 255) // (h - 1)
    return bytes(out)


def bench(w: int, h: int) -> bytes:
    out = bytearray(w * h * 4)
    for y in range(h):
        for x in range(w):
            i = (y * w + x) * 4
            out[i + 0] = ((x * 7) ^ (y * 3)) & 0xFF
            out[i + 1] = (x * 3 + y * 5) & 0xFF
            out[i + 2] = ((x * 11) ^ (y * 13)) & 0xFF
            out[i + 3] = 255 if ((x // 64) + (y // 64)) % 3 else (x * 255) // (w - 1)
    return bytes(out)


def opaque(w: int, h: int) -> bytes:
    out = bytearray()
    for y in range(h):
        for x in range(w):
            out += bytes((((x * 7) ^ (y * 13)) & 0xFF, (x * 3) & 0xFF, (y * 5) & 0xFF, 255))
    return bytes(out)


def main() -> int:
    outdir = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "zig-out/fixtures")
    outdir.mkdir(parents=True, exist_ok=True)
    images = {
        "gradient_alpha_64x64.rgba": (64, 64, gradient_alpha(64, 64)),
        "noise_64x64.rgba": (64, 64, noise_rgba(64, 64)),
        "mixed_128x64.rgba": (128, 64, mixed(128, 64)),
        "opaque_64x64.rgba": (64, 64, opaque(64, 64)),
        "bench_512x512.rgba": (512, 512, bench(512, 512)),
    }
    for name, (w, h, data) in images.items():
        path = outdir / name
        path.write_bytes(data)
        print(f"{path} {w}x{h} {len(data)} bytes")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
