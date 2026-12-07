---
kind: report
---

# Port review, sixth audit

**Kind:** `report`

## Verdict

Reviewed frozen commit: `cca6942e27bb67e2809271bbc0370e7f31b4b829`.
The workspace was clean when it was archived. All compilation, fixtures,
comparisons and reproductions in this report ran against that separate archive,
so subsequent workspace edits cannot change the source behind these results.

The port passes its ordinary exactness checks and the fresh random differential
sweeps. Nevertheless, this audit confirms a destructive file-alias bug and a
public ERT argument-validation panic. It also identifies a large-image bound
missing from the new PNG writer and an overstated KTX2 parser guarantee.
These findings prevent an unconditional clean verdict.

All four findings from review 5 are addressed: the library module receives the
optimization setting, PSNR accepts the container variants, the public root
rejects 32-bit targets, and the mip policy is corrected. The fresh compiler
summary confirms that all three test executables really compile in ReleaseFast.

## B01 — File aliases bypass overwrite protection

**P1. Reproduced twice.** `src/tool.zig`, `parseArgs` path checks and the
container/unpack `createFile` calls.

`std.fs.path.resolveAlloc` normalizes path spelling; it does not establish
filesystem identity. Comparing those strings misses symbolic links, hard links,
and paths through aliased parent directories. The later `.truncate = true`
opens follow those aliases.

Observed outcomes on disposable copies of `rgba8_5x4.png`:

1. A symbolic-link output named `alias.dds` pointed to the source PNG.
   Encoding exited 0; the source's first four bytes became `DDS `.
2. The container and unpack paths were pre-existing hard links to the same
   file. Encoding with `--unpack` exited 0 and printed success for both paths;
   the purported DDS file instead began with the PNG signature.

The second case corrupts the primary artifact even without modifying the source.
The first loses the original image. Existing tests cover lexical aliases such
as `./`, but not these filesystem aliases.

Reproduce the source-overwrite case from the repository root after building.
The commands allocate a disposable directory and copy the fixture before testing:

```bash
audit_case=$(mktemp -d)
cp src/png/fixtures/rgba8_5x4.png "$audit_case/source.png"
ln -s source.png "$audit_case/alias.dds"
zig-out/bin/bc7enc "$audit_case/source.png" -o "$audit_case/alias.dds"
od -An -tc -N4 "$audit_case/source.png"
```

Reproduce the output/unpack collision in a separate disposable directory:

```bash
audit_case=$(mktemp -d)
cp src/png/fixtures/rgba8_5x4.png "$audit_case/source.png"
touch "$audit_case/output.dds"
ln "$audit_case/output.dds" "$audit_case/unpack.png"
zig-out/bin/bc7enc "$audit_case/source.png" -o "$audit_case/output.dds" --unpack "$audit_case/unpack.png"
od -An -tx1 -N8 "$audit_case/output.dds"
```

Compare existing file identities before truncation, including every pair of
input/container/unpack paths. Resolve symlinked parent paths for destinations
that do not yet exist. Prefer temporary output files and replacement semantics
that cannot truncate an aliased input; define how symlinks are handled. Add CLI
regressions asserting original bytes survive rejected aliases. Consider the
check/open race when selecting the implementation, rather than treating a
string comparison as a filesystem guarantee.

## B02 — Public smooth-block classifier overflows before rejecting its grid

**P2. Reproduced.** `src/ert.zig:792`, `computeBlockMseScales`.

The two u32 dimensions are promoted to usize, and their product fits a 64-bit
usize. Multiplying that product by 16 does not necessarily fit. The function
checks `block_pixels.len < total_blocks * 16` with ordinary multiplication,
so an empty pixel slice and dimensions `0xffffffff, 0xffffffff` panic with
`integer overflow` instead of returning `LengthMismatch`.

A focused `zig test` called the public function with `std.testing.allocator`,
an empty pixel slice, and those two dimensions. The process aborted at line
792 before allocating anything. This is independent of the already-fixed
`applyLevel` grid check: callers can invoke the helper directly.

Use checked multiplication or compare `total_blocks` against the available
complete 16-texel blocks before multiplying. Retain a zero-grid check and add
boundary tests that require an error without allocating a huge image. The CLI
cannot normally reach this case; it is a library validation defect.

## B03 — PNG writer has no compressed chunk-size bound

**P2. Source-confirmed boundary issue; not reproduced with a multi-gigabyte
allocation.** `src/png.zig`, `encode` and `writeChunk`.

The new writer permits dimensions up to 2^24 per axis, compresses every row
into a single growable buffer, and emits that entire buffer as one IDAT.
`writeChunk` narrows `data.len` to u32 with an unchecked `@intCast`. The
per-axis checks do not constrain the compressed byte count. If it exceeds
u32's range, a safe build traps after the PNG signature and IHDR have already
been emitted. PNG limits chunk data to 2^31-1 bytes, so merely checking the
u32 cast is insufficient. See the [W3C chunk layout specification](https://www.w3.org/TR/png-3/#5Chunk-layout).

Split the zlib stream into bounded IDAT chunks, preferably while streaming,
or impose and document a validated output-size bound and return a named error.
A helper-level chunk-splitting test can cover the length boundary without
allocating gigabytes. Keeping all compressed output in memory also adds peak
memory proportional to the image; that is an implementation cost, not itself
a correctness failure.

This finding concerns the public writer's accepted dimension range. No ordinary
fixture or CLI unpack output failed in this run.

## B04 — KTX2 header parser promises more payload validation than it performs

**P3. Source-confirmed contract/comment mismatch.** `src/ktx2.zig`,
`parseHeader` documentation and implementation.

Its comment says level data are checked to be inside the file. The function
checks the header, index area implied by the DFD offset, and the DFD bounds
and self-length; it never reads the individual level offset/length entries.
A valid header and DFD can therefore return success with out-of-file level
entries. The PSNR reader independently bounds the selected level, so this
finding is not a demonstrated PSNR crash.

Either narrow the parser's guarantee to header/DFD checks, with callers
responsible for payload validation, or validate every level entry and expected
level length before returning success. Add a crafted out-of-file level-index
case to whichever API owns that guarantee.

## Verification method and coverage

The archive contains the committed source and fixtures. It used a copied local
SSE2 upstream reference executable, SHA-256
`333896c22385056af9f8d0fe6efc97f33ad31ee7cbe445da28e76b4c96fbcab1`.
The random decoder harness freshly compiled its upstream probe from the
vendored source. The encoder reference itself was not rebuilt.

| Area | Fresh evidence | Result |
|---|---|---|
| Formatting | `zig fmt --check build.zig build.zig.zon src tools` | Passed |
| Documentation structure | `zig build docs-check` | 75 pages passed before this report |
| Debug suite | `zig build test --summary all` | 95/95: 86 library and nine PSNR tests |
| Optimized suite | `zig build test -Doptimize=ReleaseFast --summary all` | 95/95; all three binaries reported fast compilation |
| Native checked build | `zig build -Doptimize=ReleaseSafe` | Passed |
| ARM release packaging | `bash tools/dist.sh aarch64-linux` with a disposable output directory | Static binary and checksum-bearing tarball built; not executed on ARM |
| CLI | `bash tools/cli-checks.sh` | All cases passed, including unpack and argument bounds |
| bc7e presets/metrics | `bash tools/compare.sh` | 56 comparisons passed |
| RDO formats/options | `bash tools/compare-rdo.sh` | 24 comparisons passed |
| Scalar CLI options | `bash tools/compare-scalar.sh` | Five comparisons passed |
| BC3/4/5 modes and radius | `bash tools/compare-bc45.sh` | Ten comparisons passed |
| Random/odd/extreme image sweep | `bash tools/fuzz-compare.sh 4` | 386 comparisons, failures=0 |
| Random decoder sweep | `bash tools/compare-decode.sh 65536 20261115` | 720,896 blocks across eleven comparisons, failures=0 |
| Measurement reader | `zig build psnr -Doptimize=ReleaseSafe` then `bash tools/psnr-checks.sh` | 14 cases passed |
| Docs checker regressions | `bash tools/docs-check-test.sh` | All acceptance/rejection cases passed |
| File alias reproductions | Disposable source and output files, commands above | Confirmed destructive success paths |
| ERT classifier boundary | Focused test described in B02 | Confirmed overflow panic |

The encoder sweep covers four seeded 64x64 images, five odd/small dimensions
and a curated extreme-block image, with six RDO cases. Decoder testing covers
BC1 and BC3 in four approximation modes, BC4, BC5 and BC7. Both BC7 decoder
implementations also have committed differential fixtures in the unit suite;
the fresh standalone sweep is not a second independent run of both variants.

## Fresh rate and quality measurements

`bash tools/measure-rdo.sh` used ImageMagick's 70x46 rose image and lambda 1.0.
Values are compressed payload bytes and stored-code PSNR; arrows run from
plain to RDO. Lower compressed size is better; higher PSNR is better.

| Encoder | zlib-9 bytes | zstd-19 bytes | PSNR dB | Channels |
|---|---|---|---|---|
| BC1 | 1669 → 1598 | 1671 → 1602 | 29.742 → 29.627 | RGB |
| BC3 | 1892 → 1841 | 1726 → 1689 | 30.991 → 30.904 | RGBA |
| BC4 | 1739 → 1676 | 1742 → 1655 | 39.693 → 38.898 | R |
| BC5 | 3424 → 3238 | 3424 → 3224 | 40.537 → 39.975 | RG |
| bc7e | 3467 → 3194 | 3470 → 3178 | 39.632 → 36.788 | RGBA |
| Scalar BC7 | 3462 → 3056 | 3470 → 3041 | 37.411 → 34.810 | RGBA |

`bash tools/measure-reduced-entropy.sh` used the committed mixed 128x64 image,
512 blocks. Scalar reduced entropy changed zlib-9 from 874 to 858 bytes
(1.83% smaller), and RGBA PSNR from 52.245 to 49.119 dB. These are measurements
of these images and settings, not guarantees that RDO always reduces size.

## Completeness and limits

All six roadmap modules are implemented. The prior findings are resolved in
this frozen tree. The CLI now includes unpacked PNG output and block-parallel
BC1/3/4/5 encoding; earlier reports describing those encoders as sequential
are historical, not current limitations. ERT remains sequential by decision.

This audit expands beyond fixture reruns into independent decoder probes,
random encoder images, file-identity reproductions and fresh quality/size
measurements. It does not claim exhaustive parameter coverage, formal proof,
or every compiler/CPU target. No Khronos KTX executable was available, so no
fresh independent KTX conformance result is claimed. No multi-gigabyte PNG
reproduction was attempted. No new throughput benchmark or upstream encoder
rebuild was performed.

Fix B01 first because it destroys files on an apparently successful invocation.
Fix B02 at the public helper boundary. Define a bounded or streaming PNG
output strategy for B03, and align the KTX2 parser's documented responsibility
with its implementation for B04. Passing ordinary compression comparisons
does not address these file-handling and boundary failures.
