---
kind: handoff
---

# 2026-11-17: Speed, releases and verification

**Kind:** `handoff`

## State

The work was done on the branch `speed-releases-trust` and merged through a
pull request; no tag or release exists.

- **bc7e is 3.7 times faster, level with the original on one thread, and
  writes the same bytes.** Its texel loops are 16-lane vectors, sixteen
  partitions are scored per pass, repeated endpoint pairs and selector sets
  are skipped, workers take blocks in chunks, and on x86-64 it is compiled for
  three feature levels and picks one at run time
  ([report](../reports/2026-11-17-bc7e-speed.md),
  [decision 0008](../decisions/0008-bc7e-kernels.md)).
- **A release is five cross-compiled archives**, each used on its own system
  by the workflow before the draft is published
  ([decision 0009](../decisions/0009-release-targets.md),
  [cookbook](../cookbook/releasing.md)).
- **The command line has a contract**: an exit code per kind of failure, a
  bare `--version`, a stable report shape, and a rule for what the version
  number promises ([contract](../contracts/cli.md)).
- **The tool has been compared with the original on 23 pictures** and decoded
  by an unrelated decoder and a graphics card
  ([report](../reports/2026-11-17-verification.md)).

## Evidence

| Check | Result |
|---|---|
| `zig build test`, also `ReleaseFast` and `ReleaseSafe` | pass |
| `tools/determinism-check.sh` | plain x86-64, v2, v3, v4, and ARM64 under qemu: `failures=0` |
| Windows suite under Wine | pass |
| `zig build docs-check`, `tools/docs-check-test.sh` | 0 problems, `failures=0` |
| `tools/cli-checks.sh`, `tools/psnr-checks.sh`, `tools/fuzz-inputs.sh` | `failures=0`, `bad=0` |
| `tools/compare.sh`, `compare-bc45.sh`, `compare-scalar.sh`, `compare-rdo.sh`, `compare-png.sh`, `fuzz-compare.sh 6` | `failures=0` |
| `tools/compare-containers.sh`, `compare-readers.sh` with KTX-Software 4.4.2 | `failures=0` |
| `tools/corpus-compare.sh` with four Kodak photographs | 322 of 322 encodes and 23 of 23 RDO encodes equal the original; `failures=0` |
| `tools/dist.sh all`, then `tools/verify-archive.sh` | Linux x86-64 natively, ARM64 under qemu, Windows under Wine: checksum, version, reference bytes |
| `tools/package-check.sh`, `tools/consumer-check.sh` | pass |
| A second adversarial review, of the second round, with the differential test extended to refinement passes, every uber level, alpha blocks and partition limits over about 1.4 million more blocks | 0 byte mismatches, no trap; its findings in `tools/export-public.sh`, `build-reference.sh`, `fetch-upstream.sh` and the corpus check are fixed |
| An independent adversarial review of the encoder change, with a differential test of the old `bc7e.zig` against the new on about 1.3 million blocks under extreme parameters, at every x86-64 level and build mode, and the portable binary under six emulated CPUs | 0 byte mismatches, no illegal instruction; its findings in `tools/dist.sh`, the release workflow and the kernel's table warm-up are fixed |
| 8192x8192 picture, slowest preset | 455.4 s to 121.6 s on one thread, 24.05 s to 6.50 s on 32; the original 123.5 s and 11.96 s for its whole run |

## Open

- **The repository stays private**, the owner's decision on 2026-11-17. The
  README's download commands therefore use `gh`, which works for anyone with
  access. When it is published, it is to be a separate repository with its own
  history that holds the port without the vendored original.
  `tools/export-public.sh` produces and checks that tree, and
  `tools/fetch-upstream.sh` puts the original back for the comparison scripts;
  creating the repository is not done. It is still a port: the Zig files are
  translated from the original, keep its licences and name their source, so it
  is not to be described as a clean-room implementation.
- **When 0.1.0 is tagged** is the owner's decision and has not been made.
- **16-bit PNGs** are rounded to 8 bits where the original takes the high
  byte, so they do not encode to the original's bytes. Kept, and stated in the
  PNG contract.
- **Nothing has run on macOS or on Windows itself**, and neither workflow has
  ever started: every Actions job on the account fails on a billing error.
  Under Wine the Windows binary now reads and writes relative paths.
- **Only the PNG reader has a fuzz target.** It ran 30 million
  coverage-guided inputs clean under Zig 0.17.1; the container readers and the
  argument parser have none.
- **The DDS files have no outside validator.**

## Next

Decide publication and the first tag; then restore Actions so the release
workflow's `verify` job can run the two macOS archives for the first time.
