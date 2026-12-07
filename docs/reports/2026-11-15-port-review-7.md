---
kind: report
---

# Port review, seventh audit

**Kind:** `report`

## Verdict and source identity

Reviewed commit: `041eb6df6839cc644945fa79e5af540c0e558a7f`.
The tree was clean when archived. All implementation tests and reproductions
ran in a separate frozen source archive, with independent build outputs.

Two new issues were reproduced: a long valid output path makes a completed
encode exit as a failure, and the public image API accepts an empty-width image
that crashes during mip generation. No upstream encoder or decoder mismatch
was found in the fresh comparisons. The sixth review's four findings are
addressed in this source.

This audit includes independent PNG and KTX2 validation, a larger deterministic
encoder sweep, a fresh decoder seed, thread-count comparisons, and fresh
rate/quality measurements. It remains a bounded audit, not a proof that every
input and parameter combination is correct.

## C01 — Successful output becomes an error when its path exceeds a message buffer

**P2. Reproduced.** `src/tool.zig`, final status formatting in `run` and the
analogous unpack status message.

The container is written and flushed before its status line is formatted into
`line_buffer: [256]u8`. `std.fmt.bufPrint` returns `NoSpaceLeft` when the valid
output pathname plus the status text exceeds that buffer. The `try` propagates
this formatting error to the root handler, which reports `bc7enc: NoSpaceLeft`
and exits 1. That error suggests a storage problem although the output is
already complete. The unpack message has the same fixed-size pattern.

The reproduction used a 5x4 fixture and six nested directories with 52-byte
components. The directory pathname was 337 bytes. The CLI exited 1, but the
output was a complete 180-byte DDS beginning with `DDS `. Every component and
the total path were valid on the host filesystem.

Run from the repository root after building; the commands create a disposable
output tree:

```bash
audit_long=$(mktemp -d)
for i in 1 2 3 4 5 6; do
    audit_long="$audit_long/abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnop"
done
mkdir -p "$audit_long"
zig-out/bin/bc7enc src/png/fixtures/rgba8_5x4.png -o "$audit_long/result.dds"
wc -c "$audit_long/result.dds"
```

Format directly to the output writer, use allocator-backed formatting, or
otherwise ensure informational path rendering cannot fail due to an arbitrary
small buffer. Cover both container and unpack status paths with valid long
paths, requiring exit 0 and independently valid output. This finding is about
message capacity, not a general request to suppress real stdout write errors.

## C02 — Empty images are accepted by the constructor but unsafe for mip generation

**P2, public API validation/contract gap. Reproduced.** `src/image.zig`,
`Image.init`, `generateMips`, `averageRegion` and `Image.at`.

`Image.init(0, 2, &empty_pixels)` satisfies the constructor's only assertion:
pixel length equals width times height. `generateMips` then creates a 1x1 next
level. Its minimum-one region endpoints cause it to sample pixel zero from
the empty source. A focused Debug test aborted at `Image.at` with
`index out of bounds: index 0, len 0`.

The reproduction used a zero-length `[0][4]u8`, the dimensions above and
`std.testing.allocator`, then called `generateMips` in `.linear` space. The
failure happens before the caller receives a chain. The helper
`flipVertically` explicitly handles empty dimensions, so there is not currently
a consistent empty-image policy across the exported image surface.

PNG input already rejects zero dimensions; this is not reachable through an
ordinary valid CLI image. Define the public policy: either reject empty images
at construction or return an explicit error from mip generation. If positive
dimensions are a caller precondition, state and enforce it at the boundary
rather than allowing construction and failing later inside sampling. Add
0x0, 0x2 and 2x0 cases that verify the chosen behavior, plus the existing 1x1
valid case. Do not silently generate nonempty pixels from an empty source.

## Prior findings checked

| Sixth-review finding | Current state |
|---|---|
| B01: source/container/unpack aliases could destroy files | Output handles are opened without truncation, compared against the input and each other, then truncated through the checked handles. Symlink, hard-link, parent-alias and unpack/source regressions passed. |
| B02: ERT classifier grid multiplication overflowed | Validation divides the available texel length before comparing the block count. The committed extreme-grid regression passed in Debug and ReleaseFast. |
| B03: a PNG IDAT could exceed its length field | The compressed stream is split into bounded IDAT chunks. Chunk length/CRC/concatenation tests passed. Compression still buffers the stream in memory, as documented. |
| B04: KTX2 header parser overstated payload validation | Its documented scope now excludes individual level payload validation; the PSNR level reader owns those checks and its crafted-header tests passed. |

The file-identity fallback still has the explicitly documented inode-only
behavior where device identity is unavailable. This audit did not inject
per-handle statx failures or certify behavior on every operating system.

A minor comment remains stale in `src/png.zig`: the module/function prose says
one IDAT although the implementation and owning PNG contract now describe
chunked output. This does not reopen B03; update those comments as maintenance.

## Fresh verification

All commands below refer to the frozen source root. The encoder oracle was the
existing local SSE2 reference, SHA-256
`333896c22385056af9f8d0fe6efc97f33ad31ee7cbe445da28e76b4c96fbcab1`.
The standalone decoder harness compiled its upstream probe from the vendored
source. The encoder reference executable was not rebuilt.

| Command or procedure | Coverage | Result |
|---|---|---|
| `zig fmt --check build.zig build.zig.zon src tools` | Source/build formatting | Passed |
| `zig build docs-check` | Documentation catalog, links and metadata | 77 pages passed before this report |
| `zig build test --summary all` | 89 library tests and nine PSNR tests | 98/98 passed |
| `zig build test -Doptimize=ReleaseFast --summary all` | Same tests; all test executables reported fast compilation | 98/98 passed |
| `zig build -Doptimize=ReleaseSafe` | Native checked release binary | Passed |
| `bash tools/dist.sh aarch64-linux` with a disposable output directory | ARM cross-build, static binary packaging and checksum | Passed; binary not run on ARM hardware |
| `bash tools/cli-checks.sh` | Argument/error, identity, output, unpack and selected-mip cases | failures=0 |
| `bash tools/compare.sh` | Four images, seven bc7e presets, two metrics | 56 comparisons passed |
| `bash tools/compare-rdo.sh` | Two images, formats, approximation/channel/reduced-entropy options | 24 comparisons passed |
| `bash tools/compare-scalar.sh` | Default, reduced entropy, mode 6, uber and partition options | Five comparisons passed |
| `bash tools/compare-bc45.sh` | Modes, basic/HQ and radius settings | Ten comparisons passed |
| `bash tools/fuzz-compare.sh 6` | Six seeded random images, five odd/small images, one extreme-block image, six RDO cases | 462 comparisons, failures=0 |
| `bash tools/compare-decode.sh 65536 20261116` | BC1/BC3 in four approximations, BC4/5 and BC7 | 720,896 blocks, failures=0 |
| `bash tools/compare-png.sh` | Generated variants and every decodable PNG fixture versus ImageMagick | 29 cases, failures=0 |
| `bash tools/compare-containers.sh` with KTX-Software 4.4.2 | Six format variants, mixed 128x64 image, full eight-level mip chains | Khronos validation and 48 DDS/KTX2 level payload comparisons passed |
| `zig build psnr -Doptimize=ReleaseSafe` and `bash tools/psnr-checks.sh` | Containers, sRGB, BC1_RGBA, DDS/KTX2 selected levels and malformed input | 16 cases, failures=0 |
| `bash tools/docs-check-test.sh` | Checker acceptance/rejection regressions | failures=0 |
| Explicit threaded CLI comparison | All five formats, threads 1/2/7, mips and lambda 1 | All complete DDS files identical across thread counts |
| C01/C02 focused reproductions | Valid long path; empty-width image | Both failures confirmed |

For the thread comparison each format encoded
`src/bc7e/fixtures/mixed_128x64.png` using `--mips --rdo-lambda 1`, once per
thread count, followed by bytewise file comparison. This exercises threaded
base encoding and sequential RDO together. The fresh random BC7 decoder sweep
uses the ordinary decoder; the second decoder's independent fixture comparisons
remain in the unit suite.

## Fresh rate and quality measurements

`bash tools/measure-rdo.sh` used the 70x46 ImageMagick rose image at lambda 1.
Sizes are compressed payload bytes. PSNR compares stored channel codes.
Arrows run from plain output to RDO output.

| Encoder | zlib-9 bytes | zstd-19 bytes | PSNR dB | Channels |
|---|---|---|---|---|
| BC1 | 1669 → 1598 | 1671 → 1602 | 29.742 → 29.627 | RGB |
| BC3 | 1892 → 1841 | 1726 → 1689 | 30.991 → 30.904 | RGBA |
| BC4 | 1739 → 1676 | 1742 → 1655 | 39.693 → 38.898 | R |
| BC5 | 3424 → 3238 | 3424 → 3224 | 40.537 → 39.975 | RG |
| bc7e | 3467 → 3194 | 3470 → 3178 | 39.632 → 36.788 | RGBA |
| Scalar BC7 | 3462 → 3056 | 3470 → 3041 | 37.411 → 34.810 | RGBA |

`bash tools/measure-reduced-entropy.sh` on the committed mixed 128x64 image
reported 874 → 858 zlib-9 bytes (1.83% reduction) and 52.245 → 49.119 dB RGBA
PSNR over 512 blocks. These results reproduce the previous audit's numbers;
they do not establish a size improvement for every image.

## Completeness and limits

The six roadmap implementation areas and the newly added unpack/mip selection
surface are present. No missing in-scope module or new ordinary encoder-byte
mismatch was identified. The settled scope exclusions remain decisions rather
than audit findings. The production changes since the sixth audit have tests,
and that audit's concrete failures are resolved in the reviewed tree.

This audit inspected the image boundary, PNG chunking, output identity and
status paths, prior ERT bounds, container-reader responsibility, build modes,
thread determinism and the current test/oracle coverage. It does not claim
line-by-line proof of every encoder calculation or exhaustive public parameter
coverage. It did not rebuild the encoder reference, execute on ARM hardware,
exercise every OS/filesystem, inject all allocation or I/O failures, or run a
new throughput benchmark. Large compressed PNG output was verified through
chunk-splitting tests rather than a multi-gigabyte allocation.

Fix C01's status formatting and define C02's empty-image boundary. Keep the
ordinary parity and independent container checks as separate evidence: their
passing results do not remove the reproduced API and CLI failures.
