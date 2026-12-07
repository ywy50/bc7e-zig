---
kind: handoff
---

# 2026-11-15: Hardening after the fifth audit

**Kind:** `handoff`

## State

All six roadmap steps are implemented and exact against the pinned upstream in
the cases the harnesses cover. The fifth audit's four findings are fixed
([disposition](../reports/2026-11-15-port-review-5-fixes.md)), and the
workstream since then has been defect hunting rather than new scope.

Changed in this workstream, each with a report:

- BC4's endpoint-mode constants were swapped, and the tool now exposes the
  search as `--bc45-hq`, `--bc45-modes` and `--bc45-radius`
  ([report](../reports/2026-11-15-bc45-mode-flags.md)).
- RDO keeps the perceptual metric only when the lambda is zero, as upstream's
  initialiser does ([report](../reports/2026-11-15-rdo-perceptual-metric.md)).
- Reduced entropy passes `has_alpha` false and no longer lets
  `--scalar-filterbank` override its filterbank-off
  ([report](../reports/2026-11-15-reduced-entropy-wiring.md)).
- The tool refuses an output path that names the same file as the input or a
  sibling output — by device and inode, so symlinks, hard links and aliased
  parent directories are caught — and `psnr` gained the container variants the writer emits, legacy fourCC DDS reading,
  channel-mask validation, BC4/BC5 default channels and one-line input errors.
- BC1-BC5 blocks are now split across `--threads`, unchanged in bytes.
- `--scalar-mode6-only` exposes upstream's `-6`.
- `--unpack FILE.png` writes the decoded top level as 8-bit RGBA, using the
  `--bc1-approx` in force, and refuses to overwrite the source or the
  container. It is opt-in, so there is no side file to suppress.
- The RDO options keep to the ranges upstream's tool clamps to and reject a
  value outside them instead of producing output no upstream run can make.

Verification now includes two random sweeps:
`tools/fuzz-compare.sh` over images and the shipped options, and
`tools/compare-decode.sh` over random BC1-BC7 blocks
([numbers](../reports/2026-11-15-random-differential-sweep.md)). The sixth
audit's four findings — filesystem aliases, the ERT scale overflow, PNG IDAT
chunk bounds and the KTX2 parser's scope — are fixed in
[its disposition](../reports/2026-11-15-port-review-6-fixes.md). The seventh
audit's long-path status failure and empty-image mip crash are fixed in
[its disposition](../reports/2026-11-15-port-review-7-fixes.md).

## Evidence

- `zig build test`: 116 tests in Debug, `ReleaseFast` and `ReleaseSafe`; the
  library branch is compiled with the selected optimisation since the
  fifth-audit fix. A clean-cache run of all three modes reports 116/116 each.
- `zig build docs-check`: 82 pages, no problems; the checker's own acceptance
  and rejection cases pass.
- `tools/cli-checks.sh`, `tools/psnr-checks.sh`, `compare.sh`,
  `compare-bc45.sh`, `compare-scalar.sh`, `compare-rdo.sh`, `fuzz-compare.sh`
  and `compare-decode.sh`: `failures=0`. `compare-png.sh` matches ImageMagick
  on twelve PNG variants, and `compare-containers.sh` matches every KTX2 level
  extracted by the Khronos tool with the DDS payload for six configurations.
- Fixture and table regeneration: every script left `git status` empty.
- `tools/dist.sh` (then named `linux-dist.sh`) builds both tarballs; each build is checked static, and
  the version check runs where the binary can execute (the x86_64 one here, the
  aarch64 one on its release runner). CI runs the packaging script on every
  push, cross-compiles for Windows and macOS, and a 32-bit target is refused at
  compile time.

## Open

- Decision 0006 still excludes AVX2-exact output, signed BC4/BC5, parallel ERT
  and the original's `-o`/`-g`/`-apng_filename`; each row names its reopen
  trigger.
- `psnr --level N` measures a mip level against a source the caller supplies
  at that level's dimensions; the tool does not expose the mip generator's own
  level pixels.
- The sweep matrices are broad but finite; a mismatch outside them is still
  possible and should be reported as a seed and a case.

## Next

Keep the standing suite green and extend a harness only when a defect needs it.
A new fixture or option is measured against the reference before it is
committed, and the owning page is updated in the same commit.
