---
kind: report
---

# Full-matrix verification

**Kind:** `report`

## Question

The coverage chain closed every feature the pinned original ships and added or
changed a great deal of code along the way. Does the whole check matrix pass in
one run on the tree as it stands, rather than in the pieces each change was
verified with?

## Method

Every command in [`../cookbook/testing.md`](../cookbook/testing.md) that is a
check rather than a measurement, run in sequence with `zig-out/reference` built
from the vendored source by ISPC 1.32.0 and the Khronos tool at
KTX-Software 4.4.2. The table below is from the run on `a05b127`; the whole
matrix was re-run on `795d1f4`, after the eighth audit's fixes and the ERT byte
bound, with the same results, and the Windows suite passes 130/130 under Wine
at the same commit. *(The suite has since grown to 141 tests — 132 of them in a
package tree, which has no `tools/` — and the docs tree to 91 pages; the 130/130
figures above are the state at those two commits.)*

## Result

| Check | Result |
|---|---|
| `zig fmt --check build.zig build.zig.zon src tools` | pass |
| `zig build docs-check` | 84 pages, 0 problems |
| `tools/docs-check-test.sh` | pass |
| `zig build test` | 119 + 9 tests |
| `zig build test -Doptimize=ReleaseFast` | 119 + 9 |
| `zig build test -Doptimize=ReleaseSafe` | 119 + 9 |
| `tools/cli-checks.sh` | `failures=0` |
| `tools/psnr-checks.sh` | `failures=0` |
| `tools/compare-bc45.sh` | `failures=0` |
| `tools/compare-scalar.sh` | `failures=0` |
| `tools/compare-rdo.sh` | `failures=0` |
| `tools/compare-decode.sh` | `failures=0` |
| `tools/compare-png.sh` | `failures=0` |
| `tools/compare.sh` | `failures=0` |
| `tools/fuzz-compare.sh` | 623 comparisons, `failures=0` |
| `tools/compare-containers.sh` | 50 configurations, `failures=0` |

`compare.sh`, `compare-rdo.sh` and `fuzz-compare.sh` compare encoded bytes
against the reference; `compare-containers.sh` validates each KTX2 with the
Khronos tool and compares every extracted level with the DDS payload;
`compare-decode.sh` and `compare-png.sh` compare decoders and the reader against
rgbcx and ImageMagick. The timing measurements (`measure-rdo.sh`, `bench.sh`)
are not checks and are not in this table.

## What the matrix does not reach

- **The suite has run for Windows under Wine, and not on macOS.** `zig build
  test -Dtarget=x86_64-windows` executes the Windows binaries under Wine on a
  Linux host and passes 130/130 in `ReleaseSafe`; the macOS test binaries
  compile for `aarch64-macos` but cannot execute here. A CI matrix job now runs
  the suite on real `windows-latest` and `macos-latest` runners, so that line is
  covered once CI can start (it is currently held by account billing, not by the
  code).
- **The reference comparisons fix a thread count.** The RDO fixtures pin one and
  four threads; a machine with a different CPU count is covered by the chunk
  count's own test, not by a reference run.
- **The fixtures are one 128x64 picture, one 256x256 picture, one 16x16
  generated picture and a seeded sweep.** Content outside that envelope is
  covered by the equality of the algorithms, not by measurement.

## Reading

Every shipped behaviour of the pinned original is ported and compared against
it; what is not ported is recorded with a reason in
[decision 0006](../decisions/0006-scope-remainder.md), and what upstream does
not ship is recorded in the
[coverage audit](2026-11-15-coverage-audit.md). The matrix is the evidence that
the claims hold together on one tree, and it is what CI runs: the same commands,
split between the `differential` and `differential-bc7e` jobs.

## Re-run after the ninth audit

The table above belongs to the frozen revision. The whole matrix was run again
on the tree that carries the ninth audit's fixes, the reader hardening and the
new parameter fixtures, to check that none of it moved a byte. Every command
reported the same result:

| Check | Result |
|---|---|
| `zig build test` | 141 in Debug, `ReleaseFast` and `ReleaseSafe` |
| `zig build test -Dtarget=x86_64-windows -Doptimize=ReleaseSafe` | 141/141 under Wine |
| `zig build docs-check` | 91 pages, 0 problems |
| `tools/cli-checks.sh`, `tools/psnr-checks.sh`, `tools/docs-check-test.sh` | `failures=0` |
| `tools/compare.sh` | 56 comparisons, `failures=0` |
| `tools/compare-bc45.sh`, `tools/compare-scalar.sh` | 22 and 5 configurations, `failures=0` |
| `tools/compare-rdo.sh` | 24 comparisons, `failures=0` |
| `tools/compare-decode.sh 65536 20261118` | 65,536 blocks per format and variant, `failures=0` |
| `tools/fuzz-compare.sh 6` | 623 comparisons, `failures=0` |
| `tools/compare-png.sh` | 33 fixtures, `failures=0` |
| `tools/compare-containers.sh` | 50 configurations, `failures=0` |
| `tools/compare-readers.sh` | 6 formats read from KTX2 files libktx wrote, `failures=0` |
| `tools/package-check.sh`, `tools/consumer-check.sh` | the whitelisted tree tests, and a second project consumes it |

The two package checks are not in the frozen table because they did not exist
then; they cover the distribution side — the whitelisted tree running its own
commands, and an external project depending on it by path. Both are checkout
tools, so neither can run inside the package they check.
