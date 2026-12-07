---
kind: handoff
---

# 2026-11-16: Hardening after the ninth audit

**Kind:** `handoff`

## State

The ninth audit's findings are closed
([disposition](../reports/2026-11-16-review-9-fixes.md)) and the work since has
been defect hunting: every change below came from a check, not from a guess.
The port's surface is unchanged except where a defect was found, and the
differential matrix was re-run on this tree with nothing moved
([report](../reports/2026-11-15-full-matrix-verification.md)).

Changed in this workstream:

- **Container readers check what they used to skip.** KTX2 validates the
  key/value and supercompression fields and compares the DFD's shape with
  `vkFormat`; DDS checks the pixel-format size, the cube-map flag and the linear
  size; `psnr` requires a level offset to start after the metadata and be
  8-byte aligned ([contract](../contracts/containers.md)).
- **BC1A's sRGB DFD keeps qualifier 0.** Setting the linear bit looked right and
  makes `ktx validate` fail with `error-6028`; libktx is the oracle here.
- **The strided BC5 encoders accept any channel below the stride**, as upstream
  does — the port had capped them at four, so an eight-byte texel could not
  carry its pair at 4 and 7 ([contract](../contracts/library.md)).
- **`--csv` appends under a lock**, so two batch runs sharing the row file no
  longer lose one; `cli-checks.sh` runs four concurrent encodes.
- **Package trees can run `zig build test`**, which the audit's F01 found broken,
  and `tools/consumer-check.sh` now consumes the package as a dependency from a
  second project.
- **`docs-check` grew two rules** — a page listed twice in a catalog or index,
  and a `module.symbol` span naming something the module does not declare — plus
  the duplicate rows and stale citations they found.
- **Seven entry points have walked allocation-failure paths**, and the scalar
  encoder gained reference fixtures for every parameter field and seven
  two-setting combinations; the mode 5 forced-selector probe crashed upstream,
  which the contract now cites as the reason for its range rule.
- **The tool reports what it did and did not do.** A decode failure names the
  file, `--version`/`--help` report a failed write in the tool's own shape,
  `psnr` names the file and both lengths when a size disagrees, `--report` masks
  the channels a format does not carry instead of scoring decoded zeros, and two
  silent no-ops now warn: RDO scoring a channel the block does not store, and
  `--alpha-from` reaching a format without alpha.
- **The harness compares the plain path, not only option variants.**
  `compare-bc45.sh` gained the default run of all four rgbcx formats, the three
  BC1 decode approximations on BC1 and BC3, and `--flip-y`/`--alpha-from` whose
  only prior coverage was through RDO or nothing at all — 22 cases, each
  mutation-checked by removing the flag from one side.
- **CI runs the checks it was missing**: the two package checks in `test`, and
  the reader-interop check beside the writer check in `differential-bc7e`.
  Neither workflow can start while the account's payments fail, so both files
  were parsed with a YAML reader and their `tools/*.sh` paths checked to exist.

## Evidence

| Check | Result |
|---|---|
| `zig build test` | 141 in Debug, `ReleaseFast`, `ReleaseSafe` |
| Windows under Wine | 141/141 in `ReleaseSafe` |
| `zig build docs-check` | 91 pages, 0 problems |
| `tools/docs-check-test.sh` | 18 acceptance/rejection cases, `failures=0` |
| `tools/cli-checks.sh`, `tools/psnr-checks.sh` | `failures=0` |
| `tools/compare.sh`, `compare-bc45.sh` (22 cases), `compare-scalar.sh`, `compare-rdo.sh` | `failures=0` |
| `tools/compare-decode.sh 65536` | 65,536 blocks per format and variant, `failures=0` |
| `tools/fuzz-compare.sh 6` | 623 comparisons, `failures=0` |
| `tools/compare-png.sh` | 33 fixtures, `failures=0` |
| `tools/compare-containers.sh`, `compare-readers.sh` | 50 configurations and 6 third-party reads, `failures=0` |
| `tools/package-check.sh`, `tools/consumer-check.sh` | pass |

## Open

- **CI has still never executed.** Every job fails to start with "recent account
  payments have failed" — a billing condition, not the workflow. Windows has
  only the Wine run; **macOS has no execution evidence at all**.
- **Thread-creation failure** stays untested: the four-times-CPU cap keeps it
  out of reach without exhausting the machine, so the contract's claim about
  joining started workers is read, not walked.
- **Performance is not re-measured.** The speed pages are dated numbers from the
  same fixtures; a new CPU or an optimisation pass would need a new measurement,
  which is a measurement rather than a check.
- **Arbitrary parameter triples** are beyond the fixture basis. Pairs are
  covered; larger combinations rely on the fact that each field's path is
  covered at least once.

## Next action

Restore CI billing, which turns three open items into evidence: the native
Windows and macOS runs, and the platform half of the matrix. Nothing else waits
on code.
