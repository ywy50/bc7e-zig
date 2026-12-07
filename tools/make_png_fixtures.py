#!/usr/bin/env -S uv run --no-project python
"""Write the PNG decoder fixtures and their expected RGBA8.

    uv run --no-project tools/make_png_fixtures.py OUTDIR

Each case writes NAME.png and NAME.rgba. The PNGs use filter 0, zlib
compression and are otherwise ordinary files; the expected bytes are computed
from the source samples here, independently of the Zig decoder. Cases cover
every colour type, 1/8/16-bit depths, tRNS and Adam7.
"""

from __future__ import annotations

import pathlib
import struct
import sys
import zlib

ADAM7 = [
    (0, 0, 8, 8),
    (4, 0, 8, 8),
    (0, 4, 4, 8),
    (2, 0, 4, 4),
    (0, 2, 2, 4),
    (1, 0, 2, 2),
    (0, 1, 1, 2),
]


def chunk(kind: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)


def pack_row(samples: list[int], depth: int) -> bytes:
    if depth == 8:
        return bytes(samples)
    if depth == 16:
        return b"".join(struct.pack(">H", s) for s in samples)
    out = bytearray()
    per_byte = 8 // depth
    for i in range(0, len(samples), per_byte):
        byte = 0
        for j in range(per_byte):
            byte <<= depth
            if i + j < len(samples):
                byte |= samples[i + j] & ((1 << depth) - 1)
        out.append(byte)
    return bytes(out)


def filter_row(row: bytes, prev: bytes, bpp: int, kind: int) -> bytes:
    out = bytearray(len(row))
    for i, v in enumerate(row):
        a = row[i - bpp] if i >= bpp else 0
        b = prev[i] if prev else 0
        c = prev[i - bpp] if (prev and i >= bpp) else 0
        if kind == 0:
            pred = 0
        elif kind == 1:
            pred = a
        elif kind == 2:
            pred = b
        elif kind == 3:
            pred = (a + b) // 2
        else:
            p = a + b - c
            pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
            pred = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
        out[i] = (v - pred) & 0xFF
    return bytes(out)


def raw_scanlines(width: int, height: int, samples: list[list[int]], depth: int, interlace: int, channels: int, filters: list[int] | None) -> bytes:
    out = bytearray()
    if interlace == 0:
        bpp = max(1, (channels * depth) // 8)
        prev = b""
        for y in range(height):
            row = pack_row(samples[y], depth)
            kind = filters[y % len(filters)] if filters else 0
            out.append(kind)
            out += filter_row(row, prev, bpp, kind)
            prev = row
        return bytes(out)
    bpp = max(1, (channels * depth) // 8)
    for x0, y0, dx, dy in ADAM7:
        prev = b""
        for y in range(y0, height, dy):
            row = []
            for x in range(x0, width, dx):
                base = x * channels
                row += samples[y][base : base + channels]
            if not row:
                continue
            packed = pack_row(row, depth)
            kind = filters[len(out) % len(filters)] if filters else 0
            out.append(kind)
            out += filter_row(packed, prev, bpp, kind)
            prev = packed
    return bytes(out)


def write_png(
    path: pathlib.Path,
    width: int,
    height: int,
    color_type: int,
    depth: int,
    samples: list[list[int]],
    interlace: int = 0,
    palette: list[tuple[int, int, int]] | None = None,
    trns: bytes | None = None,
    channels: int = 1,
    filters: list[int] | None = None,
) -> None:
    ihdr = struct.pack(">IIBBBBB", width, height, depth, color_type, 0, 0, interlace)
    raw = raw_scanlines(width, height, samples, depth, interlace, channels, filters)
    out = bytearray(b"\x89PNG\r\n\x1a\n")
    out += chunk(b"IHDR", ihdr)
    if palette is not None:
        out += chunk(b"PLTE", b"".join(bytes(p) for p in palette))
    if trns is not None:
        out += chunk(b"tRNS", trns)
    out += chunk(b"IDAT", zlib.compress(raw, 9))
    out += chunk(b"IEND", b"")
    path.write_bytes(out)


def scale(raw: int, depth: int) -> int:
    if depth == 1:
        return raw * 255
    if depth == 2:
        return raw * 85
    if depth == 4:
        return raw * 17
    if depth == 8:
        return raw
    return (raw + 128) // 257


def ihdr(width: int, height: int, depth: int, color_type: int, interlace: int = 0) -> bytes:
    return struct.pack(">IIBBBBB", width, height, depth, color_type, 0, 0, interlace)


def write_chunk_png(path: pathlib.Path, chunks: list[tuple[bytes, bytes]]) -> None:
    out = bytearray(b"\x89PNG\r\n\x1a\n")
    for kind, data in chunks:
        out += chunk(kind, data)
    path.write_bytes(out)


def main() -> int:
    out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "zig-out/png-fixtures")
    out.mkdir(parents=True, exist_ok=True)

    # RGBA8, 5x4.
    w, h = 5, 4
    rows = []
    for y in range(h):
        row = []
        for x in range(w):
            row += [(x * 37 + y * 11) & 0xFF, (x * 13 + y * 59) & 0xFF, (x * 91 + y * 7) & 0xFF, (x * 31 + y * 17) & 0xFF]
        rows.append(row)
    write_png(out / "rgba8_5x4.png", w, h, 6, 8, rows, channels=4)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            expected += bytes([(x * 37 + y * 11) & 0xFF, (x * 13 + y * 59) & 0xFF, (x * 91 + y * 7) & 0xFF, (x * 31 + y * 17) & 0xFF])
    (out / "rgba8_5x4.rgba").write_bytes(expected)

    # RGB8, 4x3.
    w, h = 4, 3
    rows = []
    for y in range(h):
        row = []
        for x in range(w):
            row += [(x * 50 + y * 3) & 0xFF, (y * 80 + x * 5) & 0xFF, (x * 20 + y * 30) & 0xFF]
        rows.append(row)
    write_png(out / "rgb8_4x3.png", w, h, 2, 8, rows, channels=3)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            expected += bytes([(x * 50 + y * 3) & 0xFF, (y * 80 + x * 5) & 0xFF, (x * 20 + y * 30) & 0xFF, 255])
    (out / "rgb8_4x3.rgba").write_bytes(expected)

    # Grey8, 5x3.
    w, h = 5, 3
    rows = [[(x * 40 + y * 15) & 0xFF for x in range(w)] for y in range(h)]
    write_png(out / "grey8_5x3.png", w, h, 0, 8, rows, channels=1)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            g = (x * 40 + y * 15) & 0xFF
            expected += bytes([g, g, g, 255])
    (out / "grey8_5x3.rgba").write_bytes(expected)

    # Grey8 with tRNS: the 64 sample is the transparent key.
    w, h = 4, 2
    rows = [[0, 64, 128, 255] for _ in range(h)]
    write_png(out / "grey8_trns_4x2.png", w, h, 0, 8, rows, channels=1, trns=struct.pack(">H", 64))
    expected = bytearray()
    for _ in range(h):
        for g in (0, 64, 128, 255):
            expected += bytes([g, g, g, 0 if g == 64 else 255])
    (out / "grey8_trns_4x2.rgba").write_bytes(expected)

    # Grey16 with tRNS: the key is the 16-bit sample, not its 8-bit reduction.
    w, h = 3, 2
    rows = [[0x1234, 0x00FF, 0xABCD] for _ in range(h)]
    write_png(out / "grey16_trns_3x2.png", w, h, 0, 16, rows, channels=1, trns=struct.pack(">H", 0x1234))
    expected = bytearray()
    for _ in range(h):
        for raw in (0x1234, 0x00FF, 0xABCD):
            g = scale(raw, 16)
            expected += bytes([g, g, g, 0 if raw == 0x1234 else 255])
    (out / "grey16_trns_3x2.rgba").write_bytes(expected)

    # RGB8 with tRNS: the matching triple is transparent.
    w, h = 3, 2
    pixels = [(10, 20, 30), (40, 50, 60), (70, 80, 90)]
    rows = [[component for pixel in pixels for component in pixel] for _ in range(h)]
    write_png(out / "rgb8_trns_3x2.png", w, h, 2, 8, rows, channels=3, trns=struct.pack(">HHH", 40, 50, 60))
    expected = bytearray()
    for _ in range(h):
        for pixel in pixels:
            expected += bytes([*pixel, 0 if pixel == (40, 50, 60) else 255])
    (out / "rgb8_trns_3x2.rgba").write_bytes(expected)

    # Grey1, 8x3.
    w, h = 8, 3
    rows = [[(x + y) & 1 for x in range(w)] for y in range(h)]
    write_png(out / "grey1_8x3.png", w, h, 0, 1, rows, channels=1)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            g = 255 if (x + y) & 1 else 0
            expected += bytes([g, g, g, 255])
    (out / "grey1_8x3.rgba").write_bytes(expected)

    # Grey16, 4x2.
    w, h = 4, 2
    rows = [[x * 17234 + y * 1777 for x in range(w)] for y in range(h)]
    write_png(out / "grey16_4x2.png", w, h, 0, 16, rows, channels=1)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            g = scale(x * 17234 + y * 1777, 16)
            expected += bytes([g, g, g, 255])
    (out / "grey16_4x2.rgba").write_bytes(expected)

    # Palette8 with tRNS, 4x3.
    w, h = 4, 3
    palette = [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0), (12, 34, 56)]
    trns = bytes([255, 128, 0, 64, 255])
    rows = [[(x + y) % len(palette) for x in range(w)] for y in range(h)]
    write_png(out / "palette8_trns_4x3.png", w, h, 3, 8, rows, palette=palette, trns=trns, channels=1)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            i = (x + y) % len(palette)
            expected += bytes([*palette[i], trns[i]])
    (out / "palette8_trns_4x3.rgba").write_bytes(expected)

    # Grey+alpha8, 4x3.
    w, h = 4, 3
    rows = []
    for y in range(h):
        row = []
        for x in range(w):
            row += [(x * 60 + y * 10) & 0xFF, (x * 20 + y * 70) & 0xFF]
        rows.append(row)
    write_png(out / "greyalpha8_4x3.png", w, h, 4, 8, rows, channels=2)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            g = (x * 60 + y * 10) & 0xFF
            a = (x * 20 + y * 70) & 0xFF
            expected += bytes([g, g, g, a])
    (out / "greyalpha8_4x3.rgba").write_bytes(expected)

    # RGBA16, 3x2.
    w, h = 3, 2
    rows = []
    for y in range(h):
        row = []
        for x in range(w):
            row += [x * 20000 + y * 1000, x * 1000 + y * 21000, x * 11111 + y * 2222, x * 30000 + y * 5000]
        rows.append(row)
    write_png(out / "rgba16_3x2.png", w, h, 6, 16, rows, channels=4)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            expected += bytes([
                scale(x * 20000 + y * 1000, 16),
                scale(x * 1000 + y * 21000, 16),
                scale(x * 11111 + y * 2222, 16),
                scale(x * 30000 + y * 5000, 16),
            ])
    (out / "rgba16_3x2.rgba").write_bytes(expected)

    # Grey1 interlaced, 9x9: every Adam7 pass has rows, and a row is shorter
    # than a byte.
    w, h = 9, 9
    rows = [[(x * 3 + y * 5) & 1 for x in range(w)] for y in range(h)]
    write_png(out / "grey1_interlaced_9x9.png", w, h, 0, 1, rows, interlace=1, channels=1)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            g = 255 if (x * 3 + y * 5) & 1 else 0
            expected += bytes([g, g, g, 255])
    (out / "grey1_interlaced_9x9.rgba").write_bytes(expected)

    # RGBA16 interlaced, 5x3: 16-bit samples, two bytes per component, under
    # Adam7's short rows.
    w, h = 5, 3
    rows = []
    for y in range(h):
        row = []
        for x in range(w):
            row += [x * 12000 + y * 3000, x * 7000 + y * 18000, x * 9000 + y * 4000, x * 13000 + y * 6000]
        rows.append(row)
    write_png(out / "rgba16_interlaced_5x3.png", w, h, 6, 16, rows, interlace=1, channels=4)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            expected += bytes([
                scale(x * 12000 + y * 3000, 16),
                scale(x * 7000 + y * 18000, 16),
                scale(x * 9000 + y * 4000, 16),
                scale(x * 13000 + y * 6000, 16),
            ])
    (out / "rgba16_interlaced_5x3.rgba").write_bytes(expected)

    # Palette4 with tRNS, interlaced, 7x5: a sub-byte palette index stream
    # under Adam7's short rows, and an alpha table indexed per pass.
    w, h = 7, 5
    palette = [(0, 0, 0), (255, 0, 0), (0, 200, 0), (0, 0, 255),
               (255, 255, 0), (10, 20, 30), (200, 100, 50), (90, 90, 90)]
    trns = bytes([0, 255, 128, 255, 64, 255, 200, 255])
    rows = [[(x * 3 + y * 5) % len(palette) for x in range(w)] for y in range(h)]
    write_png(out / "palette4_trns_interlaced_7x5.png", w, h, 3, 4, rows,
              interlace=1, palette=palette, trns=trns, channels=1)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            i = (x * 3 + y * 5) % len(palette)
            expected += bytes([*palette[i], trns[i]])
    (out / "palette4_trns_interlaced_7x5.rgba").write_bytes(expected)

    # RGB8 with each filter type, 7x5.
    w, h = 7, 5
    rows = []
    for y in range(h):
        row = []
        for x in range(w):
            row += [(x * 43 + y * 19) & 0xFF, (x * 7 + y * 61) & 0xFF, (x * 89 + y * 3) & 0xFF]
        rows.append(row)
    filters = [0, 1, 2, 3, 4]
    write_png(out / "rgb8_filters_7x5.png", w, h, 2, 8, rows, channels=3, filters=filters)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            expected += bytes([(x * 43 + y * 19) & 0xFF, (x * 7 + y * 61) & 0xFF, (x * 89 + y * 3) & 0xFF, 255])
    (out / "rgb8_filters_7x5.rgba").write_bytes(expected)

    # Interlaced RGB8, 9x9 and 6x5 (some Adam7 passes are empty).
    for name, w, h in (("rgb8_interlaced_9x9", 9, 9), ("rgb8_interlaced_6x5", 6, 5)):
        rows = []
        for y in range(h):
            row = []
            for x in range(w):
                row += [(x * 29 + y * 7) & 0xFF, (x * 5 + y * 41) & 0xFF, (x * 17 + y * 23) & 0xFF]
            rows.append(row)
        write_png(out / f"{name}.png", w, h, 2, 8, rows, interlace=1, channels=3)
        expected = bytearray()
        for y in range(h):
            for x in range(w):
                expected += bytes([(x * 29 + y * 7) & 0xFF, (x * 5 + y * 41) & 0xFF, (x * 17 + y * 23) & 0xFF, 255])
        (out / f"{name}.rgba").write_bytes(expected)

    # Grey 2-bit, 8x3: the one bit depth no other fixture uses. Samples 0..3
    # scale by replication, so 1 becomes 85 and 3 becomes 255.
    w, h = 8, 3
    rows = []
    for y in range(h):
        rows.append([(x + y) % 4 for x in range(w)])
    write_png(out / "grey2_8x3.png", w, h, 0, 2, rows, channels=1)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            v = scale(rows[y][x], 2)
            expected += bytes([v, v, v, 255])
    (out / "grey2_8x3.rgba").write_bytes(expected)

    # Palette 2-bit, 6x3: four entries addressed by two-bit indices, the
    # shallowest depth that can index more than one entry.
    palette = [(255, 0, 0), (0, 255, 0), (0, 0, 255), (17, 34, 51)]
    w, h = 6, 3
    rows = []
    for y in range(h):
        rows.append([(x * 3 + y) % 4 for x in range(w)])
    write_png(out / "palette2_6x3.png", w, h, 3, 2, rows, palette=palette, channels=1)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            r, g, b = palette[rows[y][x]]
            expected += bytes([r, g, b, 255])
    (out / "palette2_6x3.rgba").write_bytes(expected)

    # Palette 8 with tRNS shorter than PLTE: the first two entries carry alpha
    # and every later index is opaque, the rule the table's end implies.
    palette = [(10 * i, 20 * i, 30 * i) for i in range(8)]
    w, h = 4, 3
    rows = []
    for y in range(h):
        rows.append([(x + y * 2) % 8 for x in range(w)])
    write_png(out / "palette8_trns_short_4x3.png", w, h, 3, 8, rows,
              palette=palette, trns=bytes([0, 128]), channels=1)
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            i = rows[y][x]
            r, g, b = palette[i]
            a = (0, 128)[i] if i < 2 else 255
            expected += bytes([r, g, b, a])
    (out / "palette8_trns_short_4x3.rgba").write_bytes(expected)

    # RGB 8 interlaced with every filter type: Adam7 passes whose rows are
    # filtered by Sub, Up, Average and Paeth rather than only filter 0.
    w, h = 7, 5
    rows = []
    for y in range(h):
        row = []
        for x in range(w):
            row += [(x * 29 + y * 7) & 0xFF, (x * 61 + y * 13) & 0xFF, (x * 17 + y * 43) & 0xFF]
        rows.append(row)
    write_png(out / "rgb8_interlaced_filters_7x5.png", w, h, 2, 8, rows,
              interlace=1, channels=3, filters=[0, 1, 2, 3, 4])
    expected = bytearray()
    for y in range(h):
        for x in range(w):
            base = x * 3
            expected += bytes(rows[y][base : base + 3]) + b"\xff"
    (out / "rgb8_interlaced_filters_7x5.rgba").write_bytes(expected)

    # Malformed files for the parser's rejection tests.
    signature = b"\x89PNG\r\n\x1a\n"
    valid_palette = [
        (b"IHDR", ihdr(2, 1, 8, 3)),
        (b"PLTE", bytes((255, 0, 0))),
        (b"IDAT", zlib.compress(bytes((0, 0, 1)))),
        (b"IEND", b""),
    ]
    write_chunk_png(out / "bad_palette_index.png", valid_palette)

    # Truecolour transparency followed by the optional suggested palette: PLTE
    # must precede tRNS for every colour type.
    write_chunk_png(out / "bad_plte_after_trns.png", [
        (b"IHDR", ihdr(1, 1, 8, 2)),
        (b"tRNS", bytes(6)),
        (b"PLTE", bytes((255, 0, 0))),
        (b"IDAT", zlib.compress(bytes((0, 0, 0, 0)))),
        (b"IEND", b""),
    ])

    # Chunk names must be four ASCII letters with the reserved bit clear.
    write_chunk_png(out / "bad_chunk_name.png", [
        (b"IHDR", ihdr(1, 1, 8, 0)),
        (b"a1cd", b""),
        (b"IDAT", zlib.compress(bytes((0, 0)))),
        (b"IEND", b""),
    ])
    write_chunk_png(out / "bad_chunk_reserved_bit.png", [
        (b"IHDR", ihdr(1, 1, 8, 0)),
        (b"tExt", b"k\x00v"),
        (b"IDAT", zlib.compress(bytes((0, 0)))),
        (b"IEND", b""),
    ])

    # Valid palette and tRNS, then a chunk with a bad CRC.
    body = bytearray(signature)
    for kind, data in [
        (b"IHDR", ihdr(2, 1, 8, 3)),
        (b"PLTE", bytes((255, 0, 0))),
        (b"tRNS", bytes((128,))),
        (b"IDAT", zlib.compress(bytes((0, 0, 0)))),
        (b"IEND", b""),
    ]:
        body += chunk(kind, data)
    body[-13] ^= 0xFF  # IEND CRC's first byte
    (out / "bad_trns_crc.png").write_bytes(body)

    write_chunk_png(out / "bad_critical_chunk.png", [
        (b"IHDR", ihdr(1, 1, 8, 0)),
        (b"ABCD", b""),
        (b"IDAT", zlib.compress(bytes((0, 0)))),
        (b"IEND", b""),
    ])
    write_chunk_png(out / "bad_plte_before_ihdr.png", [
        (b"PLTE", bytes((255, 0, 0))),
        (b"IHDR", ihdr(1, 1, 8, 3)),
        (b"IDAT", zlib.compress(bytes((0, 0)))),
        (b"IEND", b""),
    ])
    write_chunk_png(out / "bad_duplicate_plte.png", [
        (b"IHDR", ihdr(1, 1, 8, 3)),
        (b"PLTE", bytes((255, 0, 0))),
        (b"PLTE", bytes((0, 255, 0))),
        (b"IDAT", zlib.compress(bytes((0, 0)))),
        (b"IEND", b""),
    ])
    packed = zlib.compress(bytes((0, 0)))
    write_chunk_png(out / "bad_nonconsecutive_idat.png", [
        (b"IHDR", ihdr(1, 1, 8, 0)),
        (b"IDAT", packed[: len(packed) // 2]),
        (b"tEXt", b"k\x00v"),
        (b"IDAT", packed[len(packed) // 2 :]),
        (b"IEND", b""),
    ])
    write_chunk_png(out / "bad_iend_nonempty.png", [
        (b"IHDR", ihdr(1, 1, 8, 0)),
        (b"IDAT", zlib.compress(bytes((0, 0)))),
        (b"IEND", b"x"),
    ])
    write_chunk_png(out / "bad_trns_grey_short.png", [
        (b"IHDR", ihdr(1, 1, 8, 0)),
        (b"tRNS", b"x"),
        (b"IDAT", zlib.compress(bytes((0, 0)))),
        (b"IEND", b""),
    ])
    write_chunk_png(out / "bad_trns_rgba.png", [
        (b"IHDR", ihdr(1, 1, 8, 6)),
        (b"tRNS", bytes(6)),
        (b"IDAT", zlib.compress(bytes((0, 0, 0, 0, 0)))),
        (b"IEND", b""),
    ])
    write_chunk_png(out / "bad_palette_too_large.png", [
        (b"IHDR", ihdr(1, 1, 1, 3)),
        (b"PLTE", bytes((255, 0, 0, 0, 255, 0, 0, 0, 255))),
        (b"IDAT", zlib.compress(bytes((0, 0)))),
        (b"IEND", b""),
    ])
    write_chunk_png(out / "bad_trns_palette_empty.png", [
        (b"IHDR", ihdr(1, 1, 8, 3)),
        (b"PLTE", bytes((255, 0, 0))),
        (b"tRNS", b""),
        (b"IDAT", zlib.compress(bytes((0, 0)))),
        (b"IEND", b""),
    ])
    write_chunk_png(out / "bad_trailing_data.png", [
        (b"IHDR", ihdr(1, 1, 8, 0)),
        (b"IDAT", zlib.compress(bytes((0, 0)))),
        (b"IEND", b""),
    ] + [])
    (out / "bad_trailing_data.png").write_bytes((out / "bad_trailing_data.png").read_bytes() + b"x")

    print(f"wrote PNG fixtures in {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
