#!/usr/bin/env -S uv run --no-project python
"""Write the generated BC7 blocks used by the second decoder's fixtures.

    uv run --no-project tools/make_bc7dec_blocks.py OUTDIR

The blocks are deterministic: a splitmix64 stream, then a forced unary mode
prefix (and, for the modes that have them, a forced partition, rotation and
index-selection field) so every mode and every one of those fields is covered.
The first four blocks of each mode keep their endpoints at an extreme (all
zero, all one, and the two checker patterns) while still carrying the forced
fields. A further 512 blocks are random apart from the mode prefix, so the
partition and index bits are arbitrary.

The expected pixels are not produced here: tools/bc7dec-probe.cpp decodes the
blocks with both upstream decoders, and the shell script drops the ones the
reference decoder rejects before committing anything.
"""

from __future__ import annotations

import pathlib
import sys

MASK64 = (1 << 64) - 1

MODES = range(8)
BLOCKS_PER_MODE = 64
RANDOM_BLOCKS = 512
SEED = 0xBC7DEC0FF1AB1E5

# Partition field: first bit and width, per mode. Modes 4, 5 and 6 have none.
PARTITION = {0: (1, 4), 1: (2, 6), 2: (3, 6), 3: (4, 6), 7: (8, 6)}


class Rng:
    def __init__(self, seed: int) -> None:
        self.state = seed & MASK64

    def u64(self) -> int:
        self.state = (self.state + 0x9E3779B97F4A7C15) & MASK64
        z = self.state
        z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & MASK64
        z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & MASK64
        return z ^ (z >> 31)

    def block(self) -> bytearray:
        return bytearray(self.u64().to_bytes(8, "little") + self.u64().to_bytes(8, "little"))


def set_bits(block: bytearray, offset: int, count: int, value: int) -> None:
    for i in range(count):
        bit = (value >> i) & 1
        pos = offset + i
        if bit:
            block[pos >> 3] |= 1 << (pos & 7)
        else:
            block[pos >> 3] &= ~(1 << (pos & 7)) & 0xFF


def low_bit(value: int) -> int:
    assert value != 0
    return (value & -value).bit_length() - 1


def force_mode(block: bytearray, mode: int) -> None:
    block[0] = (block[0] & ~((1 << (mode + 1)) - 1) | (1 << mode)) & 0xFF


def main() -> int:
    out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "zig-out/bc7dec-fixtures")
    out.mkdir(parents=True, exist_ok=True)

    rng = Rng(SEED)
    blocks: list[bytes] = []

    extremes = (0x00, 0xFF, 0xAA, 0x55)
    for mode in MODES:
        for i in range(BLOCKS_PER_MODE):
            block = rng.block()
            if i < len(extremes):
                block = bytearray([extremes[i]] * 16)
            force_mode(block, mode)
            if mode in PARTITION:
                start, width = PARTITION[mode]
                set_bits(block, start, width, i % (1 << width))
            if mode == 4:
                set_bits(block, 5, 2, i % 4)
                set_bits(block, 7, 1, (i // 4) % 2)
            elif mode == 5:
                set_bits(block, 6, 2, i % 4)
            blocks.append(bytes(block))

    for i in range(RANDOM_BLOCKS):
        block = rng.block()
        force_mode(block, i % 8)
        blocks.append(bytes(block))

    path = out / "candidates.bin"
    path.write_bytes(b"".join(blocks))

    counts = {mode: 0 for mode in MODES}
    for block in blocks:
        counts[low_bit(block[0])] += 1
    print(f"wrote {len(blocks)} candidate blocks to {path}: " + ", ".join(f"mode {m}: {counts[m]}" for m in MODES))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
