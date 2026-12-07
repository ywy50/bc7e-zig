---
kind: report
---

# Port review, third audit

**Kind:** `report`

## Verdict

Reviewed commit: `f5b49ea`, on 2026-11-15. The working tree was clean at the
start. This report is the current audit; the first two reviews remain
historical evidence.

The six implementation areas remain present, and all three findings from the
second review are addressed. The large ERT weight sum is widened, DDS checks
its 32-bit linear-size field before writing, and PNG checks PLTE/tRNS order
and chunk-name syntax. Additional rgbcx wrapper oracles now cover the surface
that the previous review identified as tested only through composition.

Fresh unit tests, CLI checks and upstream comparisons pass. This audit found
one reproduced scalar-parameter crash and one upstream-fidelity/documentation
issue in the large-weight ERT extension. Neither was observed with the CLI's
ordinary parameter values. This is a targeted follow-up source audit and
verification run, not proof of exhaustive parity over every public argument.

## T01 — Scalar BC7 mode-error scaling still traps for a finite weight

**Priority: P2. Reproduced.** Location: `src/bc7enc.zig:2444`,
`handleOpaqueBlock`; related conversions occur in the alpha path and the
mode 1/5/7 comparisons.

The recent weight fixes protect integer channel weights and the uber selector
window. The public floating-point mode-error weights still multiply an error
and immediately convert it to u64 without checking representability.

A focused test used `Params.initLinear()`, `mode_mask = 1 << 6`, and
`mode6_error_weight = 1.0e30`. Its sixteen opaque pixels were generated for
indices i=0..15 as RGBA `(17*i, (73*i)%256, (31*i)%256, 255)`. Calling
`compressBlock` aborted with:

> integer part of floating point value out of bounds

The stack identifies the `@intFromFloat` assigning `best_err` at line 2444.
The reproduction ran through `zig test` with a filter selecting only that
case. Its temporary source was removed after execution.

The weight is finite and positive. The library contract lists these fields
but states no range that excludes it. There is no error-return path from
`compressBlock` for invalid parameters. In unchecked builds, the conversion
instead invokes illegal behavior.

Define the accepted range and enforcement policy for all floating-point
parameter fields. If large finite weights are supported, centralize a bounded
error-scaling conversion and preserve existing upstream arithmetic for normal
values. Otherwise state the precondition and assert it at the public boundary.
Cover opaque and alpha paths and all mode-error weights; do not infer that
fixing the reproduced mode-6 site fixes every conversion. Non-finite and
negative field values need an explicit policy too; they were not separately
reproduced in this run.

This is a public-library robustness/contract issue. It does not establish a
mismatch on an upstream-supported parameter set, and the CLI does not expose
this floating-point field.

## T02 — ERT's large-weight extension misstates upstream semantics

**Priority: P2 for parity scope; P3 for the explanation. Source-confirmed.**
Locations: `src/ert.zig:359` and
[the second fixes report](2026-11-15-port-review-2-fixes.md), F01 explanation.
Pinned upstream location: `vendor/bc7enc_rdo/ert.cpp:298`.

Upstream declares `total_color_weight` as `uint32_t` and sums four uint32_t
weights. C++ unsigned overflow is modular, rather than undefined. For example,
weights `{ 4294967295, 2, 0, 0 }` produce an upstream total of 1, pass its
nonzero assertion, and normalize by 1. The current Zig implementation sums
in u64 and normalizes by 4294967297. Its cost calculation therefore differs
for a parameter set on which the upstream sum is defined and nonzero.

The widened implementation is a reasonable robustness choice, but the
explanation that upstream is undefined does not justify a parity guarantee.
The first review and second review also repeated the incorrect premise;
this report corrects that earlier assessment. The fixes report's claim that
the reciprocal is exact through 2^32-1 should also distinguish preservation
of upstream f32 arithmetic from mathematical exactness: conversion to f32 and
reciprocal rounding are not exact over that whole range.

Choose and document the intended boundary. Either preserve upstream modular
normalization wherever its assertion succeeds, reject sums above a declared
limit, or explicitly record widened normalization as a deliberate extension
outside the exactness contract. The repo's standing order makes this a parity
decision, not an incidental implementation detail. Correct the source comment
and owning contract together, and add a test for a wrapping nonzero sum.

No changed output block was demonstrated for this edge case: the directly
confirmed difference is the normalization arithmetic. Ordinary weights and the
existing RDO fixtures remain exact in this run.

## Verification

All commands ran from the repository root against the reviewed implementation.
Zig cache writes were allowed through elevated execution. Tests did not require
changes to production source; the focused crash reproduction was temporary.

| Command | Coverage / input | Result |
|---|---|---|
| `zig fmt --check build.zig build.zig.zon src` | Build and source formatting | Passed |
| `zig build test` | Current committed test suite | Passed, exit 0 |
| `zig build -Doptimize=ReleaseFast` | Native release build | Passed |
| `bash tools/cli-checks.sh` | Eight failing-input cases, three successful paths | Passed, failures=0 |
| `bash tools/compare.sh` | Four generated images, seven bc7e presets, both metrics | 56 comparisons passed, failures=0 |
| `bash tools/compare-rdo.sh` | Mixed 128x64 and rose 70x46 images, BC1/3/4/5/7 | Ten comparisons passed, failures=0 |
| Focused scalar test described in T01 | One mode-6 opaque block, large finite error weight | Aborted, confirming T01 |

The RDO comparison script builds ReleaseSafe and uses the existing local SSE2
upstream reference. This audit did not rebuild that reference, regenerate
fixtures, rerun the prior out-of-tree random decoder audits, independently
validate containers, measure throughput, or execute the release target matrix.
The format/image comparisons do not cover every scalar/bc7e/reduced-entropy
combination or every RDO setting.

## Completeness assessment

No new missing roadmap module or ordinary encoder-byte mismatch was found.
Both BC7 decoders, the rgbcx wrapper additions and their independent fixtures
are present. PNG/container scope and sequential ERT are unchanged deliberate
choices. SIMD acceleration and concurrent rgbcx approximation reconfiguration
remain outside the implemented guarantees.

The newly exposed boundary is parameter validity: recent tests support large
integer weights, while the floating-point fields have neither equivalent
bounds nor an explicit validity contract. Resolve T01 and clarify T02 before
claiming total behavior across the public parameter surface. Finite upstream
comparisons continue to support the ordinary encoder paths; they do not prove
that all input blocks and parameter combinations are exact.
