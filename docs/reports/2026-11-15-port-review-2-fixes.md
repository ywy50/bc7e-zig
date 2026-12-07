---
kind: report
---

# Second review fixes: dispositions and evidence

**Kind:** `report`

## Question

[`2026-11-15-port-review-2.md`](2026-11-15-port-review-2.md) reported three
findings in `src/ert.zig`, `src/dds.zig` and `src/png.zig`. This page records
what changed for each, and what now fails if one comes back. The review itself
is unchanged.

## Method

Each finding was reproduced or re-read against the tree, fixed, and given a
test that fails when the fix is reverted. Documentation was added where the
finding was about an undocumented guarantee.

Verification, on the fixed tree:

```bash
zig fmt --check build.zig build.zig.zon src
zig build test
zig build -Doptimize=ReleaseSafe
tools/cli-checks.sh
tools/compare.sh
tools/compare-rdo.sh
```

## Result

| ID | Disposition |
|---|---|
| F01 | The colour-weight sum wraps in `u32`, as upstream's `uint32_t` sum does, and a wrapped zero is rejected. `colour weights wrap like upstream's uint32 sum` checks the sets that wrap to zero (rejected) and the sets that wrap to a small nonzero total (accepted), including the third review's `{max, 2, 0, 0}`. |
| F02 | `linearSizeFits(format, width, height)` states the DDS-specific rule, `write` returns `error.LevelTooLarge` before emitting a byte, and the tool applies the same check before creating the output file. `levelSize` documents its unchecked multiplication and its `max_dimension` bound, which `validateChain` now names instead of repeating `1 << 24`. `the DDS linear size must fit its 32-bit header field` tests 65536x65536 BC7 (2^32 bytes, refused), the same grid in BC1 (accepted), 131072x65536 BC1 (refused), 32768x32768 BC7 (accepted), zero and oversized dimensions, and the size arithmetic. |
| F03 | `PLTE` is rejected after `tRNS` for every colour type, and chunk types are validated as four ASCII letters with the reserved bit clear (`BadChunkType`). Three committed fixtures cover the new rules: `bad_plte_after_trns.png`, `bad_chunk_name.png`, `bad_chunk_reserved_bit.png`. The rules themselves are now written down in [`../contracts/png-input.md`](../contracts/png-input.md), which also states what the reader does not check, so the malformed-fixture set no longer stands in for "structural PNG validation". |

### F01, the sum and its normalisation

The first fix summed the weights in `u64` on the premise that upstream's
`uint32_t` sum was undefined. It is not: C++ unsigned overflow is modular, so
`{maxInt, 2, 0, 0}` totals 1 upstream and normalises by 1, while the `u64`
version normalised by 2^32+1 — a divergence on a parameter set upstream
defines. The third review caught this. `reduceEntropy` now sums with wrapping
`+%` in `u32` and rejects a wrapped zero, exactly as `ert.cpp` does; the
reciprocal is upstream's `f32` value, so it is rounded rather than
mathematically exact. The test pins the wrapping cases.

### F02, why the bound belongs in the DDS writer

`validateChain` is shared with KTX2, whose level index carries 64-bit sizes; a
bound there would reject files KTX2 can describe. The DDS header has only
`dwPitchOrLinearSize`, 32 bits. The helper keeps the rule testable without a
multi-gigabyte allocation, and the writer checks it before its first write.

### F03, what is now specified

The PNG reader accepts the five colour types at their legal depths, both
interlace modes, all five filters, a single `PLTE` before `IDAT` and before
`tRNS`, a type-appropriate `tRNS`, consecutive `IDAT` and a final empty `IEND`
with nothing after it. Chunk types must be four letters with the reserved bit
clear; unknown critical chunks are rejected and unknown ancillary chunks are
skipped uninterpreted, including colour management and APNG control chunks.
The page lists every rejection with its error name, and what the reader
deliberately does not check (ancillary payloads, unused palette entries, and
anything a rule above does not name).

### Defects found past the review

Chasing the same class — a public parameter that traps in a safe build —
turned up two more in the encoders:

| Defect | Effect | Fix and test |
|---|---|---|
| `encodeBc4Hq` cast its `search_rad` to `i32` unchecked | A radius above 2^31-1 trapped in the cast, and any radius that large made the candidate loop effectively unbounded. A radius of 255 already reaches every endpoint, so larger requests cannot add a candidate | The radius is clamped to 255; `an oversized BC4 search radius is clamped, not trapped` requires the same block and error as a radius-255 call for a `u32`-sized request. `encodeBc5Hq` and `encodeBc3` pass through the same clamp, which the contract states |
| The scalar BC7 encoder's perceptual weight scaling used a checked float-to-int, and its error accumulators used checked `+=` where upstream's unsigned arithmetic is modular | Weights at or near u32's limit trapped in the weight scale, and again in `estimatePartition` and the mode 1/7 estimates where a negative term is encoded in a 64-bit value. The partition weight also cast an out-of-range product | The scale saturates at u32's limit, the estimate accumulators add with `+%`, and the low-frequency scaling clamps at 0 and the 64-bit limit. `large perceptual weights saturate instead of trapping` encodes with the default weights, a set landing exactly on 2^32, and all four at the limit; `large weights do not overflow the error accumulators` does the same for bc7e |
| Both encoders cast `uber_level` to a signed window width without a bound | A `u32`-sized uber level trapped in the cast, and a merely large one made the selector-window scan unbounded | Both cap the window at the documented maximum (4), as upstream's command line clamps its option; the same two tests set `uber_level` to `u32`'s limit |

Both were reachable only through a public argument outside anything the tool
passes, and neither changed any encoder byte: the ordinary paths never wrap,
so the fixture comparisons are unchanged.

### Wrapper oracles

The review noted that the rgbcx wrapper tests established composition only.
Five wrappers now have independent upstream oracles, written by
`tools/make-wrapper-fixtures.sh` through `tools/wrapper-probe.cpp` and compared
block for block over the 128x64 fixture's 512 blocks:

| Wrapper | Upstream call |
|---|---|
| `encodeBc1Force` | `encode_bc1(level 18, three-colour and transparent black, forced selectors)` |
| `encodeBc1SolidBlock` | `encode_bc1_solid_block` from each block's first texel |
| `encodeBc3WithFlags` | `encode_bc3(flags, total orderings)` |
| `encodeBc4Hq` with forced selectors | `encode_bc4_hq(radius 5, both modes, forced selectors)` |
| `encodeBc5Basic` | `encode_bc5(red, green)` |

Writing them surfaced a rule the port had not stated: upstream asserts a
forced BC1 selector is at most 3, because the field is two bits. The port now
asserts the BC1 and BC4 forced-selector ranges in safe builds and states both
in the contract.

## Reading

All three findings are answered by behaviour that a test pins, not by a
comment. F01 was a reproduced panic in a public function; F02 was a trap
reachable only through a caller large enough that the header could not
describe it; F03 was an ordering hole plus an unrecorded strictness boundary.

What the new tests do not show:

- F02's rejection is tested through the size helper, not by writing a 4 GiB
  level. The writer's call to the helper is three lines below its chain check
  and is exercised by every other writer test.
- F03's fixtures are generated by `tools/make_png_fixtures.py`, so a malformed
  file cannot rot independently of the script; the script itself is the thing
  to read when a new rule is added.
- The radius and weight fixes are total-function guarantees: for every argument
  upstream defines, the bytes are unchanged, and the committed exactness
  fixtures still pass. They bound work and remove traps; they do not add
  quality.
- The chunk-name rule makes the reader stricter than the first review's
  behaviour. Files with a non-letter name or a set reserved bit are invalid
  PNG per the specification and are now refused; no real encoder produces
  them, and ImageMagick's output still decodes.
