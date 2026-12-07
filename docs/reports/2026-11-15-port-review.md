---
kind: report
---

# Port completeness and correctness review

**Kind:** `report`

This file is the 2026-11-15 audit record. It is not a standing review. An
agent is loaded with it only because the name ends in `-review.md`.

Your goal is to stop. Print `RESULT: skipped (historical report, not a prompt)`
and change nothing. The live prompt is
[`../reviews/port-review.md`](../reviews/port-review.md). The table below is
retained evidence, not a work list.

## Scope and conclusion

Reviewed tree: `51df1c72802d2e2f4ab72d3d873dad437c3f4746`, on 2026-11-15.
This is a source audit of the public surface, input/output plumbing, roadmap,
and retained parity evidence. It is not proof that every possible encoder
input matches upstream. Findings below distinguish directly visible defects,
missing public surface, and verification gaps; no claim of exhaustive bug
absence is made.

All six implementation areas exist: bc7e, decoders, PNG/container CLI,
rgbcx, scalar BC7, and ERT. The handoffs retain substantial exactness evidence.
Nevertheless, the repository should not describe completeness as unconditional:
the second BC7 decoder and portions of the upstream rgbcx API are absent,
and malformed-input handling has concrete defects.

## Findings

Priority: P1 can crash or consume undefined data; P2 affects correctness,
completeness or guarantees; P3 affects documentation or retained evidence.
These findings were established by source inspection unless stated otherwise.
Do not apply a row. Each resolution is what that audit recommended; a later
commit may already have landed it. Change nothing in this pass.

| ID | Priority | Location | Finding, impact and recommended resolution |
|---|---|---|---|
| R01 | P1 | `src/png.zig`, `decodePixel`, palette branch | `palette[index]` is read without checking `index < palette_len`. The caller passes only the populated palette slice. A CRC-valid PNG with a one-entry palette and pixel index 1 triggers a bounds failure in safe builds and an invalid read in unchecked builds. Return `BadPalette` for an out-of-range index; add a malformed indexed PNG regression. |
| R02 | P2 | `src/png.zig`, chunk loop and subsequent transparency defer | Allocated `tRNS` storage receives its cleanup defer only after the chunk loop. A later bad CRC, truncated chunk, duplicate/bad header or allocation error exits before that defer. Move cleanup immediately after declaring `trns`; test with the testing allocator and a valid tRNS followed by a bad chunk. |
| R03 | P2 | `src/png.zig`, chunk dispatch | Unknown critical chunks are silently ignored. This allows decoding files whose required semantics are unknown. Reject unrecognized critical chunks; retain the ability to skip ancillary chunks. |
| R04 | P2 | `src/png.zig`, chunk dispatch | Chunk ordering and structural validation are incomplete: IDAT/PLTE can precede IHDR; repeated PLTE and nonconsecutive IDAT are accepted; IEND need not be empty. Palette length can be zero or exceed the indexed bit-depth capacity. Validate the chunk state machine and palette constraints. |
| R05 | P2 | `src/png.zig`, tRNS handling | Transparency payload length and colour-type compatibility are unchecked. Short grayscale/RGB keys are silently ignored; indexed transparency can exceed the palette; tRNS is accepted with alpha-bearing colour types. Validate payloads against the header and palette. |
| R06 | P2 | `src/image.zig`, `generateMips` | Odd trailing rows/columns never contribute to the next mip: a 3x1 image averages only x=0 and x=1, discarding x=2. A bright last column can disappear completely. Specify a coverage-preserving resampling policy and test odd dimensions with distinct edge values. This is a tool quality issue, not an encoder-byte parity finding. |
| R07 | P2 | `src/dds.zig`, `write`; `src/ktx2.zig`, `write` | Writers check payload size independently for each supplied level but do not validate the mip progression, positive dimensions or maximum mip count implied by the base dimensions. For example, a base 8x8 followed by an 8x8 level is accepted. Public callers can produce inconsistent containers. Validate dimensions and chain before writing any bytes. |
| R08 | P2 | `src/ert.zig`, `reduceEntropy` argument validation | The promised false-on-invalid-arguments behavior is incomplete. `block_width * block_height` is computed as u32 before checking its range; large dimensions can trap first. Zero dimensions are accepted. `lookback_window_size / stride` is cast to i32 without a range check. Use checked arithmetic and validate zero/range cases before computations. |
| R09 | P2 | `src/decode.zig`; roadmap step 2 | Only one BC7 decode implementation is exposed. The roadmap explicitly requests both upstream BC7 decoders. Decide whether to port the second implementation or revise the scope with an explicit decision; record cross-decoder differential evidence. |
| R10 | P2 | `src/rgbcx.zig`; upstream `rgbcx.h` | Public-surface parity is partial. No public solid-BC1 helper or basic BC5 wrapper mirrors `encode_bc1_solid_block` / `encode_bc5`; the high-level BC1 wrapper omits upstream's optional forced selectors, although the low-level wrapper has them. BC3's flags/orderings overload is absent. These are API completeness gaps, not evidence that the existing paths encode incorrectly. Inventory every header entry and document intentional adaptations or provide wrappers. |
| R11 | P2 | `src/rgbcx.zig`, `init` and encoding | Changing approximation mode rebuilds shared global tables under a mutex, while encoding reads those tables without holding that mutex. Concurrent reinitialization and encoding can race. This follows upstream's global-state model, but the port must document a no-reconfiguration-during-encoding requirement or use immutable per-mode state. |
| R12 | P3 | `docs/contracts/library.md`, threading/errors | The contract says threaded errors are only allocation failures and misuse, but `std.Thread.spawn` errors propagate from both BC7 threaded encoders. Document resource/thread-creation failures and that workers already started can modify output before failure. |
| R13 | P3 | `docs/contracts/library.md`, ERT Settings | The contract states smooth scale is always explicit and the tool always supplies a value. The step-6 handoff and parser implement an optional custom override and automatic per-format formulas. Update the contract to describe actual defaults and distinguish Settings from Params. |
| R14 | P3 | `docs/INDEX.md`, step-4 catalog entry | Catalog still describes BC1/BC3 as open although the step-4 handoff records completed encoders and fixtures. Update its status description. |
| R15 | P3 | step-6 handoff, Open; `src/ert.zig` tests | Retained ERT fixtures omit BC1 three-colour/transparent-black configurations and tool-default BC3/BC5 radius-5 combinations. One-off CLI comparison evidence exists, but regressions in these paths are not locked down by those fixtures. Commit representative exactness fixtures. |
| R16 | P3 | step-4 handoff, Open | No fixture covers hidden BC1 level 19 or basic BC3 alpha encoding. Either preserve these supported paths with upstream parity tests or explicitly exclude them from the parity claim. |
| R17 | P3 | decoder tests | BC7 coverage is primarily encoder-produced blocks plus a solid block and zero rejection. That does not establish parity over legal blocks the encoders do not normally emit. Add deterministic arbitrary-block differential coverage against both upstream decoders, including all modes, rotations and index-selection configurations. |

## Completeness boundaries

PNG-only input, DDS/KTX2 output, CPU scalar encoding before SIMD, and omission
of BC6H, lodepng and miniz are explicit project decisions rather than missing
port features. Sequential ERT deliberately preserves upstream `-zt` bytes;
upstream's thread-chunk-dependent output is not the exactness target. BC1/BC3
encoding remains single-threaded, as recorded in the step-4 handoff; this is a
performance limitation, not a demonstrated byte defect.

The existing fixture tests cover all bc7e presets/metrics and BC1 quality
levels, scalar BC7, BC4/BC5 and ERT configurations. Finite fixture coverage
cannot establish parity for every parameter combination. No new arithmetic
mismatch in the core encoder algorithms was demonstrated in this review.

## Verification and limits

Ran from the repository root:

```bash
zig fmt --check build.zig build.zig.zon src
```

Passed with exit status 0.

Attempted the required tests:

```bash
zig build test
```

The command exits 2 before compilation with
`error: checking cache failed: manifest_create ReadOnlyFileSystem`.
Retrying with both local and global cache directories under `/tmp` produced
the same failure. Consequently this review does not assert a fresh test pass,
release build pass, reproduced parity measurements or executed malformed-PNG
reproductions. Handoff measurements cited above are retained prior evidence.

The review did not rerun upstream fixture generation, independent KTX
validation, release cross-compilation or randomized differential testing.
Those remain verification work, not confirmed implementation failures.

## Recommended order

Recorded on 2026-11-15, and not a work list: palette indexing and PNG cleanup,
then parser state validation and ERT argument checks, then container inputs
and the odd-size mip filter, then decoder and API scope, contracts, and
differential coverage. Do not apply this order.
