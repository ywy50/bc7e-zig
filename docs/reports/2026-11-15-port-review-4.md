---
kind: report
---

# Port review, fourth audit

**Kind:** `report`

## Verdict

Reviewed commit: `e058a6c`, on 2026-11-15, after the requested 25-minute wait.
The working tree was clean when the audit began. No new confirmed defect or
missing in-scope module was found in this follow-up audit. All verification
commands below passed. This verdict describes the reviewed tree and the
checks actually run; it is not a proof over every possible input.

## Method

Followed [the port review procedure](../reviews/port-review.md): checked the
latest fixes against implementation, reviewed public-parameter arithmetic,
container boundaries, PNG chunk handling, decoder entry points, and CLI/RDO
option propagation, and ran the current verification commands. Read the new
[scope decision](../decisions/0006-scope-remainder.md) alongside the roadmap
so intentional omissions were not reported as missing features.

The ordinary upstream comparisons used the existing local SSE2 reference.
No production source was changed for this audit.

## Previous findings

Both findings from [review 3](2026-11-15-port-review-3.md) are resolved in the
reviewed source, consistently with
[its fixes report](2026-11-15-port-review-3-fixes.md).

| Finding | Current implementation and evidence |
|---|---|
| T01: scalar BC7 floating-point mode-error conversion traps | `scaledError` centralizes multiply/round/conversion and saturates an unrepresentable result. Negative and non-finite weights use the documented neutral policy. Opaque and alpha paths call the helper; the committed parameter-boundary tests passed in Debug and ReleaseFast. |
| T02: ERT large-weight normalization diverged from upstream | `reduceEntropy` now uses wrapping u32 additions, rejects a wrapped zero and computes the upstream f32 reciprocal. The source explanation correctly distinguishes unsigned wrapping from undefined conversion behavior; the committed wrapping-weight tests passed. |

Earlier PNG palette/cleanup/order fixes, odd-dimension mip handling, shared
container chain validation, the DDS-specific size check, second BC7 decoder,
rgbcx wrappers and independent wrapper fixtures remain present. The current
suite passed with those regressions included. Prior reports retain the
individual reproductions; this report does not reopen them without evidence
of regression.

## Completeness and inspected boundaries

All six roadmap implementation areas are present: bc7e, both BC7 decoders and
BC1/3/4/5 decoding, PNG/container CLI, rgbcx encoding, scalar BC7 with reduced
entropy, and per-format ERT orchestration.

The CLI now carries BC1 approximation into RDO scoring and handles selected
BC4/BC5 source channels. The upstream RDO harness exercises NVIDIA BC1 and
nondefault channel selections in addition to its ordinary cases. The CLI
checks include invalid channels, malformed PNG input, help/version output,
vertical flipping and inferred KTX2 output, beyond the earlier audit's cases.

Reviewed arithmetic and boundaries included scalar mode-error scaling and
low-frequency partition scaling; ERT weight normalization; dimension and
linear-size checks before container output; PNG header/chunk state; and the
new decoder arbitrary-byte sweep coverage. No additional reproducible failure
was established by that inspection.

The [scope decision](../decisions/0006-scope-remainder.md) explicitly settles
SIMD/AVX2 matching, signed BC4/BC5 decoding, parallel ERT and the remaining
upstream CLI differences. These are not new completeness findings. Concurrent
rgbcx approximation reconfiguration remains excluded by its library contract.

## Fresh verification

Commands ran from the repository root using the installed Zig 0.17.0
toolchain. Elevated execution allowed cache writes. The inputs are committed
fixtures or generated inputs selected by the named scripts.

| Command | Input / coverage | Result |
|---|---|---|
| `zig fmt --check build.zig build.zig.zon src tools` | Build files, source and Zig tools | Passed |
| `zig build test` | Current committed suite, Debug | Passed |
| `zig build test -Doptimize=ReleaseFast` | Current suite with release optimization requested | Passed |
| `zig build -Doptimize=ReleaseFast` | Native release CLI | Passed |
| `zig build -Doptimize=ReleaseSafe` | Native checked release CLI | Passed |
| `bash tools/cli-checks.sh` | 22 CLI cases | Passed, failures=0 |
| `bash tools/compare.sh` | Four images, seven bc7e presets, two metrics | 56 comparisons passed, failures=0 |
| `bash tools/compare-rdo.sh` | Mixed 128x64 and rose 70x46; five formats plus NVIDIA BC1 and nondefault BC4/BC5 channels | 16 comparisons passed, failures=0 |
| `zig build docs-check` | Current documentation tree | Passed before and after adding this report |
| `bash tools/docs-check-test.sh` | Valid tree and checker acceptance/rejection regressions | Passed, failures=0 |

## Limits

This was a follow-up source audit and regression run. It did not independently
reimplement or mathematically verify the encoder algorithms, regenerate all
upstream fixtures, rebuild the reference executable, run a new extended
fuzzing campaign, independently validate output containers, measure current
throughput/rate/quality, or execute the release cross-platform matrix.

The installed Khronos `ktx` command was unavailable in this session, so no
fresh independent KTX validation is claimed. Prior container-validation
measurements remain prior evidence.

Finite fixture and CLI comparisons do not cover every parameter combination,
thread count, compiler target or block pattern. No new encoder-byte mismatch
was observed in the cases run. This report adds no speculative bug to fill
that coverage boundary.
