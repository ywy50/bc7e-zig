---
kind: report
---

# Port review, ninth audit: completeness and remaining gaps

**Kind:** `report`

## Verdict and scope

The core encoder port is substantially implemented, and this audit found no
new block-byte mismatch in its fresh differential runs. That is not the same
as full upstream API, CLI, packaging, or platform equivalence. Two concrete
implementation defects remain, alongside API adaptations that earlier
coverage summaries did not adequately disclose, deliberate feature exclusions,
and limits in the verification evidence. These are enumerated below rather
than hidden behind a single “complete” label.

The full audit used an isolated archive of
`ddbb81c591218f96d2c074d3e7585e29990167ac`. The reference binaries were rebuilt
from upstream pin `b9438627eef73a1157e84201b6fa6eb2ffd6d9f0` with ISPC 1.32.0; both SSE2 and AVX2 builds
succeeded. SSE2 remains the byte oracle. Zig was 0.17.0. No vendor or
implementation files were changed for this report.

During the audit, PNG changes landed through
`ef211761cf324b81f02d066f4030e70051a962b6`: stricter IDAT termination,
additional PNG fixtures, and updated test counts. Formatting, the default
test suite and the PNG differential suite were checked again at that revision. The larger differential
matrix below belongs to the frozen revision, not to a claim that every check
was rerun on the later revision. The originally uncommitted PNG edits were
excluded from the archive and subsequently became those commits.

This is a source and executable review, not a proof that every possible input,
parameter combination, allocation failure, filesystem race, or platform has
been tested. “No mismatch” below always refers to the named checks.

## Actionable findings

### F01 — Distributed Zig package cannot run its advertised tests

**P2; reproduced.** `build.zig.zon` excludes `tools/` from `.paths`, but
`build.zig` unconditionally makes the `test` step depend on a test artifact
rooted at `tools/psnr.zig` (lines 110–111). A tree containing exactly the
package whitelist fails `zig build test` with `FileNotFound` for that source.
The README's first test command therefore works in a checkout but fails in
the package tree.

The same omission removes development harnesses; docs are also excluded, so
checkout-only development targets must not be presented as package targets.
The ordinary packaged executable build succeeds: this finding does not mean
that importing the library or building the executable is broken.

**Needed:** include the sources required by unconditional build targets, or
make checkout-only targets explicitly conditional and document the distinction.
Add a smoke check using the actual `.paths` contents, not just a full checkout.
The Linux binary release archive is a separate distribution mechanism.

### F02 — Concurrent CSV appends can overwrite rows

**P2; source-confirmed race.** `src/tool.zig:1573` obtains the CSV file's size
and then calls `writePositionalAll` at that offset. Two processes can both
observe size N, then both write their row at N. One row is lost, and different
row lengths can leave a mixed tail. The comment claiming an atomic append is
incorrect: a positional write does not atomically reserve the end of a file.
Upstream opens its CSV with `fopen(..., "a")` in `test.cpp`.

This matters when batch encodes share `--csv FILE`. The existing first-row
and second-row tests run sequentially and cannot detect it. The race follows
from the operations and their possible interleaving; this report does not
claim to have reproduced a lost row under a stress run.

**Needed:** append semantics with an appropriate row-write strategy, or a
lock covering size determination and the complete write. Test concurrent
writers with distinguishable rows and verify the count and contents. If
cross-process appending is intentionally unsupported, document that restriction
and remove the atomicity claim; that would remain a behavior limitation.

### G01 — Arbitrary-stride BC4/BC5 calls have no direct equivalent

**API completeness gap; not a block algorithm failure.** Upstream rgbcx's
`encode_bc4`, `encode_bc4_hq`, `encode_bc5`, `encode_bc5_hq`, `unpack_bc4`,
and `unpack_bc5` accept a pixel stride. The port's BC4 encoder accepts a
packed sixteen-value array; its BC5 encoder accepts sixteen RGBA pixels.
The decoder offers packed BC4 values or fixed RGBA output with channel
selection. It does not accept arbitrary byte-strided source/destination data.

A caller can gather/scatter values and obtain the same result. What is missing
is the direct layout interface, useful for interleaved buffers whose stride
is neither one nor four. Existing channel-preservation helpers do not close
that gap.

**Needed for full API coverage:** stride-aware wrappers, including validation
of buffer extent and destination-channel preservation, with upstream comparisons
at multiple strides. Alternatively, explicitly record caller-owned layout
conversion as an intentional API adaptation. Do not describe channel helpers
alone as covering all upstream parameterized forms.

### G02 — No equivalent stateful encoder result object

**API adaptation / integration gap.** Upstream `rdo_bc_encoder` owns the source
and padded image, parameters, geometry, pre-RDO blocks, final blocks and
unpack operations. The port exposes image preparation, base encoding,
`ert.applyLevel` and decode functions, but no matching aggregate object that
retains and exposes those results.

In particular, a caller wanting both pre-RDO and final blocks must retain its
own copy before the in-place RDO pass. The primitives support the computation;
the missing piece is ownership and result-access convenience. This should
not be reported as an absent RDO algorithm.

**Needed:** either a documented composition example covering ownership,
pre/post-RDO buffers, padding and decoding, or a Zig-native result API. Decide
explicitly whether parity includes this upstream application-facing surface.

### F03 — Scope and coverage documents contain stale or incomplete claims

**P3; source-confirmed.** The following claims need correction at their owners:

- `docs/decisions/0006-scope-remainder.md` says in its Cost section that users
  needing parallel RDO must use upstream, although its own table records the
  implemented parallel pass.
- `docs/reviews/port-review.md` still lists sequential ERT among scope
  exclusions. Future reviews can consequently overlook the parallel path.
- Coverage summaries need the stride limitation in G01 and the object/API
  distinction in G02. Function-family coverage is not signature coverage.
- Upstream `-6` is implemented by `--scalar-mode6-only`; omitting it from a
  CLI inventory is an inventory defect, not a missing encoder feature.
- `src/root.zig:9` calls a 65536-by-65536 image “2^32 blocks.” It contains
  2^28 four-by-four blocks; a BC7 payload contains 2^32 bytes. The target-size
  guard's explanatory arithmetic is wrong, even though the bound is useful.

This report records findings; it does not silently rewrite the scope decision
or fix production code.

## Library surface inventory

The comparison is against the pinned sources under `vendor/bc7enc_rdo/`,
not against every feature offered by other BC texture libraries.

| Upstream surface | Port disposition | What remains |
|---|---|---|
| bc7e initialization and parameter initialization | `bc7e.init`, `Params.init` | No missing algorithm found |
| Seven bc7e quality presets, linear/perceptual metrics | `Params.ultrafast` through `slowest`; numeric/named CLI presets | All preset/metric pairs exercised by differential check |
| bc7e block/batch compression | `compressBlock`, `compressBlocks`, threaded wrapper | SSE2 exactness target; AVX2 lane equivalence deliberately excluded |
| bc7e custom parameter fields | Public `Params` | Presets do not exhaust the custom parameter space |
| Scalar bc7enc initialization and compression | `bc7enc.init`, `compressBlock`, batch/threaded wrappers | No missing compression entry-point family found |
| Scalar linear/perceptual parameter initialization | `Params.initLinear`, `initPerceptual`, weight setters | C++ member `clear`/printing helpers are not mirrored verbatim |
| Scalar masks, partitions, effort and weights | Public `Params` | Not all arbitrary field combinations independently exercised |
| Scalar least-squares, filterbank, forced alpha/selectors | Public parameter fields | CLI exposes a subset; library access is the intended route for advanced fields |
| Scalar mode-6 quantization, mode-1 p-bit bias, p-bit weighting, mode error weights and low-frequency partitions | Public fields and reduced-entropy policy | Reduced-entropy CLI policies exist; arbitrary combinations remain a coverage limit |
| rgbcx initialization and four BC1 interpolation models | Port initialization and approximation variants | Checked across ideal, round4, NVIDIA and AMD decoding |
| BC1 quality-level encoder, including hidden level 19 | `encodeBc1` | Present |
| BC1 flags/orderings, forced selectors and solid-color helpers | `encodeBc1LowLevel`, `encodeBc1Force`, `encodeBc1SolidBlock` | Full parameter Cartesian product is not tested |
| BC3 basic alpha and HQ alpha variants | `encodeBc3Basic`, `encodeBc3`, `encodeBc3WithFlags` | Basic and HQ must not be conflated in API inventories |
| BC4 basic/HQ, mode flags, radius, forced selectors and error result | `encodeBc4Basic`, `encodeBc4Hq` | Arbitrary input stride absent: G01 |
| BC5 basic/HQ and channel selection | `encodeBc5Basic`, `encodeBc5Hq` | Arbitrary input stride absent: G01 |
| BC1 palette and block decode; preserve-alpha behavior | `decodeBc1Colors`, `decodeBc1`, `decodeBc1Into` | Present |
| BC3 decode | `decodeBc3` | Present |
| BC4 values and channel-preserving decode | `decodeBc4Values`, `decodeBc4`, `decodeBc4Into` | Arbitrary destination stride absent: G01 |
| BC5 decode with destination channels | `decodeBc5`, `decodeBc5Channels` | Arbitrary destination stride absent: G01 |
| BC7 decoder | Reference-style `decodeBlock` and `decodeBlockFast` | Invalid mode handling tested; random accepted blocks are not exhaustive |
| ERT low-level entropy reduction | `ert.reduceEntropy` | Present |
| Smooth/ultrasmooth block scales and adjustment | `computeBlockMseScales`, `adjustMseScales` | Present |
| Format-level RDO orchestration | `ert.applyLevel`, settings and tool pipeline | Present, including parallel splitting and sequential override |
| RDO lambda/lookback/scales/relative movement/two matches/zero handling | Params/Settings and CLI controls | No missing knob family identified |
| RDO retained object getters and pre-RDO results | Composed by caller | G02 |
| C++ color/block structs, constructors, member accessors and print helpers | Zig arrays, structs, defaults and report functions | Not a source-compatible C++ utility library |
| Upstream image container and general math/file utility library | Required behavior reimplemented in Zig modules | No wholesale utility-library API port |
| C or C++ binary ABI/header | No installed ABI facade | Integration feature absent; Zig-native module is the shipped library interface |

An absent C ABI is not a regression against the stated Zig module contract.
It would be required if “drop-in library replacement” meant relinking an
existing C/C++ application without changing its integration.

## Complete upstream CLI option-family inventory

This table covers the switch cases and nested `-h`/`-z` branches in the pinned
`test.cpp`. It maps behavior, not identical spelling or parsing quirks.

| Upstream option | Port behavior | Difference or omission |
|---|---|---|
| `-G` | `--sweep LIST` | Same fifteen-lambda purpose; output controlled by `--report` or stdout |
| `-q` | No matching quiet switch | Port emits a short success status; exact quiet behavior is absent |
| `-U` | `--bc7-encoder bc7e` | Default engine |
| `-C` | `--bc7-encoder scalar` | Present |
| `-e` | `--reduced-entropy` | Requires scalar engine explicitly |
| `-hl` | `--bc45-hq off` | Present |
| `-h6`, `-h8` | `--bc45-modes 6` / `8` | Present |
| `-hr` | `--bc45-radius` | Present; invalid values rejected rather than silently clamped |
| `-6` | `--scalar-mode6-only` | Present |
| `-1`, `-3`, `-4`, `-5` | `--pixel-format` | Present; BC7 remains default |
| `-y` | `--flip-y` | Present |
| `-a` | `--alpha-from` | Green-channel alpha mask, shared top-left region; separate argument syntax |
| `-X`, `-Y` | `--bc4-channel`, `--bc5-channels` | Present |
| `-f` | DDS always uses DX10 | Legacy DX9 DDS output absent |
| `-u` | `-u`/`--preset` for bc7e; `--scalar-uber` for scalar | Scalar and bc7e effort controls separated |
| `-L` | `--bc1-level` | Present, including level 19 |
| `-g` | No decoded PNG unless `--unpack` is requested | Same suppression result is default |
| `-s` | `--perceptual` | RDO follows upstream's forced-linear policy |
| `-p` | `--scalar-max-partitions` | Present |
| `-n`, `-m`, `-r` | `--bc1-approx nvidia`, `amd`, `ideal_round4` | Present |
| `-z` plus numeric lambda | `--rdo-lambda` | Present |
| `-zt` | `--rdo-sequential` | Present; parallel ERT is implemented |
| `-zd` | `--rdo-debug` | Diagnostic presentation differs |
| `-zq` | `--reduced-quant-mode6 off` | Present |
| `-zw` | `--reduced-weight-modes off` | Present |
| `-zp` | `--reduced-low-freq-partitions off` | Present |
| `-zo` | `--reduced-pbit1-weighting off` | Present |
| `-zm` | `--rdo-relative on` | Present |
| `-zn`, `-ze` | `--rdo-two-matches on` / `off` | Present |
| `-zu` | `--rdo-ultrasmooth off` | Present |
| `-zb` | `--rdo-smooth-scale` | Present |
| `-zc` | `--rdo-lookback` | Present |
| `-zv` | `--rdo-max-smooth-stddev` | Present |
| `-o` | Output beside source by default | Port `-o FILE` instead selects a filename |
| `-b`, `-c` | Leave `--bc1-transparent-black` / `--bc1-3color` off | These capabilities are opt-in in the port, on by default upstream |
| `-v` | `--csv FILE` | Present, including stdout; concurrent append defect F02 |
| Default decoded image and statistics | `--unpack`, `--report` | Opt-in; not the same default side effects or console transcript |

Quality reports include channel/pooled errors, PSNR, RMSE, maximum error,
deflate size/rate, PSNR-per-bit and BC7 mode counts. Deflate numbers are not
miniz-byte-equivalent: the mandated Zig implementation changes the compressor.
The original ships with `COMPUTE_SSIM (0)`; lack of SSIM is not missing
behavior from that executable.

## Other deliberate exclusions and product boundaries

| Area | Current boundary | Classification |
|---|---|---|
| AVX2 lane-dependent output | SSE2 is the exactness oracle | Explicit exactness decision; not a failing SSE2 port |
| Hand-written SIMD for scalar paths | Scalar algorithms with block threading | Performance opportunity, not missing format support |
| Signed BC4/BC5 | Not encoded/decoded | Pinned rgbcx does not provide it either |
| BC2 and BC6H | Not encoded | Outside this upstream encoder's supported set |
| Arbitrary container-to-PNG CLI input | No standalone decode mode | Existing `--unpack` operates during encoding |
| DDS | DX10, supported 2D formats/mips | No legacy DX9 output, arrays, cubemaps or volume textures |
| KTX2 | Supported uncompressed-container BC payloads/mips | No supercompression, arrays, cubemaps or volume textures |
| Image inputs | PNG | Other image file formats are not a declared general-purpose import surface |
| PNG implementation | Own Zig reader/writer | lodepng is intentionally not ported |
| Compression measurement | Zig zlib / external benchmark compressors | miniz is intentionally not ported |
| Mips and sRGB | Added port functionality | Must be checked independently; upstream parity alone cannot validate additions |
| Releases | Linux x86_64 and aarch64 binaries | No published Windows/macOS binary package in this release scheme |
| Language integration | Zig module | No stable C ABI/static-library integration facade |

These items are all visible limitations, but counting each as a bug would
misstate the agreed scope. A request to implement them should reopen the
owning decision or contract rather than treating an old scope choice as an
unexplained omission.

## Fresh verification and what it proves

All commands below ran on the frozen source unless explicitly noted otherwise.
The tables report observed success, not results inherited from older reports.

| Check | Result and reach |
|---|---|
| Formatter and docs checker | Passed; frozen documentation catalog had 87 pages |
| `zig build test` | Passed in Debug, ReleaseFast and ReleaseSafe |
| ReleaseSafe executable and PSNR build | Passed |
| `tools/cli-checks.sh` | Passed, zero failures; invalid options, alias protection, outputs, reports, sweeps, CSV and special output files |
| `tools/psnr-checks.sh` | Passed, zero failures; DDS/KTX2/raw payloads, selected levels, formats and invalid input |
| `tools/docs-check-test.sh` | Passed, zero failures; checker acceptance/rejection cases |
| `tools/build-reference.sh` | Fresh SSE2 and AVX2 reference builds succeeded |
| `tools/compare.sh` | 56 bc7e image/preset/metric combinations passed |
| `tools/compare-bc45.sh` | 10 BC3/4/5 HQ/basic/mode/radius combinations passed |
| `tools/compare-scalar.sh` | 5 scalar/reduced-entropy configurations passed |
| `tools/compare-rdo.sh` | 24 format/metric/channel/approximation comparisons passed |
| `tools/fuzz-compare.sh 6` | Passed, zero failures; seeded random-image option sweep |
| `tools/compare-decode.sh 65536 20261118` | 11 comparisons of 65,536 blocks each; all passed, including 65,536 accepted BC7 blocks |
| `tools/compare-png.sh` | 29 PNG fixtures passed against the reference; grayscale/palette/RGB/RGBA, depths, transparency and interlace cases |
| `tools/compare-containers.sh` | Passed all 50 cases using Khronos KTX 4.4.2; even/odd/thin/wide, formats, sRGB and mip chains plus single levels |
| Windows/macOS cross-builds | x86_64 Windows and aarch64 macOS builds passed; not runtime tests |
| Linux release archives | x86_64 and aarch64 packaging scripts passed, producing archives and checksums |
| Package whitelist test | Failed as described in F01; default packaged executable build succeeded |
| Later revision `ef21176` | Formatter, default test suite and PNG differential check passed after PNG changes; not a second full encoder matrix |

The decoder run covers 720,896 format/variant block comparisons. Random block
coverage is useful because it reaches patterns that encoders may never emit,
but it does not exhaust the 64-bit or 128-bit block space.

### Fresh rate/quality measurements

`tools/measure-rdo.sh` used the generated 70-by-46 rose fixture at lambda 1.
These results verify that the pass still reduces measured size on this sample;
they are not a promise about all images.

| Encoder | zlib bytes before → after | zstd bytes before → after | PSNR before → after, dB |
|---|---:|---:|---:|
| BC1 | 1669 → 1598 | 1671 → 1602 | 29.742 → 29.627 |
| BC3 | 1892 → 1841 | 1726 → 1689 | 30.991 → 30.904 |
| BC4 | 1739 → 1676 | 1742 → 1655 | 39.693 → 38.898 |
| BC5 | 3424 → 3238 | 3424 → 3224 | 40.537 → 39.975 |
| bc7e | 3467 → 3194 | 3470 → 3178 | 39.632 → 36.788 |
| Scalar BC7 | 3462 → 3056 | 3470 → 3041 | 37.411 → 34.810 |

PSNR channels are RGB for BC1, RGBA for BC3/BC7, R for BC4 and RG for BC5.
`tools/measure-reduced-entropy.sh` used `src/bc7e/fixtures/mixed_128x64.png` and measured 512 blocks: zlib bytes 874 → 858
(1.83% reduction), pooled RGBA PSNR 52.245 → 49.119 dB.

## Remaining verification work, separate from confirmed defects

1. **API-level differential coverage.** Preset success does not establish all
   combinations of forced selectors, custom masks/weights, flags/orderings,
   unusual strides once added, and RDO parameters. Expand direct API tests
   systematically instead of relying solely on CLI configurations.
2. **Failure and concurrency coverage.** Sequential file tests do not cover
   concurrent append, external path replacement between validation and use,
   every allocation failure, or thread creation failure. F02 is a concrete
   defect; the other cases are verification limits, not asserted bugs.
3. **Platform execution evidence.** CI contains native Windows/macOS jobs.
   This local audit did not execute on those operating systems or inspect a
   new remote CI result. Cross-compilation must not be described as native
   execution. Likewise, an aarch64 package build is not an aarch64 runtime test.
4. **Distribution consumption.** F01 demonstrates why full-checkout CI is
   insufficient. Check the actual Zig package contents and an external module
   consumer; validate binary archives independently of source packages.
5. **Large and adversarial inputs.** Unit and malformed-input tests cover
   selected boundaries; they do not prove bounded resource use for all
   hostile dimensions, chunk layouts, compressed streams and filesystem types.
6. **Performance representativeness.** This audit reran rate/quality checks,
   not a new cross-machine speed study. Existing speed reports remain dated
   measurements with their own fixture, CPU and reference-build qualifications.
7. **Latest-tree coverage.** The later PNG commits passed a fresh PNG
   differential run, but the full encoder/RDO/container matrix still belongs
   to the frozen revision. Keep those evidence boundaries explicit.
8. **Completeness documentation.** Maintain a signature-level mapping for the
   library and the CLI inventory above. Give every intentional omission an
   explicit disposition; do not let “the primitives exist” stand in for an
   integration contract.

## Recommended order

Fix F01 and F02 first because they break advertised testing and data retention.
Correct F03 so subsequent reviews use the actual scope. Resolve G01 and G02
as explicit API commitments: implement the wrappers/result interface if full
upstream convenience is intended, or document the necessary caller adaptation.
Then expand direct API and distribution tests, followed by platform runtime
and broader corpus evidence. Keep deliberate exclusions separate from that
bug backlog.
