---
kind: handoff
---

# 2026-11-15: module audits, contracts and CI

**Kind:** `handoff`

Where this tree stands after the chain of thirty commits that began at
`3af05dc` and ends at `4fbe621`. It follows
[`hardening after the fifth audit`](2026-11-15-hardening-after-review-5.md);
that page's counts were updated in place, this one records what the chain
changed and what it did not settle.

## State

Done, in the order it landed:

- **Module-at-a-time audits against the pinned source.** `ert.zig` (weighted
  error widened where upstream wraps, `Bc1Settings` defaults, an unguarded
  `int` cast), `bc7e.zig` (the mode 7 table's running minimum, the wrapped
  alpha term, the missing mode 6 fallback), `rgbcx.zig` (no code defect; the
  BC3 half order on a contract page and the undocumented self-initialisation),
  `bc7enc.zig` (the fallback missing a mode switched off twice, an
  undocumented forced-selector range), and the decoder pair (the fast decoder
  not zeroing a rejected block).
- **A docs audit against the code.** Six wrong claims, every one of them on the
  page: the BC1 palette entries, mode 5's index-selection bit, the invalid-block
  rule, the decoder fixture's coverage, RDO's BC1 decode, and a `--metric`
  option that does not exist. Both contract pages that said "if we disagree,
  the code is wrong" now say the tests decide, and
  [`../AGENTS.md`](../AGENTS.md) requires a checked claim to name its check.
- **Missing features from the original tool.** `--alpha-from FILE` (upstream's
  `-a`), and the four reduced-entropy weights `-zw`, `-zp`, `-zq` and `-zo`,
  each with its own toggle.
- **Robustness.** A `--threads` value is capped at four times the CPU count and
  at the block count; an output is truncated only when it is a regular file, so
  `-o /dev/null` and FIFOs work; `--help` and `--version` are honoured in any
  position.
- **Coverage.** The container harness covers both metrics, an odd picture and
  the two single-texel-axis shapes (50 configurations); the committed decoder
  fixtures gained 128 seeded random blocks per format; `fuzz-compare.sh` grew
  the reduced-entropy toggles and an alpha mask with `--flip-y`.
- **CI.** Two jobs: `differential` builds the reference without ISPC and runs
  the BC3/BC4/BC5, scalar-BC7, decoder and PNG comparisons; `differential-bc7e`
  pins ISPC 1.32.0 by SHA-256 and runs `compare.sh`, `compare-rdo.sh` and a fuzz
  round against the full reference.
- **Parallel ERT.** The pass now splits a level above 4096 blocks into
  upstream's chunks, with `--rdo-sequential` for upstream's `-zt`; two committed
  256x256 payloads pin the port to the reference at one and four threads. This
  closed the last behavioural gap against the original tool (decision 0006).
- **Coverage closed, not just audited.** Parallel ERT with upstream's chunk
  boundaries (`--rdo-sequential` for `-zt`); `--report FILE`, `--csv FILE` and
  `--sweep LIST` for the original's measurement, per-run log and graph mode;
  `--alpha-from` and the four reduced-entropy toggles; the decoders'
  parameterised forms (`decodeBc1Colors`, `decodeBc1Into`, `decodeBc4Into`,
  `decodeBc5Channels`, and `decodeBc3`'s returned flag). The flag and library
  mappings are on [`../reports/2026-11-15-coverage-audit.md`](../reports/2026-11-15-coverage-audit.md).
- **A fresh review of the new code found three defects, all fixed and pinned**:
  an `errdefer` that joined workers twice after the normal join; a rejected
  block failing the whole level where upstream ignores the return; and an RDO
  chunk count capped by the CPU count where upstream caps at 128, which made the
  bytes machine-dependent. Tests now cover the rejected-block path and the cap.
- **The review prompt** now runs every harness and names the probe classes
  these audits found defects through.

## Evidence

The counts below are the state at `a05b127`. Two later commits changed the
suite and the docs tree: the PNG reader work took the suite to 130, and the
review-9 fixes took it to 140 tests (131 in a package tree, where `tools/` does
not exist) with 90 docs pages.

- `zig build test`: 130 tests, run in Debug, `ReleaseFast` and `ReleaseSafe`,
  each mode reporting 130/130, and the suite passes for `x86_64-windows` under
  Wine -- the first time it has executed for a non-Linux target.
- Every check command passed in one run on `a05b127`, including the 85-page
  docs check and all nine harnesses
  ([report](../reports/2026-11-15-full-matrix-verification.md)).
- `zig build docs-check`: 85 pages, no problems; `tools/docs-check-test.sh`
  passes its own acceptance and rejection cases.
- `tools/cli-checks.sh`, `tools/psnr-checks.sh`: `failures=0`.
- `tools/fuzz-compare.sh`: 623 comparisons, `failures=0`. `tools/compare.sh`,
  `compare-bc45.sh`, `compare-scalar.sh`, `compare-rdo.sh`, `compare-decode.sh`
  and `compare-png.sh`: `failures=0`.
- `tools/compare-containers.sh`: 50 configurations, `failures=0`, every KTX2
  clean under `ktx validate`.
- Two negative results are recorded rather than dropped: 448 encode runs
  comparing the pre-fix and post-fix mode 7 table produced identical bytes
  ([report](../reports/2026-11-15-bc7e-fidelity.md)), and the hostile-argument
  sweeps of the tool and `psnr` found no panic.

## Open

- **macOS has never executed the suite.** Its test binaries compile for
  `aarch64-macos`, and the `test-platforms` CI job runs them on a real runner,
  but that job has not had a successful run: CI is currently not starting any
  job, because of account billing rather than the workflow. Windows does execute
  here, under Wine, and passes 130/130.
- **`raw-bc7.zig`'s success line** still formats into a fixed buffer, which is
  safe for three numbers and would not be if the line grew.
- **`image.Image.at` has no bounds check** and `rgbcx`'s forced-selector
  asserts disappear in a release build; both are documented preconditions, not
  defects, and changing either is a design decision.
- **The original tool's measurement output is ported, and its SSIM is not
  ported because it does not exist**: `--report FILE` writes the per-channel and
  pooled figures, the deflate size and the histogram; `--sweep LIST` writes the
  `graph5.csv` shape over the fifteen lambdas; `--csv FILE` appends the
  original's `-v` row per run, whose PSNR matches the original's exactly and
  whose rate differs only by the compressor. The original's `test.cpp` ships
  with `#define COMPUTE_SSIM (0)`, so its tool never prints an SSIM; a reference
  build with that macro on would reopen it.

## Next

1. Confirm the `test-platforms` job once CI can start again: a red run there is
   the first real macOS execution, and a green one closes the platform item.
2. Re-run the module audits against the modules whose review is oldest
   (`bc7e.zig` and `ert.zig` were reviewed before this chain's later changes).
