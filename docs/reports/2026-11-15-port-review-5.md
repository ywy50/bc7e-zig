---
kind: report
---

# Port review, fifth audit

**Kind:** `report`

## Verdict and reviewed state

Base commit: `3a20364`, 2026-11-15. This audit finds two confirmed functional
or verification defects, one portability boundary requiring a decision, and
one documentation inconsistency. It also observed a transient upstream mismatch
while another workstream changed the source; that mismatch did not persist in
the isolated final comparison and is not listed as an unresolved encoder bug.

Unlike review 4, this was not a clean committed tree. `src/tool.zig` and
`tools/compare-rdo.sh` were already modified and `tools/compare-scalar.sh` was
untracked. The tool changed again during the audit. Those files were inspected
and tested but are not part of this report's commit. Results therefore apply
to the observed working tree, not unconditionally to the base commit.

Final recorded SHA-256 values for those inputs:

| File | SHA-256 |
|---|---|
| `src/tool.zig` | `6abe1a2762a660b97593bfe55ef780e21a91d681bff755591f7275e6a9096fa6` |
| `tools/compare-rdo.sh` | `27cc4fdd76911716ed042806575e076acbf5cecdc510b924dd1388d398a686d2` |
| `tools/compare-scalar.sh` | `d1e59fa38f49c441de57e839549d0f5fe729f349bbc7eed47eccaaad6d8b28b0` |

## A01 — ReleaseFast does not reach the direct library test executable

**P2, confirmed by compiler invocation.** `build.zig`, `mod` creation and
`mod_tests`.

The library module sets its target but omits `optimize`. The executable root
modules receive the selected optimization mode, but `mod_tests` uses the
library module directly. Consequently `zig build test -Doptimize=ReleaseFast`
reuses the Debug library tests. The summary explicitly reports `compile test
debug native` for that branch, while the executable and PSNR tests report
`fast native`. Verbose execution confirms the library command has no `-Ofast`.

In this run, that branch contains 80 of the 82 tests. Prior reports' successful
ReleaseFast test commands do not establish that those 80 tests ran optimized.
This matters for arithmetic checks and floating-point behavior in the port.
It does not imply the release CLI itself is unoptimized.

Reproduce with:

```bash
zig build test -Doptimize=ReleaseFast --verbose --summary all
```

Pass the selected optimization mode to the library module or create a separate
explicitly optimized root for the library tests. Confirm the actual compiler
command and rerun parity and parameter-boundary tests in each intended mode.

## A02 — PSNR rejects valid output format variants

**P2, reproduced for sRGB DDS; other variants confirmed by dispatch.**
`tools/psnr.zig`, `levelPayload`, `dxgiFormat`, `ktxVkFormat`.

The tool accepts only one linear format identifier per block family. BC7 DDS
with DXGI 99 is rejected because it expects 98. The same exact comparison
rejects sRGB BC1/BC3 DDS and KTX2 variants. BC1_RGBA KTX2 is rejected because
only BC1_RGB's Vulkan identifier is accepted, even though both use the BC1
block decoder. The encoder can legitimately emit these files.

Reproduction from the repository root:

```bash
zig build psnr -Doptimize=ReleaseSafe
zig-out/bin/bc7enc --srgb src/bc7e/fixtures/mixed_128x64.png -o audit-srgb.dds
zig-out/bin/psnr --format bc7 src/bc7e/fixtures/mixed_128x64.rgba 128 64 audit-srgb.dds
```

Encoding succeeded; measurement exited 2 with `FormatMismatch`. The actual
run used a disposable output location. This is a measurement-tool defect,
not a corrupted encoder output. Accept the compatible identifiers per family
and explicitly state whether PSNR compares stored codes or linear-light
values. Add tests for the emitted sRGB and BC1_RGBA variants.

## A03 — Dimension bounds assume a 64-bit usize

**P2, source finding conditional on 32-bit target support; not executed on a
32-bit target.** `src/dds.zig`, `levelSize`/`linearSizeFits`/`validateChain`;
related size arithmetic in `src/png.zig` and `tools/psnr.zig`.

`levelSize` multiplies in usize and permits dimensions through 2^24. On a
32-bit target, BC7 65536x65536 overflows before `linearSizeFits` can return
false. The test intended to reject a 4 GiB DDS itself calls that helper.
PNG's raw-size calculations and PSNR's accepted `W*H*4` dimensions similarly
exceed a 32-bit usize. Existing dimension limits are not sufficient there.

The shipped release script selects only x86_64 and aarch64, so this is not a
failure of the advertised release binaries. The library/build expose target
selection without an explicit 64-bit-only restriction. Decide the supported
target boundary: enforce and document 64-bit targets, or perform checked wide
size arithmetic before narrowing to usize and return an error. A 32-bit
compile/run belongs in verification only if that target is supported.

## A04 — Mip decision still describes the old edge rule

**P3, source/document discrepancy.**
`docs/decisions/0004-tool-inputs-containers.md`, Mips decision;
`src/image.zig`, `generateMips`.

The decision says edge texels are clamped for odd dimensions. The implementation
now partitions the source into integer regions using `x * width / new_width`
and averages each region. For a five-pixel row reduced to two pixels, the
regions contain two and three source pixels. That keeps the final column,
but is a different filter from edge-clamped 2x2 averaging or fractional-area
resampling. Update the owning decision with the actual rule and its quality
tradeoff. No encoder parity failure is alleged: mip generation is a tool policy.

## Observed and resolved during the audit

The first expanded RDO run reported `DIFF rose.png bc7 reduced entropy
bytes=76`; the mixed 128x64 case passed. Concurrent changes introduced
`scalarEncoderParams` and altered the tool's reduced-entropy parameter setup.
An isolated final run of the same harness passed all 24 comparisons.

A separate 70x46 rose reproduction also produced identical upstream and Zig
payloads, SHA-256
`d0afa7d66693ceae48411833a4ad11ab9b269c00fe2d6be961b1fa9db8e670f8`.
Thus the initial discrepancy is retained as an observation, not attributed
as an outstanding defect to the final working tree. Freeze the source and
binary for any subsequent parity investigation.

## Coverage by subsystem

| Area | Inspected or exercised | Assessment |
|---|---|---|
| bc7e | Preset/metric fixtures, public parameter tests, threaded test, four-image upstream harness | 56 CLI comparisons passed; no new byte mismatch established |
| Scalar BC7 | Mode-error fixes, reduced-entropy CLI setup, mode-6/uber/partition options | Five scalar option comparisons passed on mixed 128x64; release-test gap A01 remains |
| rgbcx | Existing independent wrapper fixtures, BC3/4/5 endpoint modes, basic/HQ and radius settings | Ten additional CLI comparisons passed |
| Decoders | Both BC7 implementations and committed differential/arbitrary-byte tests through unit suite | Tests passed; no new independent random campaign run |
| ERT | Wrapping weight sum, per-format orchestration, approximation/channel options and reduced entropy | Final 24 comparisons passed across two images |
| PNG | Current chunk state, bounds, malformed-input and mutation tests | Suite passed; 32-bit size boundary noted in A03 |
| Images/mips | Odd-dimension implementation and documented policy | Documentation mismatch A04 |
| DDS/KTX2 | Shared chain checks, DDS size bound, level offsets and PSNR input dispatch | A02 and A03; no new independent container validator run |
| CLI | Argument/errors, output checks and current option harness | 31 cases passed |
| Build/release | Module optimization, release target script and workflow inspection | A01; release binaries not repackaged or deployed |
| Documentation | Catalog validation, checker negative cases, contracts versus implementation | Structural checks passed; semantic checks found A04 |

## Verification results

| Command | Result |
|---|---|
| `zig fmt --check build.zig build.zig.zon src tools` | Passed |
| `zig build docs-check` | Passed, 69 pages before this report |
| `zig build test --summary all` | 82/82 passed: 80 library and two PSNR tests |
| `zig build test -Doptimize=ReleaseFast --summary all` | Passed, with A01's Debug library branch |
| `zig build -Doptimize=ReleaseSafe` | Passed |
| `bash tools/cli-checks.sh` | 31 cases, failures=0 |
| `bash tools/compare.sh` | 56 preset/metric/image comparisons, failures=0 |
| `bash tools/compare-rdo.sh` | Initial 23/24; final isolated run 24/24 |
| `bash tools/compare-scalar.sh` | Five cases, failures=0; uncommitted harness |
| `bash tools/compare-bc45.sh` | Ten cases, failures=0 |
| `bash tools/docs-check-test.sh` | Ten acceptance/rejection cases, failures=0 |
| sRGB DDS measurement reproduction | Exit 2, confirming A02 |

The scalar and BC4/BC5 harnesses build the native ReleaseFast tool; the RDO
harness builds ReleaseSafe. Upstream comparisons use the existing local SSE2
reference and fixture images; the rose case uses ImageMagick's built-in image.

## Completeness and limits

All six roadmap modules exist. Deliberate exclusions remain governed by the
scope decision: GPU/BC6H, exact upstream command syntax, AVX2 lane matching,
signed BC4/5 and parallel ERT are not new missing-feature findings.

This review is broader than the preceding regression-only verdict, but is
not exhaustive formal verification. The changing working tree prevents a
single-commit certification. The upstream binary was not rebuilt, all fixtures
were not regenerated, and no extended fresh fuzz campaign, full parameter
Cartesian product, independent KTX validation, release cross-platform run or
new performance/rate-quality benchmark was completed. Existing historical
measurements remain historical evidence. A01 specifically invalidates treating
the direct library test branch as freshly verified in ReleaseFast.

Resolve A01 and A02 first, decide A03's target scope, and correct A04's owning
page. Preserve the expanded scalar/RDO harnesses in their owning workstream,
then rerun against a frozen committed tree before issuing a release verdict.
