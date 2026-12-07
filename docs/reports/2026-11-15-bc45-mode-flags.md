---
kind: report
---

# BC4 endpoint-mode flags were swapped

**Kind:** `report`

## Finding

`src/rgbcx.zig` exported the two BC4 endpoint-mode constants with each other's
values. Upstream `rgbcx.h` defines:

```c
const uint32_t BC4_USE_MODE8_FLAG = 1;
const uint32_t BC4_USE_MODE6_FLAG = 2;
```

The port had `BC4_USE_MODE6_FLAG = 1` and `BC4_USE_MODE8_FLAG = 2`. Bit 0 makes
`encode_bc4_hq`'s candidate loop force the 8-value order and bit 1 the 6-value
order, so a caller asking for six values got eight and the reverse. The
constant-block shortcut was wrong in the same way: it tested the port's
`BC4_USE_MODE6_FLAG`, which pointed at upstream's 8-value bit.

No shipped path passed a single-mode flag. The tool and the library's callers
used `BC4_USE_ALL_MODES`, where both bits are set and the swap cannot show.
The defect was reachable only through the public constants, so no encoded
output changed.

## Why the suite missed it

The fixtures covered radius 5 with both modes, the non-default channels and
the forced-selector entry point. No fixture passed a single mode, and no test
pinned the constant values.

## Fix

- The constants now carry upstream's values.
- `tools/bc45-encode-probe.cpp` takes `--mode=all|6|8` and `--radius=N`.
- `tools/make-bc45-fixtures.sh` writes five more fixtures from the upstream
  encoder: BC4 and BC5 with each order alone, and BC4 at radius 9.
- `src/rgbcx.zig` pins the constant values and matches both encoders against
  all five fixtures on all 512 blocks of the 128x64 image.
- The tool now exposes the search as `--bc45-hq on|off`, `--bc45-modes
  all|6|8` and `--bc45-radius 0..32` (upstream's `-hl`, `-h6`, `-h8`, `-hr#`).

## Evidence

The tool's DDS payloads match the upstream `bc7enc` binary for ten
configurations: BC3, BC4 and BC5 each with `-h6`, `-h8` and `-hl`, plus BC4
with `-hr9`, over the committed 128x64 PNG. `tools/compare-bc45.sh` repeats
the comparison: 8,192 payload bytes for BC3 and BC5 and 4,096 for BC4, byte
for byte.

The command-line checks assert that the `--bc45-*` options leave a BC1 and a
BC7 encode byte-identical, that `--bc45-hq off` changes BC3's output, and that
every changed BC3 byte lies in the first eight bytes of its 16-byte block —
the BC4 alpha half — so the BC1 colour half is untouched.

## Limit

The fixtures and the ten comparisons cover one image. A block whose alpha is
constant exercises only the constant-block branch; the 128x64 image contains
such blocks, but the report does not claim every block pattern.
