#!/usr/bin/env -S uv run --no-project python
"""Write the hand-made BC1-BC5 blocks used by the decoder fixtures.

    uv run --no-project tools/make_decode_blocks.py OUTDIR

The blocks cover both endpoint orderings, punch-through alpha, constant
endpoints and all selector values. The expected decoded pixels come from the
upstream rgbcx decoder, not from this script.
"""

from __future__ import annotations

import pathlib
import random
import struct
import sys


def bc1(low: int, high: int, rows: list[int]) -> bytes:
    return struct.pack("<HH", low, high) + bytes(rows)


def bits_for(selectors: list[int]) -> bytes:
    value = 0
    for i, s in enumerate(selectors):
        value |= s << (3 * i)
    return value.to_bytes(6, "little")


def bc4(low: int, high: int, selectors: list[int]) -> bytes:
    return bytes((low, high)) + bits_for(selectors)


def main() -> int:
    out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "zig-out/decode-fixtures")
    out.mkdir(parents=True, exist_ok=True)

    cycling = [i % 8 for i in range(16)]
    reverse = [7 - i % 8 for i in range(16)]
    few = [i % 4 for i in range(16)]

    bc1_blocks = [
        bc1(0xF800, 0x001F, [0xE4, 0xE4, 0xE4, 0xE4]),
        bc1(0x001F, 0xF800, [0xE4, 0xE4, 0xE4, 0xE4]),
        bc1(0x07E0, 0x07E0, [0x1B, 0x1B, 0x1B, 0x1B]),
        bc1(0x8410, 0x0000, [0x39, 0x39, 0x39, 0x39]),
        bc1(0xFFFF, 0x0000, [0xAA, 0xAA, 0xAA, 0xAA]),
        bc1(0x0000, 0xFFFF, [0x55, 0x55, 0x55, 0x55]),
    ]
    (out / "bc1_blocks.bin").write_bytes(b"".join(bc1_blocks))

    bc3_blocks = [
        bc4(200, 10, cycling) + bc1(0xF800, 0x001F, [0xE4] * 4),
        bc4(10, 200, reverse) + bc1(0x001F, 0xF800, [0xE4] * 4),
        bc4(0, 255, cycling) + bc1(0x07E0, 0x07E0, [0x1B] * 4),
        bc4(255, 0, reverse) + bc1(0x8410, 0x0000, [0x39] * 4),
    ]
    (out / "bc3_blocks.bin").write_bytes(b"".join(bc3_blocks))

    bc4_blocks = [
        bc4(200, 10, cycling),
        bc4(10, 200, reverse),
        bc4(0, 255, cycling),
        bc4(255, 0, reverse),
        bc4(128, 128, few),
        bc4(1, 254, cycling),
    ]
    (out / "bc4_blocks.bin").write_bytes(b"".join(bc4_blocks))

    bc5_blocks = [
        bc4(200, 10, cycling) + bc4(10, 200, reverse),
        bc4(0, 255, cycling) + bc4(255, 0, reverse),
        bc4(128, 128, few) + bc4(1, 254, cycling),
        bc4(255, 0, reverse) + bc4(200, 10, cycling),
    ]

    # Seeded random blocks, so `zig build test` alone pins the decoder formulas
    # over endpoint pairs, selector patterns and both endpoint orderings it
    # never chose by hand. The bytes are deterministic; the expected pixels
    # still come from rgbcx, not from this script.
    rng = random.Random(0xB7C1)
    random_bc1 = [bytes(rng.randrange(256) for _ in range(8)) for _ in range(128)]
    random_bc4 = [bytes(rng.randrange(256) for _ in range(8)) for _ in range(128)]
    bc1_blocks = bc1_blocks + random_bc1
    bc3_blocks = bc3_blocks + [random_bc4[i] + random_bc1[i] for i in range(128)]
    bc4_blocks = bc4_blocks + random_bc4
    bc5_blocks = bc5_blocks + [random_bc4[i] + random_bc4[i + 1] for i in range(0, 128, 2)]

    (out / "bc1_blocks.bin").write_bytes(b"".join(bc1_blocks))
    (out / "bc3_blocks.bin").write_bytes(b"".join(bc3_blocks))
    (out / "bc4_blocks.bin").write_bytes(b"".join(bc4_blocks))
    (out / "bc5_blocks.bin").write_bytes(b"".join(bc5_blocks))

    print(f"wrote {len(bc1_blocks)} BC1, {len(bc3_blocks)} BC3, {len(bc4_blocks)} BC4 and {len(bc5_blocks)} BC5 blocks in {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
