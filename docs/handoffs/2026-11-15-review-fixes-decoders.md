---
kind: handoff
---

# 2026-11-15: review fixes, the second BC7 decoder

**Kind:** `handoff`

## State

Review finding R09/R17 is fixed. Upstream ships two BC7 decoders with different
internals and the same output, and both are now ported:

| Upstream | Zig |
|---|---|
| `bc7decomp_ref.cpp` | `src/decode.zig`, `decodeBlock` |
| `bc7decomp.cpp` | `src/decode_fast.zig`, `decodeBlockFast` |

`decodeBlockFast` keeps `decodeBlock`'s conventions: RGBA8, row-major 4x4,
`error.InvalidBlock` exactly when the first byte has no mode bit set. The SSE2
intrinsics are not ported; the port keeps the C++ scalar fallback's integer
arithmetic and rounding, which is what the SIMD path computes too. `src/root.zig`
exports it as `decode_fast.decodeBlockFast`; `src/decode.zig` is untouched.

## Evidence

`zig build test` runs two new tests in `src/decode_fast.zig`:

- 1,024 blocks (128 per mode) decode texel for texel against **both** upstream
  decoders, from `src/decode_fast/fixtures/` (`blocks.bin`, `ref_decoded.bin`,
  `fast_decoded.bin`), and the two Zig decoders are compared with each other.
- the all-zero block is rejected by both Zig decoders.

Coverage of the 1,024 blocks, counted from the committed file:

| Mode | Blocks | Partitions | Rotations | Index selection |
|---|---|---|---|---|
| 0 | 128 | all 16 | — | — |
| 1 | 128 | all 64 | — | — |
| 2 | 128 | all 64 | — | — |
| 3 | 128 | all 64 | — | — |
| 4 | 128 | — | 0, 1, 2, 3 | 0, 1 |
| 5 | 128 | — | 0, 1, 2, 3 | — |
| 6 | 128 | — | — | — |
| 7 | 128 | all 64 | — | — |

Four blocks per mode put the endpoints, p-bits and indices at the extremes
(all zero, all one, and the two checker patterns) while keeping the forced
partition, rotation and index-selection fields. The remaining 512 of the 1,024
are random apart from the mode prefix, so their partition and index bits are
arbitrary. Both upstream decoders produce byte-identical pixels for all 1,024
blocks, so the fixtures cannot hide a difference between them.

Out of tree, a run of 50,000 random valid blocks (6,250 per mode) compared both
Zig decoders with the same two upstream decoders through
`tools/bc7dec-probe.cpp`: `blocks=50000 bad_ref=0 bad_fast=0`. That run is not
committed; the committed fixtures are the 1,024 above.

The fixtures regenerate deterministically: two runs of
`tools/make-bc7dec-fixtures.sh` produce identical SHA-256 sums. No block was
rejected by the reference decoder, which matches upstream: a block with a mode
bit set is always decodable.

## Open

- No divergence was found between the two upstream decoders on any block tried,
  nor between them and either Zig decoder. Nothing is known to differ, so
  nothing is documented as a difference.
- The SIMD paths themselves are not ported: `decodeBlockFast` is the scalar
  arithmetic of `bc7decomp.cpp`, so it has no speed claim over `decodeBlock`.
- `tools/bc7dec-probe.cpp` is a fixture generator only; it is not part of the
  port and is not built by `zig build`.
- `docs/INDEX.md` and `docs/handoffs/README.md` list this page.

## Next

Have the reviewer re-check R09/R17 against
[`../contracts/library.md`](../contracts/library.md) and the two tests in
`src/decode_fast.zig`.
