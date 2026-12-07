---
kind: report
---

# Port completeness review, 7 December 2026

**Kind:** `report`

The audit reproduced a compile failure in the BC7 reference harness. It also measured the expected effect of the more accurate 16-bit PNG conversion on the encoded bytes. The shipping Debug CLI matched the SSE2 reference on all 56 eight-bit fixture combinations. The separately reported Debug abort remains unresolved. No crashing input or stack trace was available for this review.

The reviewed source was `0db81b1e5e14dfbb72bffa7404558514d00b67e3`, with Zig 0.17.1 on Linux x86-64 and upstream pin `b9438627eef73a1157e84201b6fa6eb2ffd6d9f0`. The checkout initially lagged its local origin/main by 126 commits. This review used the newer revision. Concurrent edits to release documentation and packaging are outside these conclusions. The comparisons used the already-built local SSE2 reference. They do not establish a fresh reference build's provenance.

## Findings and closure criteria

1. **High priority for release verification.** Building `raw-bc7` in ReleaseFast fails at line 125 of `tools/raw-bc7.zig`. The thread-limit check multiplies two identifiers removed when the program switched to the shared block layout. The compiler reports an undeclared `blocks_x`. The tool already computes the block count from the output length later in the same function. This blocks the standard exactness script before its first comparison, and prevents fresh benchmark measurements using this executable. Both normal unit-test modes pass with this defect present. Derive the count once from the packed buffer, build the harness, then run its byte-comparison script and exercise an explicit worker count above the block count.
2. **Intentional accuracy improvement for 16-bit PNG inputs.** The reader rounds samples with `(raw + 128) / 257`. Upstream lodepng takes the high byte. An ImageMagick 64×64 16-bit grayscale gradient produced **448 differing bytes out of 4,096** in the BC7 level-zero payload at preset 6, linear, one port worker. The comparison excluded the 148-byte DDS headers. All 33 PNG reader comparisons passed because their oracle is ImageMagick. Across all 65,536 possible input values, rounding reduces the maximum conversion error from 0.992 to 0.498 of an 8-bit step. The port keeps this behavior. [PNG contract](../contracts/png-input.md)
3. **Unresolved user-reported BC7 Debug abort.** On the audited revision, all 196 Debug tests passed. Four images × seven presets × two metrics also encoded successfully through the Debug CLI. Those 56 cases used one worker. They do not cover the reporter's application, allocator, custom parameters, worker settings or input. The abort cannot be assigned to the harness compile error. Evidence needed to close it is the failing command or library call, input or reduced block, and first application frame, followed by a regression using that path.
4. **Documentation erratum.** The November verification report introduces “Three findings” and enumerates four, including the reference-tree cleanup. Its platform and billing observations are historical. The ninth report's Linux-only release description also predates today's five-target release workflow. Use the workflow to identify configured targets and actual run artifacts to establish which binaries shipped. [Historical verification](2026-11-17-verification.md)

## Surface inventory and remaining differences

| Area | Current implementation | Missing capability or evidence |
|---|---|---|
| bc7e | Seven presets, two metrics, custom parameters, single-block, batch and threaded encode, x86 kernels | SSE2 is the exactness target. AVX2 lane-dependent upstream bytes differ by design. Full custom parameter and hardware combinations remain unverified. |
| Scalar BC7 | Separate encoder, mode masks, forced selectors, partition limits, reduced-entropy policies and custom weights | Five fresh scalar configurations passed. They cover a subset of the public parameter space. |
| BC1 and BC3 | Quality levels, low-level flags and selectors, basic and HQ alpha, approximation variants | CLI defaults for three-color and transparent-black differ from upstream. Matching defaults matters in comparisons. |
| BC4 and BC5 | Basic/HQ channel encode, mode/radius settings and strided encode/decode | Earlier arbitrary-stride gap closed. Signed variants have no encoder/decoder in pinned rgbcx. |
| Block decoding | BC1/3/4/5, BC7 reference and fast decoder; fast BC7 implementation can be copied with its tables | Random block comparisons sample the format space. Hardware coverage does not extend to every vendor or mip. |
| ERT and RDO | Level processing, scales, lambda, match controls, sequential and parallel ranges | Caller owns pre-RDO copies. Results on large levels depend on the worker split. No drop-in stateful C++ encoder object. |
| Library integration | Zig modules, caller-owned buffers and explicit pipeline steps | No equivalent installed C/C++ ABI facade. General upstream image classes, member accessors and parameter printers are not mirrored. |
| Source images | PNG, palette/transparency/interlace handling, alpha mask, vertical flip, mip generation, sRGB | Non-PNG imports are outside the CLI surface. The reader bounds dimensions and texel count and does not fully validate ancillary payloads. See the 16-bit discrepancy above. |
| DDS | DX10 output; PSNR harness also reads legacy DXT1/DXT5/ATI1/ATI2-family headers | No legacy DDS output. Reader support in the quality harness does not provide a standalone container-to-PNG CLI. |
| KTX2 | 2D BC payloads, linear/sRGB variants and mip chains | No general array, cube, volume or supercompressed texture pipeline. This run did not independently validate KTX2 files with Khronos tools. |
| CLI compatibility | Pixel formats, engine/preset, BC controls, RDO options, masks, reporting, sweeps and CSV | Original short-option syntax, quiet mode, default unpack/report side effects and output selection are not a drop-in match. See the option-by-option inventory below. |
| Quality and rate | PSNR, error statistics, histogram, deflate rates, PSNR-per-bit and sweeps | Exact miniz compressed sizes are outside the project rules. Upstream disables SSIM in its shipping CLI. |
| Packaging and release | Zig dependency package and standalone archives; release workflow names x86-64/ARM64 Linux, x86-64 Windows and x86-64/ARM64 macOS | Local tests cannot certify signing/attestation, a published artifact, native execution on all five targets or an engine importing the output. |
| Other formats and performance | BC1/3/4/5/7 are the implemented families | BC2 and BC6H are outside this encoder port. Prior speed ratios describe their original CPUs, images and builds. The broken timing harness blocks a fresh equivalent measurement. |

The upstream CLI mappings by individual option, including every nested HQ and RDO switch, are in the [ninth audit](2026-11-15-port-review-9.md). Its library table is superseded on strided BC4/5 by the [fix disposition](2026-11-16-review-9-fixes.md). The package test now has a checkout-tools guard, concurrent CSV rows use a lock, and the pre/post-RDO ownership model is documented in the [composition decision](../decisions/0007-rdo-composition.md). The locking fallback on filesystems without lock support remains a limitation. Exactness and intentional scope decisions are recorded in the [scope decision](../decisions/0006-scope-remainder.md).

## Fresh verification

| Check on the audited revision | Observed outcome |
|---|---|
| Zig formatting, ReleaseSafe executable build | Passed |
| Debug and ReleaseFast unit suites | 196/196 in each mode |
| Package whitelist and external Zig consumer | Packaged tree built and tested. A downstream program imported it and produced the expected block. |
| CLI integration | 106 named cases passed |
| Standard bc7e comparison | Build failed before comparing any bytes |
| Independent Debug bc7e CLI comparison | All 56 DDS payloads matched upstream |
| BC1/3/4/5 option comparisons | 22 passed |
| Scalar BC7 comparisons | 5 passed |
| RDO comparisons | 24 passed |
| Block decoders | 11 format/variant comparisons passed, including 4,096 accepted BC7 blocks |
| PNG versus ImageMagick | 33 passed |
| 16-bit PNG through both complete encoders | 448 payload bytes differed |

The independent bc7e run used the mixed, noise, alpha-gradient and opaque fixtures from the reference harness. For each, the Debug executable used numeric presets 0 through 6, explicit linear/perceptual metric and one worker. The reference used the matching preset and metric and suppressed PNG output. A byte comparison started at byte 149 of each DDS. This bypasses only the broken raw harness and exercises the PNG-to-DDS application path.

To repeat the 16-bit case from a checkout with the SSE2 reference built, use a fresh temporary directory for the inputs and outputs. The last command prints the differing-byte count.

```bash
work=$(mktemp -d)
zig build -Doptimize=Debug --prefix "$work/zig"
magick -size 64x64 gradient: -depth 16 -define png:bit-depth=16 "$work/gradient.png"
"$work/zig/bin/bc7enc" --threads 1 -o "$work/port.dds" "$work/gradient.png"
zig-out/reference/bc7enc -q -g -u6 "$work/gradient.png" "$work/reference.dds"
cmp -l <(tail -c +149 "$work/port.dds") <(tail -c +149 "$work/reference.dds") | wc -l
```

## Evidence still missing

- A reproducer for the reported abort and verification of its fix through the same entry point.
- A successful build and reference run of the current raw benchmark, including its worker-cap branch.
- Native runtime results tied to this exact revision on Windows, macOS and ARM64, and release artifact verification from a tagged run.
- Independent DDS validation, broader GPU/engine interoperability, and independent decoding of lower BC1–BC5 mip levels. Historical evidence includes one AMD GPU and external decoders. [Verification scope](2026-11-17-verification.md)
- Broader custom-parameter, allocation-failure, worker-spawn-failure and concurrency evidence. Ordinary CLI, unit and differential passes cannot certify all combinations.
- Current performance and memory measurements on representative production images. No new benchmark timing or cross-platform speed claim is made here.
