---
kind: report
---

# Review fixes: what changed, and what now holds it

**Kind:** `report`

## Question

Every finding in
[`2026-11-15-port-review.md`](2026-11-15-port-review.md) was to be fixed or
answered, and the audit continued past that list. This page records the
disposition of R01 to R17, the defects found after them, and the test that now
fails if each one comes back. The review page itself is unchanged.

## Method

Each finding was re-read against the tree at `2403d9d`, reproduced where it was
a defect, fixed, and given a committed fixture or assertion where a fixture can
express it. Contracts and handoffs were corrected where the finding was about a
wrong claim rather than wrong code.

Verification, run from a clean build of the fixed tree:

```bash
zig fmt --check build.zig build.zig.zon src tools/psnr.zig tools/raw-bc7.zig
zig build test
zig build -Doptimize=ReleaseSafe
tools/compare.sh
tools/compare-rdo.sh
tools/cli-checks.sh
```

A KTX2 file was checked with the Khronos `ktx validate` for each of BC1, BC3,
BC4, BC5 and BC7, with and without `--rdo-lambda 1`, for one level and for a
full mip chain over odd dimensions. ImageMagick's independent DDS decode was
compared with `psnr`, as the container contract records.

Fixture regeneration was checked for determinism by hashing every file under
`src/ert/fixtures`, `src/rgbcx/fixtures`, `src/png/fixtures` and
`src/decode_fast/fixtures`, re-running `tools/make-ert-fixtures.sh`,
`tools/make-bc1-fixtures.sh`, `tools/make_png_fixtures.py` and
`tools/make-bc7dec-fixtures.sh`, and re-checking the same sums.

## Result

Findings: all seventeen are fixed. Priority and location are the review's.

| ID | Fix | Locked by |
|---|---|---|
| R01 | `decodePixel` returns `error.BadPalette` when the index is at or past the populated palette length | `src/png/fixtures/bad_palette_index.png` in the malformed-fixture table |
| R02 | The tRNS allocation's `defer` sits directly after its declaration, so every later error path frees it | `bad_trns_crc.png` under `std.testing.allocator`, which fails on the leak |
| R03 | Unknown chunks with the critical bit set are rejected; ancillary chunks are still skipped | `bad_critical_chunk.png` → `error.UnknownCriticalChunk` |
| R04 | IDAT and PLTE before IHDR, a second PLTE, a PLTE after IDAT, non-consecutive IDAT, a non-empty IEND, trailing bytes after IEND, a zero-length palette and a palette past the bit-depth capacity are all rejected | `bad_duplicate_plte.png`, `bad_palette_too_large.png`, plus the existing order fixtures |
| R05 | tRNS is checked for length and colour type: a 2-byte key only for greyscale, 6 bytes only for RGB, a non-empty palette table only for indexed, and never for alpha-bearing types | `bad_trns_grey_short.png`, `bad_trns_rgba.png`, `bad_trns_palette_empty.png` |
| R06 | `averageRegion` resamples by source-area coverage, so an odd trailing row or column contributes by area instead of vanishing | `odd dimensions keep their last row and column in the mip` in `src/image.zig` |
| R07 | `dds.validateChain` checks positive dimensions, level count, per-format payload size and exact halving, and refuses any level after 1x1; both writers and the tool call it before writing | `invalid mip chains are rejected before writing` in `src/dds.zig` |
| R08 | `reduceEntropy` validates zero dimensions, checked block-area multiplication, block size, input length and a lookback that fits `i32` before computing | `invalid arguments are rejected before any work` in `src/ert.zig` |
| R09 | The second decoder, `bc7decomp.cpp`, is ported as `decode_fast.zig` / `decodeBlockFast` | `every generated block matches both upstream BC7 decoders` |
| R10 | `encodeBc1SolidBlock`, `encodeBc1Force`, `encodeBc5Basic` and `encodeBc3WithFlags` join the default total-ordering constants | `the public wrappers compose the same blocks as the internals` in `src/rgbcx.zig` |
| R11 | The contract states that rgbcx tables are global and that re-initializing during encoding is a data race; encode one approximation mode at a time | `docs/contracts/library.md` |
| R12 | The contract documents `std.Thread.spawn` failure and that blocks already written by started workers remain when a later spawn fails | `docs/contracts/library.md` |
| R13 | The contract separates `Settings` (per-format automatic smooth scale) from `Params` (an explicit override) and states the formulas | `docs/contracts/library.md` |
| R14 | The catalog says BC1/BC3/BC4/BC5 are done and exact | `docs/INDEX.md` |
| R15 | ERT fixtures now include BC1 three-colour with transparent black, BC3 at radius 5, and BC5 with a lookback below its 16-byte floor | `mixed_128x64_bc1_3color_*`, `mixed_128x64_bc3_r5_*`, `mixed_128x64_bc5_lb8_*` |
| R16 | BC1 level 19 and basic BC3 with alpha get upstream-parity fixtures | `mixed_128x64_bc1_level19*.bin`, `mixed_128x64_bc3_basic_level0.bin` |
| R17 | 1,024 arbitrary blocks covering every mode, partition, rotation and index-selection value, generated rather than encoder-produced | `src/decode_fast/fixtures/` |

### Defects found past the review

| Defect | Effect | Fix and test |
|---|---|---|
| A first pass removed BC5's 16-byte lookback floor | The floor is upstream's: `rdo_bc_encoder.cpp` raises the window for BC7, BC5 and BC3, and the fixture probe already did. Removing it made the port diverge from the orchestration `applyLevel` claims to port | Floor restored and named once in `lookbackForFormat`; `BC5 raises a lookback below 16 to the upstream floor` asserts the mapping and the fixture. The earlier claim is corrected here rather than left in the changelog |
| The read-failure path formatted its message into the same buffer the writer buffered into | `bc7enc missing.png` panicked with `@memcpy arguments alias` and dumped core instead of exiting 1, which is the one case an error path must not do | The message has its own buffer and goes through `writeStderr`; `tools/cli-checks.sh` drives the binary and asserts the exit code and the stream for every error path |
| `applyLevel` multiplied the block grid in `u32` | A caller passing large dimensions trapped instead of getting `LengthMismatch` | Compared in `u64`; `a block grid whose product overflows u32 is rejected, not trapped` |
| DDS accepted repeated 1x1 levels | A chain that never halves passed validation | `validateChain` rejects any level after a 1x1 base; `extra_after_one` case |
| PNG accepted an empty tRNS for an indexed image | A zero-length palette table is not a valid transparency chunk | Rejected; `bad_trns_palette_empty.png` |
| The tool printed read errors to stdout and created the output before validating the chain | A bad input left a truncated output file behind, with the diagnosis on the wrong stream | Errors go to stderr; the chain is validated before the output is created |
| rgbcx BC5 channel indices and BC4 mode flags were unasserted | A caller could pass channels outside the block's four bytes and read out of bounds in safe builds only | Asserted with the contract's precondition |
| ERT accepted non-finite or negative lambda and smooth scale | NaN and negative values propagated into the cost function | Rejected with `error.InvalidArgument` before any block is touched |
| `--threads` implied all formats were parallel | BC1 to BC5 and the RDO pass are sequential | Help text names the BC7 paths as the threaded ones |
| The tool's help text repeated a truncated `--rdo-smooth-scale` line and ended `--threads` mid-phrase | A reader could not tell the default smooth scale or what `--threads` affects | Both descriptions rewritten in `src/tool.zig` |
| `--bc1-level` rejected 19 | `rgbcx::encode_bc1` supports the hidden exhaustive mode and upstream's tool accepts it as `MAX_LEVEL + 1`, so the port was less capable than the original | Bound raised to `MAX_LEVEL + 1`; the CLI's level-19 output is byte-identical to `mixed_128x64_bc1_level19_3color.bin` |

### Differential audit past the fixtures

Once the fixes were in, the BC1 to BC5 decoders were run against the upstream
rgbcx decoder over uniformly random blocks, which the hand-made fixtures cannot
cover exhaustively:

| Decoder | Blocks |
|---|---|
| BC1, each of ideal, ideal_round4, NVIDIA and AMD | 20,000 |
| BC3, each of the same four approximations | 20,000 |
| BC4 | 20,000 |
| BC5 | 20,000 |

That is 200,000 blocks and 3,200,000 decoded texels; every byte matched. The
upstream side is `tools/decode-probe.cpp`, the same probe the fixtures come
from; the port's side was a throwaway program that decodes a block file with
`src/decode.zig`. The run is not committed, for the same reason as the
50,000-block BC7 run in the decoder handoff: it is a check, not a fixture.
Nothing diverged, so no fixture changed.

### Fixture counts

| Set | Files | Blocks |
|---|---|---|
| ERT | 17 | 8,704 |
| rgbcx BC1/BC3/BC4/BC5 | 43 | — |
| BC7 decoder differential | 3 (one blocks file, two decoded files) | 1,024 |
| PNG, malformed | 11 | — |

## Reading

The fixed set covers every P1 and P2 finding by behaviour, not by comment: each
row above names an assertion that fails when the fix is reverted. R11 and R13
are answered by documentation because the defect was the contract's claim, not
the code; upstream's global table design is kept, and the requirement it
implies is now stated where a caller reads it.

What this does not show:

- The BC7 decoder differential fixtures are generated by a helper in `tools/`,
  which is not part of the port and is not built by `zig build`. The committed
  fixtures are what the test reads.
- The BC1 to BC5 random-block comparison above is out of tree; the committed
  fixtures are the hand-made cases.
- The SIMD paths of `bc7decomp.cpp` are not ported; `decodeBlockFast` is the
  file's scalar arithmetic, so it has no speed claim over `decodeBlock`.
- PNG validation is tested against committed malformed files, not a fuzzer.
  Every error path reachable from the fixture table is covered; an input that
  passes the table but exercises a combination the table does not name is not.
  The mutation sweep in `src/png.zig` closes the crash half of that gap with a
  fixed seed and a bounded dimension range, so it is repeatable rather than a
  claim of exhaustive fuzzing.
