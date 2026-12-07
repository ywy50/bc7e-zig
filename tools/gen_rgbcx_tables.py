#!/usr/bin/env -S uv run --no-project python
"""Generate src/rgbcx/tables.bin from the vendored rgbcx sources.

    uv run --no-project tools/gen_rgbcx_tables.py

Layout (little-endian):
  0       unique_total_orders4[969][4]      u8   3876 bytes
  3876    unique_total_orders3[153][3]      u8    459 bytes
  4335    best_total_orderings3[153][32]    u8   4896 bytes
  9231    best_total_orderings4[969][128]   u16 248064 bytes
The best-orderings-4 table comes from rgbcx_table4.h (the default larger
table, not the _small variant).
"""

from __future__ import annotations

import pathlib
import re
import struct
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CPP = ROOT / "vendor" / "bc7enc_rdo" / "rgbcx.cpp"
TABLE4 = ROOT / "vendor" / "bc7enc_rdo" / "rgbcx_table4.h"
OUT = ROOT / "src" / "rgbcx" / "tables.bin"

NUM4 = 969
NUM3 = 153


def array_body(text: str, name: str, rows: int) -> list[list[int]]:
    match = re.search(
        rf"static\s+(?:const\s+)?uint\w+_t\s+{name}\s*\[[^\]]*\]\s*\[[^\]]*\]\s*=\s*\{{(.*?)\n\s*\}};",
        text,
        re.S,
    )
    if not match:
        raise SystemExit(f"array {name} not found")
    values = [int(v) for v in re.findall(r"\d+", match.group(1))]
    width = len(values) // rows
    if width * rows != len(values):
        raise SystemExit(f"{name}: {len(values)} values do not divide into {rows} rows")
    return [values[i * width : (i + 1) * width] for i in range(rows)]


def main() -> int:
    cpp = CPP.read_text()
    unique4 = array_body(cpp, "g_unique_total_orders4", NUM4)
    unique3 = array_body(cpp, "g_unique_total_orders3", NUM3)
    best3 = array_body(cpp, "g_best_total_orderings3", NUM3)

    lines = [line.strip() for line in TABLE4.read_text().splitlines() if line.strip()]
    best4: list[list[int]] = []
    for line in lines:
        values = [int(v) for v in re.findall(r"\d+", line)]
        if len(values) != 128:
            raise SystemExit(f"best4 row has {len(values)} values, expected 128")
        best4.append(values)
    if len(best4) != NUM4:
        raise SystemExit(f"best4 has {len(best4)} rows, expected {NUM4}")

    if any(v > 255 for row in unique4 for v in row) or any(v > 255 for row in unique3 for v in row):
        raise SystemExit("unique tables must fit in u8")

    blob = bytearray()
    for row in unique4:
        blob += bytes(row)
    for row in unique3:
        blob += bytes(row)
    for row in best3:
        blob += bytes(row)
    for row in best4:
        for v in row:
            blob += struct.pack("<H", v)

    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(blob)
    print(f"wrote {OUT.relative_to(ROOT)} ({len(blob)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
