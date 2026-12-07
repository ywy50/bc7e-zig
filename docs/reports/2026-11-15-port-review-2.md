---
kind: report
---

# Port review, second audit

**Kind:** `report`

## Verdict and scope

Reviewed commit: `55e3adc`, on 2026-11-15. The working tree was clean at the
start. This report supersedes the first review's current-status assessment;
the earlier report remains a historical record.

The six roadmap areas are implemented. The earlier seventeen findings have
been addressed in code, tests or explicit contracts, as recorded in
[the fixes report](2026-11-15-port-review-fixes.md). In particular, both BC7
decoders now exist, the missing rgbcx wrappers exist, and the PNG, mip and
container fixes are present. R11 remains a documented global-state
precondition, not a race eliminated by synchronization.

Fresh tests and upstream comparisons passed. This audit found one reproduced
public-library crash and two additional validation issues by source inspection.
None demonstrates a mismatch in the ordinary CLI encoder output.

## F01 — ERT colour-weight sum can overflow before validation

**Priority: P1. Reproduced.** Location: `src/ert.zig:359`, `reduceEntropy`.

`Params.color_weights` accepts four u32 values. Their sum is computed in u32
before checking for zero. Weights `{ 4294967295, 1, 0, 0 }` panic with integer
overflow in a safe build, even for one valid 4x4 block. The public contract
requires unused channels to have zero weights but places no smaller bound on
used weights. It promises false for out-of-range arguments.

The focused reproduction called `reduceEntropy` with a 16-byte zero block,
16 zero RGBA texels, stride/size 16, dimensions 4x4, four components, default
parameters except those weights, and a callback filling 16 zero RGBA texels
and returning true. It ran through `zig test` with a filter selecting only the
reproduction. The process aborted at the sum above, before invoking the
callback. The temporary reproduction source was removed after the check.

In unchecked builds the sum can wrap to zero and reject the call, or wrap to a
nonzero value and produce the wrong error normalization. Accumulate in u64,
then either normalize with that value or reject a sum outside a documented
range. Add regression cases both at and above the u32 boundary.

## F02 — DDS validates payload sizes wider than its header can represent

**Priority: P2. Source-confirmed; large allocation not attempted.** Locations:
`src/dds.zig`, `validateChain` and `write`.

The validator accepts dimensions through 2^24 and compares block lengths in
usize. The writer later casts the largest level's byte size to u32 for
`dwPitchOrLinearSize` without validating that it fits. A BC7 level of
65536x65536 has a 4,294,967,296-byte payload: valid under `validateChain` on a
64-bit target, but unrepresentable by that cast. Writing it traps in a safe
build. The common validator is also used for KTX2, whose level-size fields
have a different width, so the DDS-specific bound belongs in the DDS writer.

Reject an unrepresentable linear size before writing anything, or implement
and document another valid header policy. Test the boundary through a size
validation helper so the regression needs no multi-gigabyte allocation.
The public `levelSize` helper also uses unchecked usize addition/multiplication;
its acceptable dimension range should be explicit if it remains a raw helper.

## F03 — PNG optional PLTE can follow tRNS in truecolour input

**Priority: P2. Source-confirmed; no generated reproduction run.** Location:
`src/png.zig`, PLTE branch in `decode`.

The PLTE branch rejects an earlier IDAT or PLTE, but does not reject
`have_trns`. For truecolour input, tRNS can therefore precede the optional
PLTE and both chunks are accepted. Indexed input already requires PLTE
before tRNS. Extend the existing ordering checks to the truecolour case and
retain a CRC-valid regression with IHDR, RGB tRNS, PLTE, IDAT and IEND.

Chunk-name syntax is also not validated: the unknown-chunk branch checks only
the first byte's critical bit. Non-letter names and names with the reserved
third-byte bit set can be treated as ordinary ancillary chunks. Record the
intended strictness and test it rather than implying complete structural PNG
validation from the current malformed-fixture set.

## Fresh verification

All commands ran from the repository root against the reviewed implementation.
The shell required elevated execution to allow the installed Zig toolchain to
write its cache; the first audit's cache failure did not recur that way.

| Command | Input / coverage | Result |
|---|---|---|
| `zig fmt --check build.zig build.zig.zon src` | Build files and library/tool source | Passed |
| `zig build test` | Committed unit, parity, malformed-input and differential fixtures | Passed, exit 0 |
| `zig build -Doptimize=ReleaseFast` | Native CLI/library build | Passed |
| `bash tools/cli-checks.sh` | Eight error cases and three successful CLI paths | Passed, failures=0 |
| `bash tools/compare.sh` | Four generated images, seven bc7e presets, two metrics: 56 comparisons | Passed, failures=0 |
| `bash tools/compare-rdo.sh` | Mixed 128x64 fixture and 70x46 rose image; BC1/3/4/5/7: ten comparisons | Passed, failures=0 |
| Focused ERT large-weight reproduction | One 4x4 block, overflowing colour-weight sum | Aborted with integer overflow, confirming F01 |

The comparison scripts use the existing local SSE2 upstream reference.
`compare-rdo.sh` also builds the port in ReleaseSafe. Its comparisons exercise
its selected BC7 path; ten format/image comparisons are not evidence of
exhaustive scalar/bc7e and reduced-entropy combinations.

## Remaining completeness and evidence limits

Scalar-first encoding, scalar arithmetic for the second BC7 decoder,
sequential ERT, PNG input, DDS/KTX2 output, and exclusion of BC6H/lodepng/miniz
remain explicit scope choices. BC1 through BC5 encoding is sequential.
Concurrent rgbcx approximation-mode reinitialization and encoding remains
unsupported by contract.

The first report's missing differential/ERT/level-19 fixtures now exist.
The new wrapper tests establish composition, but are not independent upstream
oracles for every wrapper parameter. The retained random decoder audits are
prior evidence; they were not rerun during this audit.

This run did not regenerate all fixtures, rebuild the upstream reference,
run an independent container validator, run sanitizers or an extended fuzzer,
measure current throughput/quality, or cross-compile the release matrix.
No new core encoder byte mismatch was observed. Passing these finite cases
does not prove that every legal block and every public parameter combination
matches upstream.

## Follow-up

Fix F01 first and add its boundary regressions. Add a DDS-specific size check
for F02. Tighten and test the remaining PNG ordering and chunk-name rules in
F03. Keep these findings separate from the resolved first-review list.
