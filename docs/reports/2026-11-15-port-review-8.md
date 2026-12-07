---
kind: report
---

# Port review, eighth audit

**Kind:** `report`

## Verdict and reviewed source

Frozen commit: `b0f214d20e04039f5926132921a07697d5d25e3a`. The workspace
was clean when archived. All implementation checks and reproductions below
ran in the separate archive, with its own build outputs.

Three new findings were confirmed: incomplete alias protection in measurement
outputs can corrupt input and output files; perceptual BC7 sweeps do not use
the ordinary RDO encoder's metric policy; and the image length checks can
overflow before returning their advertised error. Ordinary encoder/decoder
comparisons pass. The previous audit's long-path status and zero-dimension
mip defects are fixed, but those fixes do not cover the new failures here.

This tree adds substantial surface since review 7: reports, CSV logging,
lambda sweeps, alpha-mask input, additional decoder APIs and parallel RDO.
The review focuses on these additions as well as rerunning the existing matrix.

## D01 — Measurement output paths can corrupt other files in the same run

**P1. Three cases reproduced with successful exit status.** `src/tool.zig`,
`runSweep` output creation, and `run`'s `--csv`/`--report` handlers.

The earlier alias fix covers the main container and unpack handles. The new
writers do not apply the complete set of checks:

| Reproduced combination | Observed result | Missing protection |
|---|---|---|
| `--alpha-from mask.png --report mask.png` | The source mask is replaced with text beginning `bc7enc report` | Report checks input/container/unpack but not alpha-mask identity |
| `--unpack unpack.png --csv unpack.png` | A numeric CSV row is appended after PNG IEND | CSV checks input/container but not unpack identity |
| `--sweep listing.txt --report image.png`, where the listing contains that image | The source image is replaced with text beginning `lambda, avg_rate, avg_psnr` | Sweep output is opened with truncation and no source identity checks |

Every reproduction used disposable copies of `rgba8_5x4.png`. No symlink or
race was required. CSV also lacks an alpha-mask check, and report/CSV outputs
are not checked against each other; those additional combinations were found
by source inspection, not separately executed.

Reproduce the first case from the repository root after building:

```bash
audit_case=$(mktemp -d)
cp src/png/fixtures/rgba8_5x4.png "$audit_case/mask.png"
zig-out/bin/bc7enc src/png/fixtures/rgba8_5x4.png --alpha-from "$audit_case/mask.png" --report "$audit_case/mask.png" -o "$audit_case/output.dds"
head -c 40 "$audit_case/mask.png"
```

For the sweep case, write a disposable copied image's path into a listing and
select that image as `--report`. The sweep reads and encodes it successfully,
then truncates it while writing its CSV. The listing itself and alpha mask
also need protection from the sweep output.

Centralize file-role validation across all input and output roles, including
the sweep listing and every listed image. Compare filesystem identities on the
handles used to write, before any truncation or append. Retain the previous
symlink/hard-link protection; simple path spelling checks are insufficient.
Add a matrix of collision tests requiring source bytes and existing artifacts
to remain intact. Refusing a CSV/report collision only after writing other
outputs should also have explicitly defined failure semantics.

## D02 — Perceptual sweep measurements do not match normal encoding at the same lambda

**P2. Reproduced and traced to parameter construction.** `src/tool.zig`,
`runSweep` versus `run`'s `base_metric` calculation.

The ordinary CLI forces the BC7 base encoder to linear metric when RDO lambda
is positive, matching the pinned upstream orchestration. `runSweep` instead
constructs bc7e/scalar parameters once from `options.metric`, then reuses them
at every positive lambda. Thus `--perceptual --sweep` measures a different base
encoding from the normal CLI with the same options and lambda.

On the committed mixed 128x64 image, preset ultrafast, BC7, perceptual, lambda 1:

| Route | Rate, bits per padded texel | RGB PSNR, dB |
|---|---|---|
| Single encode, `--rdo-lambda 1 --rdo-sequential --csv` | 0.745117 | 50.963816 |
| One-image `--sweep`, lambda-1 row | 0.710938 | 50.064766 |

This image has only 512 blocks, below the parallel-RDO threshold, so the
single encode's explicit sequential setting cannot explain the difference.
Both routes use this port's measurement code and zlib; a miniz/zlib difference
cannot explain it either.

The pinned `test.cpp::graph_mode` sets each lambda and constructs a fresh
`rdo_bc_encoder`, which applies the metric override during initialization.
The port's ordinary encode already documents that rule.

Build base parameters from the effective metric for each lambda, or share one
parameter-construction function with the normal encode path. Every shipped
sweep lambda is positive, but preserve correct behavior if zero is later added.
Add sweep-versus-single-run checks at selected lambdas for both BC7 encoders
and both requested metrics; CSV shape/row-count tests alone miss this defect.

## D03 — Image buffer validation performs an overflowing product first

**P2. Reproduced in the public mip API.** `src/image.zig:180`,
`generateMips`; the same unchecked pattern occurs in `flipVertically` and
`applyAlphaFrom` length checks.

The recent fix returns `LengthMismatch` for a directly constructed image with
a bad buffer length, but computes `width * height` before comparing. On the
supported 64-bit host, a direct descriptor with width `maxInt(usize)`, height
2, and an empty pixel slice aborts with integer overflow at that check.

A focused `zig test` called `generateMips(std.testing.allocator, source,
.linear)` with that descriptor. It aborted before allocation. The CLI PNG
bounds exclude this case; it is a public support-module validation issue.

Use checked multiplication or division-based length validation consistently
across the image helpers. Test products just beyond usize's range in addition
to zero dimensions and small mismatched buffers. A constructor assertion does
not protect direct struct construction, and the helpers explicitly promise to
validate such buffers. The related helper sites were inspected but not each
run as a separate crashing test.

## Previous findings and scope changes

Review 7's C01 is fixed with allocator-backed status formatting and streaming
error messages; its long-path regressions pass. C02 now rejects empty images
with `EmptyImage`; the ordinary empty-dimension tests pass. D03 concerns
arithmetic in the additional buffer validation, not a recurrence of the same
zero-width sampling crash.

The earlier file-identity checks remain in place for container/unpack/source
and alpha-mask handling. D01 is in newly added writers that bypass or only
partly reuse that policy.

Parallel RDO is now implemented and enabled by the current policy; the old
reports describing ERT as always sequential are historical. The unit suite
contains upstream one/four-thread fixtures, chunk-count-cap tests and a
rejected-block path test guarding the recent double-join fix. The ordinary
RDO CLI comparison intentionally uses `--rdo-sequential` against upstream
`-zt`; it must not be presented as a fresh live comparison of all thread counts.

## Verification

| Command / procedure | Fresh result |
|---|---|
| `zig fmt --check build.zig build.zig.zon src tools` | Passed |
| `zig build docs-check` | 85 pages passed before this report |
| `zig build test --summary all` | 128/128 passed: 119 library and nine PSNR tests |
| `zig build test -Doptimize=ReleaseFast --summary all` | 128/128 passed; all three executables compiled fast |
| `zig build -Doptimize=ReleaseSafe` | Passed |
| `bash tools/cli-checks.sh` | failures=0, including report, sweep, CSV, alpha-mask, alias and long-path cases |
| `bash tools/compare.sh` | 56 preset/metric/image comparisons passed |
| `bash tools/compare-rdo.sh` | 24 comparisons passed |
| `bash tools/compare-scalar.sh` | Five comparisons passed |
| `bash tools/compare-bc45.sh` | Ten comparisons passed |
| `bash tools/fuzz-compare.sh 4` | Deterministic random/odd/extreme image matrix, failures=0 |
| `bash tools/compare-decode.sh 65536 20261117` | 720,896 blocks across eleven comparisons, failures=0 |
| `bash tools/compare-png.sh` | ImageMagick comparisons, failures=0 |
| `bash tools/compare-containers.sh` with KTX-Software 4.4.2 | 50 validated container cases, failures=0; DDS/KTX2 mip payloads matched |
| `zig build psnr -Doptimize=ReleaseSafe` and `bash tools/psnr-checks.sh` | Passed |
| `bash tools/docs-check-test.sh` | Passed |
| D01 file-role probes | Three destructive success cases reproduced |
| D02 sweep/single measurement comparison | Different lambda-1 rate and PSNR reproduced |
| D03 large descriptor probe | Integer-overflow panic reproduced |

The container matrix covers even, odd, thin and wide images, both transfer
settings, six format variants, plus two single-level cases. BC4/BC5 have no
sRGB format variant, so those cases test the option's handling rather than a
nonexistent format. The encoder reference is the copied local SSE2 executable;
the decoder comparison builds its upstream probe from the frozen vendored
source. The encoder reference was not rebuilt in this audit.

## Completeness and limits

The core six roadmap areas are present, and the new orchestration paths have
substantial tests. Passing ordinary compression comparisons does not establish
that every measurement route uses those same parameters or protects the same
files: D01 and D02 demonstrate both gaps directly.

This audit covers fresh Debug/ReleaseFast tests, ordinary encoder parity,
random encoder/decoder inputs, independent PNG/container checks, current
parallel-RDO fixture coverage, and focused new-surface probes. It does not
claim exhaustive public-parameter coverage, formal equivalence, every OS or
filesystem, all I/O failures, a fresh throughput benchmark, or a complete
release-platform execution matrix. Prior rate/quality measurements were not
rerun; the measurement values above belong only to the D02 reproduction.

Fix D01 before relying on measurement outputs with existing files. Share the
normal encoder parameter policy with sweeps for D02, and make the validation
arithmetic itself safe for D03. Add the reproductions to the regression suite;
all three failures currently coexist with a passing main verification matrix.
