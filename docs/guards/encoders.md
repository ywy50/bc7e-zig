---
kind: guard
---

# Changing an encoder

**Kind:** `guard`

The files: `src/bc7e.zig`, `src/bc7enc.zig`, `src/rgbcx.zig`, `src/ert.zig`,
and `src/tool.zig` where the options reach them. Read this before changing any
of their bytes, parameters or defaults.

## Rules, and where each is written

| Rule | Owner |
|---|---|
| Match upstream's bytes by default; keep a difference only when a measurement shows it is better, document it with that measurement and pin it with a test; an unmeasured or equal difference is changed back to upstream | [`../../AGENTS.md`](../../AGENTS.md), order 2 |
| Exactness is measured against ISPC `--target=sse2` without fast-math, not the AVX2 default | [decision 0003](../decisions/0003-exactness-target.md) |
| A change to block bytes is a quality change: changelog entry, measured against the previous commit | [`../contracts/library.md`](../contracts/library.md), Stability |
| `rgbcx`'s tables are global; initialise the approximation once before any worker, and never re-initialise during encoding | [`../contracts/library.md`](../contracts/library.md), Initialisation |
| Forced selectors are 0..3 for BC1 and 0..7 for BC4/BC5, asserted in safe builds | [`../contracts/library.md`](../contracts/library.md), BC1-BC5 |
| The BC4 mode flags keep upstream's values — 8-value is bit 0, 6-value is bit 1 — so a single-mode caller gets the order it names | [`../contracts/library.md`](../contracts/library.md), BC1-BC5 |
| The HQ search radius is clamped to 255, which already reaches every endpoint | [`../contracts/library.md`](../contracts/library.md), BC1-BC5 |
| `uber_level` above the documented maximum behaves as the maximum | [`../contracts/library.md`](../contracts/library.md), Scalar BC7 |
| Reduced entropy turns the mode 1/7 filterbank off, and the tool passes `has_alpha` false because upstream's `m_has_alpha` is never assigned | [`../contracts/library.md`](../contracts/library.md), Scalar BC7 |
| A weight that upstream leaves undefined (negative, non-finite) behaves neutrally; a product that would overflow saturates | [`../contracts/library.md`](../contracts/library.md), Scalar BC7 |
| ERT's colour-weight sum wraps in `u32`, exactly as upstream's does | [`../contracts/library.md`](../contracts/library.md), ERT |
| Each weighted term `weights[i] * d * d` and a texel's sum of them are `u32` arithmetic upstream, so a large weight wraps rather than widening | [`../contracts/library.md`](../contracts/library.md), ERT |
| `Bc1Settings`' three-colour and transparent-black flags default on, upstream's `rdo_bc_params` values; the tool passes its own | [`../contracts/library.md`](../contracts/library.md), ERT |
| A block payload past 2^31-1 blocks is refused as `TooManyBlocks` instead of trapping on the pass's `int` casts | [`../contracts/library.md`](../contracts/library.md), ERT |
| ERT scores in linear RGB, so the tool clears BC7's perceptual flag whenever the lambda is above zero, before either encoder's parameters | [`../contracts/library.md`](../contracts/library.md), ERT |
| An RDO option outside upstream's clamp range is rejected rather than silently clamped, so the run uses the value that was asked for | [`../tuning/encoders.md`](../tuning/encoders.md) |
| ERT scores BC4 on red and BC5 on red and green regardless of the encoder's channels, as upstream's pass does | [`../contracts/library.md`](../contracts/library.md), ERT |
| `Bc1Settings.approx` sets RDO's scoring decode; `rgbcx.init` sets the encoder's tables, and the tool passes the same value to both | [`../contracts/library.md`](../contracts/library.md), ERT |
| The BC1 approximation is shared state, so the tool selects it before any encoding; the encoders build the ideal tables themselves if nothing has been initialised, where upstream reads zeroed tables | [`../contracts/library.md`](../contracts/library.md), Initialisation |
| A worker count is capped at four times the CPU count and at the block count, so a mistyped `--threads` cannot decide how many threads spawn | [`../contracts/library.md`](../contracts/library.md), Threading |
| A parameter set that enables no mode a block needs falls back to mode 6, including a mode switched off twice (mode 1 without a partition scan, a rotation or index mask of zero) | [`../contracts/library.md`](../contracts/library.md), Errors (both BC7 encoders) |
| A forced BC7 selector must be below the mode's selector count; the port asserts the 0..15 range that keeps its table index in bounds | [`../contracts/library.md`](../contracts/library.md), Scalar BC7 |
| bc7e's mode 7 endpoint table keeps upstream's running minimum across the p-bit pairs, and its alpha error term wraps in `u32` | [`../contracts/library.md`](../contracts/library.md), bc7e `Params` |
| A mode 3 cell packed as one colour or through the average path keeps zero p-bits, because upstream reads those fields uninitialised; the port's choice is deterministic and stated | [`../contracts/library.md`](../contracts/library.md), bc7e `Params` |

## bc7e's vector loops

`src/bc7e.zig` runs its texel loops across lanes, and every kernel must write
the bytes the scalar loop wrote. Before changing one:

| Rule | Owner |
|---|---|
| A lane computes what upstream's scalar loop computes for that texel, operation for operation in the same order; no fused multiply-add, no `@setFloatMode` | [decision 0008](../decisions/0008-bc7e-kernels.md) |
| A float sum over texels stays in texel order. It may be reduced across lanes only where every term and partial sum is a whole number below 2^24, which `sumIsExact` decides | `sumIsExact` in `src/bc7e.zig` |
| A lane past the cell's texel count is computed and never read; in an ordered sum it adds zero | `evaluateLanes` in `src/bc7e.zig` |
| An endpoint pair is skipped only within one `colorCellCompression` call, where the best error only falls | `Seen` in `src/bc7e.zig` |
| A selector set is skipped only within one `colorCellCompression` call, and only because every trial of a call searches p-bits the same way | `TriedSelectors` in `src/bc7e.zig` |
| An alpha window is skipped only when the best alpha error is zero, since a candidate must be strictly smaller to replace it | `handleAlphaBlockMode4` and `handleAlphaBlockMode5` in `src/bc7e.zig` |
| In the partition estimate a lane is a partition; a subset's float sum still runs over its texels in block order | `partitionEstimates` in `src/bc7e.zig` |
| Which worker encodes a block must not matter: a block's bytes depend on its texels and the parameters only | [`../contracts/library.md`](../contracts/library.md), Threading |
| The parameter structs stay `extern`, because each kernel is a separate compilation | [`../contracts/library.md`](../contracts/library.md), Guarantees |
| The golden digests and squared errors change only with a changelog entry and a comparison against the SSE2 reference | [`../cookbook/testing.md`](../cookbook/testing.md) |

## Why this page exists

Every rule above was learned from a defect: a trap on a public parameter, a
widened computation that broke parity on an input upstream defines, a floor that
was removed and had to be restored, or a quirk that looked like a bug. The
record of each is in the reports, newest last:

- [`../reports/2026-11-15-port-review-fixes.md`](../reports/2026-11-15-port-review-fixes.md)
- [`../reports/2026-11-15-port-review-2-fixes.md`](../reports/2026-11-15-port-review-2-fixes.md)
- [`../reports/2026-11-15-port-review-3-fixes.md`](../reports/2026-11-15-port-review-3-fixes.md)
- [`../reports/2026-11-15-bc45-mode-flags.md`](../reports/2026-11-15-bc45-mode-flags.md)
- [`../reports/2026-11-15-rdo-perceptual-metric.md`](../reports/2026-11-15-rdo-perceptual-metric.md)
- [`../reports/2026-11-15-reduced-entropy-wiring.md`](../reports/2026-11-15-reduced-entropy-wiring.md)

## Before you say done

```bash
zig build test
tools/determinism-check.sh
tools/compare.sh
tools/compare-bc45.sh
tools/compare-scalar.sh
tools/fuzz-compare.sh
tools/compare-rdo.sh
```

The first runs every committed exactness fixture and the golden digests; the
second repeats it built for each x86-64 level and for ARM64; the next four compare the
bc7e, BC3/BC4/BC5, scalar and random-image surfaces with the SSE2 reference;
the last compares the CLI's RDO payload with upstream's for every format and
option surface. A change that
breaks a rule above fails one of them, and a change that legitimately moves the
bytes means regenerating the fixtures with the scripts named in
[`../cookbook/testing.md`](../cookbook/testing.md) and saying why.
