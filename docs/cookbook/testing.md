---
kind: cookbook
---

# Testing

**Kind:** `cookbook`

Run every test:

```bash
zig build test
```

On macOS and Windows, `build.zig` strips debug information from the Debug
library test binary. This avoids Zig 0.17.1's invalid LLVM debug metadata
while keeping Debug safety checks enabled.

Filter test names by substring. Repeat the flag to match any of several.
The standalone decoder smoke test still runs because it uses a separate
build of the decoder and tables:

```bash
zig build test -Dtest-filter=name
```

CI runs the same suite with `ReleaseFast`, where a test that relied on a safety
trap would fail instead of being noticeable, and again with `ReleaseSafe`, the
mode the shipped binary uses:

```bash
zig build test -Doptimize=ReleaseFast --summary all
zig build test -Doptimize=ReleaseSafe --summary all
```

The test layers, in the order a failure matters:

| Layer | Checks |
|---|---|
| Fixture equality | All 14 committed fixtures (seven presets times two metrics) encode byte for byte |
| Parameter fixtures | Four non-preset bc7e fields the reference honours at the slowest preset — the mode 4/5 rotation masks, the mode 4 index mask, `alpha_settings.use_mode4` and `mode67_error_weight_mul` — match the ISPC object over the 128x64 image, and five fields it ignores at that preset must leave the output equal to the preset's |
| Golden picture | A 128x128 picture built from integers — grain, cut-out alpha, smooth alpha — must encode to the recorded SHA-256 at each of the seven presets and two metrics, through every kernel the CPU can run and at 1, 2, 3 and 7 workers, and its decode may not have a larger squared error than recorded. The fourteen digests equal the SSE2 reference's. `tools/determinism-check.sh` repeats the suite built for plain x86-64, v2, v3 and v4 and for ARM64 under qemu, which is the evidence that the bytes do not depend on the machine |
| Encoder invariants | A solid block's bytes, determinism, thread-count equality (BC7, and the tool's BC1-BC5 split at 1 versus 4 threads), length errors |
| Decoder | BC1/BC3/BC4/BC5 match the upstream rgbcx decoder on committed fixtures — the hand-made corner blocks plus 128 seeded random blocks per format, which is where both endpoint orderings, every selector value and arbitrary endpoint pairs are pinned without the reference binary; BC7 rejects an empty block and decodes the encoder fixtures above their PSNR floors; a 4,096-block deterministic sweep of arbitrary bytes decodes or returns `InvalidBlock` without trapping, through every decoder, and compares the two BC7 decoders texel for texel across all eight modes |
| BC7 decoders | 1,024 generated blocks (128 per mode, every partition, rotation and index-selection value) match both upstream decoders texel for texel, from `src/decode_fast/fixtures/` |
| Encoder | BC1 matches the upstream rgbcx encoder at levels 0..19 and at levels 5..19 with both BC1 flags on, for all 512 blocks of the 128x64 fixture; BC3 matches `encode_bc3_hq` at levels 0, 10 and 18 with the tool's radius, and `encode_bc3` at levels 0 and 18; BC4 and BC5 match the HQ encoder on all 512 blocks, including BC4 from green, BC5 from blue and alpha, each BC4 endpoint order alone, and a radius-9 search. The wrappers match their upstream entry points on all 512 blocks too: forced-selector BC1, solid BC1, flag-taking BC3, forced-selector BC4 and basic BC5, from `src/rgbcx/fixtures/mixed_128x64_bc*_{force,solid,flags,basic}.bin` |
| Scalar BC7 | 54 configurations match `bc7enc_compress_block` block for block: 52 over the 128x64 image, transformed where the mask needs it, and 2 over a generated 16x16 bright image that crosses the p-bit-bias threshold. They cover the weights, partitions, uber levels, mode masks, per-mode uber runs for modes 1/5/7, reduced entropy, forced selectors and alpha, p-bit bias, mode 6 quantisation, each of the four per-mode error weights with `pbit1_weight` and `low_frequency_partition_weight`, an asymmetric `weights` vector, and seven two-setting combinations (reduced entropy at uber 2 and with the filterbank on, forced selectors on mode 5, mode 1 p-bit bias at uber 2, quantised mode 6 with a mode 6 weight, modes 1 and 6 without least squares, forced alpha through mode 7). A mask that enables no mode a block needs falls back to mode 6, which a case pins against the mode-6-only encoding for an opaque and an alpha block |
| ERT | 21 fixtures cover BC1 (including three-colour with transparent black and the NVIDIA decoding approximation), BC3 (including radius 5 and NVIDIA), BC4, BC5 (including a lookback below its 16-byte floor), scalar BC7 and bc7e BC7 at two lambda/lookback settings, plus one bc7e and one BC1 case that vary the settings the CLI exposes: one match, skip-zero-MSE blocks, a custom smooth scale, a wider smooth threshold and a stricter RMS ratio; all match the upstream `ert.cpp` and its unpacker |
| PNG | Twenty-one fixtures cover every colour type, 1/2/4/8/16-bit samples, all five filters, tRNS (palette, grey and RGB, including 16-bit keys) and Adam7 at 1, 4, 8 and 16 bits. Expected bytes were confirmed with ImageMagick. Fifteen committed malformed files must fail with their named errors. Separate tests reject invalid zlib header flags, a preset dictionary, an Adler-32 mismatch and bytes after the zlib stream. A deterministic prefix-and-mutation sweep over four fixtures must not panic, over-read or leak. The encoder round-trips through the reader, and the CLI's `--unpack` case checks the written file is a PNG at the source's dimensions |
| Containers | A 2,048-round mutation sweep over valid DDS and KTX2 files, plus every prefix, must return a header or an error and never trap; the DDS and KTX2 writers reject an empty level list, a chain whose first level is not the declared size, a malformed mip progression and a DDS level past the 32-bit linear-size field; their parsers reject a header a reader cannot use; KTX2 level offsets follow the format's block alignment; the written files validate with the Khronos `ktx` tool, `tools/compare-containers.sh` extracts every level raw and compares it with the DDS payload, and it pins the declared vkFormat and DXGI value for both metrics; `tools/compare-readers.sh` reads back all six formats from KTX2 files libktx wrote, so the reader is checked against another writer's header, DFD and key/value block |
| Comparison | `tools/compare.sh` against the SSE2 reference: 56 of 56 cases; `tools/compare-bc45.sh` matches the payload for the four rgbcx formats with no options at all — BC1 with the two flags that reproduce upstream's defaults, and plain BC3, BC4 and BC5 — then BC1 with each of the three non-default decode approximations and BC3 with the NVIDIA one, then BC3, BC4 and BC5 with each BC4 endpoint order alone, the fast encoder and a radius-9 search; and four cases for the options that act on the source image rather than the encoder — `--flip-y` for BC1, BC3 and BC7 and `--alpha-from` for BC3, which need ImageMagick for the generated mask and are skipped without it — twenty-two cases; `tools/compare-scalar.sh` matches five scalar CLI configurations (default, reduced entropy, mode 6 only, uber 2, partitions 0); `tools/compare-rdo.sh` matches the upstream payload for all five formats at lambda 1.0, including BC1 with its flags, all three non-default BC1 approximations, the BC4/BC5 channel options, BC7 with `--perceptual` (which the pass forces back to linear) and the scalar reduced-entropy path; `tools/fuzz-compare.sh` repeats the shipped option surface over seeded random images and odd sizes; `tools/compare-decode.sh` compares the BC1-BC5 decoders with rgbcx over random blocks through every BC1 approximation; `tools/compare-png.sh` compares the PNG reader with ImageMagick on generated colour, palette, grey, interlaced, 8/16-bit, low-bit-depth and odd-size variants |
| Quality | `tools/psnr.zig --format bc1|bc3|bc4|bc5|bc7` reproduces the upstream PSNR on the same DDS, reads any mip level (`--level N`, with that level's dimensions and source) from a DDS or KTX2 the tool wrote (or a raw payload at level 0), including the sRGB identifiers and BC1_RGBA KTX2, reads a legacy fourCC DDS for BC1-BC5 (upstream's own output), rejects a format or dimension mismatch, and decodes BC1/BC3 through `--bc1-approx` so a file encoded for a vendor decode is measured through it; `--channel r|g|b|a|rg|rgb|rgba` restricts the comparison to the channels a format carries, and a mask naming a channel the format does not store is refused; BC4 and BC5 default to the channels they carry when the option is omitted; an invalid BC7 block is named and exits 2 instead of being skipped; a 512-round mutation sweep over valid DDS and KTX2 chains reads or refuses every level without trapping; the step 4 and step 6 handoffs record the numbers |

The fixtures live in `src/bc7e/fixtures/` and are embedded with
`@embedFile`, so `zig build test` needs no external binary or working
directory. The source image is `mixed_128x64.png`; its raw RGBA and the 14
block files are committed.

## Regenerating a fixture

Only regenerate when the upstream pin changes or the fixture itself was wrong.
Build the reference, then rewrite the block files:

```bash
tools/build-reference.sh
tools/make-fixtures.sh
```

The script runs the SSE2 reference at each preset and metric and keeps the
DDS payload. A fixture change shows in `git diff`; if the encoder did not
change, the diff is a bug report.

## Regenerating the parameter fixtures

The non-preset bc7e fixtures come from the upstream ISPC object:

```bash
tools/make-bc7e-param-fixtures.sh
```

It compiles `tools/bc7e-params-probe.cpp` against
`zig-out/reference/bc7e_bc7enc.o` and writes `param_<field>.bc7` under
`src/bc7e/fixtures/` — four fixtures of 512 blocks each for the fields the
reference honours at the slowest preset. `raw-bc7` takes the same config names
with preset 6 (it rejects another preset rather than ignoring it, and lists the
names for an unknown one); the fields in that list which are not pinned are
inert in both implementations at this preset, so a hand comparison prints the
same bytes as the preset. Before writing anything it checks that the unchanged
slowest preset reproduces the committed `mixed_128x64_p6_linear.bc7`: the
probe must gather each block's 16 texels, and feeding it the image's linear
pixel stream instead encodes the wrong pixels for every block after the first
row segment — invisible unless that baseline is compared. It needs `g++` and
the reference object, and two runs must produce identical files.

## Regenerating the encoder fixtures

The BC4/BC5 fixtures come from the upstream HQ encoder:

```bash
tools/make-bc45-fixtures.sh
```

It compiles the vendored `rgbcx.cpp` into a temporary probe and rewrites the
block files under `src/rgbcx/fixtures/`.

The BC1/BC3 fixtures come from the upstream level encoder:

```bash
tools/make-bc1-fixtures.sh
```

It writes `mixed_128x64_bc1_level{0..19}.bin` with both BC1 flags off and
`mixed_128x64_bc1_level{5..19}_3color.bin` with three-colour blocks and
transparent black on, then `mixed_128x64_bc3_level{0,10,18}.bin` from
`encode_bc3_hq`'s defaults, the radius-5 file, and
`mixed_128x64_bc3_basic_level{0,18}.bin` from `encode_bc3`. It needs `g++` too.

## Regenerating the scalar BC7 fixtures

The scalar BC7 fixtures come from the upstream `bc7enc_compress_block`:

```bash
tools/make-bc7enc-fixtures.sh
```

It compiles the vendored `bc7enc.cpp` into a temporary probe and rewrites the
block files under `src/bc7enc/fixtures/`. Each file names one parameter set:
the weights, `max_partitions`, the uber level, a mode mask, the
reduced-entropy set, or one of the single knobs. Configurations whose mask
excludes one image path run on a transformed copy of the fixture: `opaque`
forces alpha to 255 so mode 1 can encode every block, and `alpha` clamps alpha
to 254 so modes 5 and 7 can. The test applies the same transform. The two
`bright_16x16_*` files and their source image come from the probe's `gen`
command, a deterministic near-white pattern that makes the mode 1 p-bit bias
cross its threshold. It needs `g++`, and two runs must produce identical
files.

## Regenerating the PNG fixtures

The decodable fixtures, their expected RGBA, and the malformed files all come
from one script:

```bash
uv run --no-project tools/make_png_fixtures.py src/png/fixtures
```

It builds each file with `zlib` alone, so it needs no image library, and two
runs must produce identical files. The expected `.rgba` bytes are the script's
own pixels; the step 3 handoff records the ImageMagick cross-check on the
decodable cases.

## Measuring reduced entropy

`tools/measure-reduced-entropy.sh` encodes the 128x64 image with the default
scalar parameters and with `--reduced-entropy`, compresses both DDS block
payloads with zlib level 9 through `uv run --no-project python`, and prints
the sizes, the saving and both PSNR readings from `tools/psnr.zig`. It builds
the tool and the `psnr` harness in `ReleaseSafe` first. The current numbers are
in the step 5 handoff; a change to the scalar encoder's block bytes moves them.

The four weights of that set can be reverted one at a time
(`--reduced-weight-modes`, `--reduced-low-freq-partitions`,
`--reduced-quant-mode6`, `--reduced-pbit1-weighting`), and
`tools/fuzz-compare.sh` compares each against upstream's `-zw`, `-zp`, `-zq`
and `-zo`. `-zp` moves only partition patterns that are near-ties, so on an
image whose mode 1/7 choices are not close it produces the same bytes as plain
`-e`; that is expected, not a missing case.

## Regenerating the wrapper fixtures

The fixtures for the rgbcx wrappers come from the upstream entry points the
wrappers call:

```bash
tools/make-wrapper-fixtures.sh
```

It compiles `tools/wrapper-probe.cpp` against the vendored `rgbcx.cpp` and
writes `mixed_128x64_bc1_force.bin` (level 18 with both BC1 flags on and
forced selectors `(i*5+1)&3`), `mixed_128x64_bc1_solid.bin` (each block's first
texel as a solid colour, three-colour allowed), `mixed_128x64_bc3_flags.bin`
(two least-squares passes and likely total orderings, 8 orderings),
`mixed_128x64_bc4_force.bin` (radius 5, both modes, forced selectors
`(i*3+2)&7`) and `mixed_128x64_bc5_basic.bin`. It needs `g++`, and two runs
must produce identical files.

## Regenerating the ERT fixtures

The ERT fixtures come from the upstream `ert.cpp`:

```bash
tools/make-ert-fixtures.sh
```

It compiles `tools/ert-probe.cpp` against the vendored `ert.cpp`,
`rgbcx.cpp`, `bc7decomp.cpp` and `utils.cpp`, and runs the post-processor over
eight committed base encodings of the 128x64 image: BC1 level 18, BC1 level 18
with three-colour and transparent black, BC3 level 18, BC3 at radius 5, BC4,
BC5, scalar BC7 and bc7e BC7 (preset slowest, linear). Two further cases use
the BC1 and bc7e BC7 bases with the non-default settings (one match, skip-zero,
smooth scale 5, std-dev 30, RMS ratio 5), and separate cases cover a BC5
lookback below 16, which upstream raises to 16, and two NVIDIA-approximation
runs. Each base is run at two
settings — lambda 0.5 with lookback 128 and no relative movement, and lambda
2.0 with lookback 1024 and relative movement — with two matches, smooth scale
15, maximum smooth std-dev 18, RMS ratio 10, ultrasmooth scales and BC1's
flags as the case needs. The probe carries a copy
of `compute_block_mse_scales` and the same per-format call shapes as
`rdo_bc_encoder.cpp`. It needs `g++`; two runs must produce identical files.

The Zig test applies `ert.applyLevel` to the same base files and compares every
block byte for byte. A diff in `src/ert/fixtures/` without a change to
`src/ert.zig` or the probe is a bug report.

## Measuring RDO

`tools/measure-rdo.sh [IMAGE] [LAMBDA]` encodes the image (default:
ImageMagick's built-in `rose:`, 70x46 photographic) for BC1, BC3, BC4, BC5,
bc7e BC7 and scalar BC7 with and without `--rdo-lambda LAMBDA` (default 1.0),
keeps each DDS payload, compresses both with zlib level 9 and, when `zstd` is
installed, zstd level 19, and prints the byte sizes and saving. PSNR comes
from `tools/psnr.zig` with the channels the format carries: RGB for BC1, RGBA
for BC3 and BC7, red for BC4 and red+green for BC5. It needs ImageMagick to
decode the input, and builds the tool and the `psnr` harness in `ReleaseSafe`
first. It prints the table after all six cases have sizes and PSNR. The
current numbers are in the step 6 handoff.

## Regenerating the decoder fixtures

The blocks are hand-made corner cases plus 128 seeded random blocks per
format, written by `tools/make_decode_blocks.py`; the expected pixels come from
the upstream decoder. The random half is what pins the formulas `zig build test`
would otherwise only meet in the reference-binary harness: both endpoint
orderings, every selector value and arbitrary endpoint pairs. Rewrite both with:

```bash
tools/make-decode-fixtures.sh
```

It needs `g++` and compiles `vendor/bc7enc_rdo/rgbcx.cpp` into a temporary
probe. A diff in `src/decode/fixtures/` without a port change is a bug report.

## Regenerating the second BC7 decoder's fixtures

The blocks are generated, and both upstream BC7 decoders decode them:

```bash
tools/make-bc7dec-fixtures.sh
```

`tools/make_bc7dec_blocks.py` writes 1,024 deterministic candidate blocks: 128
per mode, with the unary mode prefix forced, the partition field forced to walk
every partition of each partitioned mode, both rotations and both
index-selection values forced for modes 4 and 5, and four endpoint extremes per
mode. The probe (`tools/bc7dec-probe.cpp`, which links `bc7decomp_ref.cpp` and
`bc7decomp.cpp`) then drops any block the reference decoder rejects and writes
the survivors to `src/decode_fast/fixtures/blocks.bin` with each decoder's
pixels (`ref_decoded.bin`, `fast_decoded.bin`). It needs `g++`, and two runs
must produce identical files.

## Regenerating everything

Two generators transcribe the published data from the vendored sources: the
BC7 tables from `bc7e.ispc` and rgbcx's ordering and selector tables from
`rgbcx.cpp` and `rgbcx_table4.h`. Run them first; each must leave its file
unchanged:

```bash
uv run --no-project tools/gen_tables.py
uv run --no-project tools/gen_rgbcx_tables.py
```

The fixture scripts are independent, so a full regeneration is the check that
none of them has drifted from the pinned upstream. After
`tools/build-reference.sh`, and with `g++` and ImageMagick installed, run them
in turn:

```bash
tools/make-fixtures.sh
tools/make-bc7e-param-fixtures.sh
tools/make-bc1-fixtures.sh
tools/make-bc45-fixtures.sh
tools/make-bc7enc-fixtures.sh
tools/make-wrapper-fixtures.sh
tools/make-ert-fixtures.sh
tools/make-decode-fixtures.sh
tools/make-bc7dec-fixtures.sh
uv run --no-project tools/make_png_fixtures.py
```

Then `git status --short` must print nothing. Any diff is either a change to
the pinned source's data or behaviour, or a generator that no longer describes
its case; both are reported before the file is committed.

## Checking the command-line tool

`tools/cli-checks.sh` drives the built binary through its error paths and its
output paths, asserting exit codes, the stream each message went to, that a
rejected run leaves no output file, that `--unpack` writes a PNG (and
`--unpack-level` a lower mip's PNG, refusing a level the chain lacks), and
refuses to overwrite the source, the container or the `--alpha-from` mask (also
when a symbolic link names it), that a symbolic link or hard link
naming the source or a sibling output is refused before truncation, and that a
per-format option does
not change another format's bytes (the BC4/BC5 channel options, the `--bc45-*`
group against BC1 and BC7, `--bc1-approx` against BC7, and
`--scalar-mode6-only` against the bc7e path), that a valid output path
longer than a small status buffer still exits 0 after writing the file, that a
mips+RDO encode is byte-identical at 1 and 4 threads, and that twelve hostile
argument vectors — two or three bad options together, a `%s%n` in a value, a
sweep of a missing listing — exit with a documented code
([contract](../contracts/cli.md)) and never print a trap:

```bash
zig build
tools/cli-checks.sh
```

It must print `failures=0`. It is not part of `zig build test` because it
spawns the binary.

## Checking the quality harness

`tools/psnr-checks.sh` drives `zig-out/bin/psnr` through the paths a user
takes: a DX10 DDS, its sRGB variant, a mip level, a raw payload, BC1_RGBA KTX2,
the BC4/BC5 default channels, and the rejections — a wrong level, wrong
dimensions, a channel the format does not carry, a format mismatch, a missing
input and a bad number. It builds its containers from the committed fixtures,
runs seven hostile argument vectors like the CLI harness's, and it
cross-checks the two independent measurements: the tool's `--report`
computes the per-channel and pooled PSNR from its own decode of the picture,
while `psnr` decodes the container the tool wrote, and the five finite figures
(g, b, a, rgb, rgba) must be equal to three decimals. The red channel is exact
on that fixture, so the report says `inf` where `psnr` prints its cap and only
the other five are compared.

```bash
zig build
zig build psnr
tools/psnr-checks.sh
```

It must print `failures=0`, and it is not part of `zig build test` for the same
reason as the CLI checks.

## Checking the DDS writer with an independent reader

ImageMagick reads the DX10 DDS files and decodes BC1, BC3, BC5 and BC7 without
any of this port's code. It is not part of `zig build test`; run it by hand on
an image whose size you know:

```bash
zig build
zig build psnr
in=src/bc7e/fixtures/mixed_128x64.png
zig-out/bin/bc7enc --pixel-format bc7 "$in" -o texture.dds
magick texture.dds -depth 8 rgba:texture.rgba
tail -c +149 texture.dds > texture.bin
zig-out/bin/psnr --format bc7 --channel rgba texture.rgba 128 64 texture.bin
```

A `max=0` result means the two decoders agree texel for texel. BC5 needs
`--channel rg`; ImageMagick's reader rejects BC4. The container contract
records the result on the 128x64 fixture.

The Khronos tool extracts a level for a writer check that does not use this
port's container reader. `tools/compare-containers.sh` encodes to DDS and KTX2
for BC7, BC1, BC1_RGBA, BC3, BC4 and BC5, validates each KTX2, checks that each
container declares the format its metric implies (`*_SRGB_BLOCK` and the sRGB
DXGI value under `--srgb`), and compares every `ktx extract --raw --level N`
with the matching DDS level. It does that for an even 128x64 picture, an odd
13x9 one, and the two single-texel-axis shapes (1x64 and 64x1), so the 4x4
padding, the shorter chain and a chain whose small axis never halves are all
covered, and for a single-level file with no mips — 50 configurations:

```bash
KTX=/path/to/ktx tools/compare-containers.sh
```

Set `KTX` when the CLI is not on `PATH`; the script prints `failures=0`. Pass an
image to use it as the even picture; the other three are generated from it.

## Reading a container someone else wrote

`tools/compare-readers.sh` asks the opposite question. It wraps this port's own
payload with `ktx create --raw`, so libktx writes the header, the DFD and a
key/value block, and measures the result with `psnr`, which parses the file
through `ktx2.parseHeader` and reads level 0. The measurement must equal the one
from the DDS holding the same blocks, so a reader that accepted a file and read
the wrong bytes would still fail. All six formats are covered:

```bash
KTX=/path/to/ktx tools/compare-readers.sh
```

This is the check that keeps the reader's strictness honest: the KTX2 the tool
writes has no key/value block, so a parser that rejected one would pass its own
tests and refuse a file from `ktx create`.

## Sweeping random images

`tools/fuzz-compare.sh [ROUNDS] [REFERENCE]` generates seeded random images —
64x64 ones, odd sizes down to 1x1, and a 16x16 image of curated extreme blocks
(black, white, transparent, ramps, the p-bit boundary) — and compares the
shipped option surface with the reference: every bc7e preset and metric, the
scalar encoder's option sets, BC1 at five levels, three approximations and
four transparency-flag combinations, the BC3/BC4/BC5 endpoint orders and
search settings (including radius 0 and 32), and RDO for all formats on the
first image and again on an odd size, where the padded block grid is exercised.

```bash
tools/fuzz-compare.sh
```

It prints `failures=0`, and on a mismatch it names the seed, the case and the
differing byte count. It runs the CLI, so it needs the reference binary like
the other comparison scripts.

## Comparing over a set of pictures

`tools/corpus-compare.sh` builds 23 pictures — photographs, a flat colour,
gradients, noise, cut-out and smooth alpha, sizes that are not a multiple of
four, pictures that are not square, and every square from 1 to 8 texels — and
prints, for each, the closeness at every preset beside the original's, whether
the blocks equal the original's, the packed size with and without RDO, and the
result of decoding and validating what the tool wrote with tools that are not
its own. Photographs of your own are added by naming them:

```bash
KTX=/path/to/ktx tools/corpus-compare.sh photo-one.png photo-two.png
```

It needs the reference builds, ImageMagick, `zstd` and `uv`, and prints
`failures=0`. A check whose tool is missing — the Khronos validator, a
graphics card — prints "not checked" rather than passing. The result on the
Kodak photographs is in
[the verification report](../reports/2026-11-17-verification.md).

## Decoding with a decoder that is not the tool's

`tools/decode-outside.py` decodes one DDS with texture2ddecoder, with Pillow
(which reads the container itself, so its header parser must accept the file)
and on the graphics card, and compares each with the tool's own decode, which is the PNG
`--unpack` wrote in the same run:

```bash
zig-out/bin/bc7enc texture.png -o texture.dds --unpack unpacked.png
uv run tools/decode-outside.py texture.dds unpacked.png
```

The helper requires Python 3.12 or newer. Its uv lockfile records the
package versions and distribution hashes. Before calling the native decoder,
the helper checks that the requested mip payload is complete and its decoded
RGBA byte count fits in a signed 32-bit integer.

It prints the largest difference for each decoder and exits 1 when one exceeds
the format's allowance: 0 for BC7, and for BC1 to BC5 0 in software and 2 on
the card, whose interpolation is its own. Without a headless OpenGL context it
says `gpu=unavailable`. Errors after context setup print `gpu=failed` and exit 1.

## Fuzzing the PNG reader

`src/png.zig` holds a fuzz target, `fuzzDecode`: it takes a fixture, applies
the mutations its input chooses — a byte, a 32-bit field such as a length or a
dimension, a cut — repairs every chunk's CRC seven times in eight so the
parser behind the checksum is what gets tested, and requires the reader to
return an image or an error. A seeded sweep of 20,000 inputs drives it in
every `zig build test`. With a working fuzzer the same target is
coverage-guided:

```bash
zig build test-lib --fuzz
```

`test-lib` is the library's tests alone, built with the LLVM backend. Both
matter: the fuzzer refuses a run that includes a test binary with no fuzz test,
and it needs coverage instrumentation, which Zig's own x86-64 backend — the
default for a Debug build — does not emit. Without it the fuzzer stops with
"corrupted coverage file: pcs_len was zero" and exits 0, so that line means
"did not run", not a pass. A run that worked ends with a report of its runs and
coverage; a failing input stops it early and prints the failure. Give it a
limit to stop by itself, and the checked build to go faster:

```bash
zig build test-lib -Doptimize=ReleaseSafe --fuzz=30M
```

## Sweeping hostile files

`tools/fuzz-inputs.sh [ROUNDS] [SEED]` mutates a valid picture and a valid
container — one to four random bytes, seeded — and runs the built binaries on
the results: the PNG through `bc7enc`, then the DDS and the KTX2 through
`psnr`. A round passes when the binary exits with a code from 0 to 5 and prints no trap; a
mutation that still decodes is fine, because the bytes it produces are whatever
the encoder does with a valid picture.

```bash
tools/fuzz-inputs.sh
```

Four built shapes follow the random rounds — dimensions at the reader's bound,
no image data, a chunk longer than the file, and a file cut in half — because a
byte flip rarely produces them and each is a claim the reader must refuse
without allocating what it asks for.

This is the tool's own file path — open, read, decode, the identity checks and
output creation — which the in-process mutation tests inside `png.zig` and
`ktx2.zig` cannot reach. It needs `uv` and ImageMagick, so it is a local
harness rather than part of CI, like the measurement scripts.

## Sweeping random blocks

`tools/compare-decode.sh [COUNT] [SEED]` writes COUNT deterministic random
blocks per format, decodes them with this port and with the vendored rgbcx,
and compares the RGBA. BC1 and BC3 run through all four approximations; BC4 and
BC5 have one decode. BC7 uses random blocks whose first byte sets exactly one
mode bit, decoded by the reference decoder on both sides.

```bash
tools/compare-decode.sh
```

It prints `failures=0`. COUNT defaults to 4096 and SEED to 12345, so a
mismatch names the seed and can be repeated.

## Comparing the PNG reader

`tools/compare-png.sh` has ImageMagick write twelve variants of the committed
image — RGBA at 8 and 16 bits, RGB, grey at 8 and 16 bits, grey+alpha, palette
with transparency, interlaced, palette plus interlaced, 1-bit, 4-bit grey and a
7×5 version — and compares this port's decode with ImageMagick's RGBA output
byte for byte after rounding its 16-bit samples to 8 bits. It then does the
same for all twenty-one decodable committed fixtures, so the tRNS, Adam7 and
low-bit-depth cases have an independent oracle across 33 files in total.

```bash
tools/compare-png.sh
```

It needs ImageMagick and prints `failures=0`; the committed fixtures cover the
malformed and rejected cases, while this checks varied real files.

## Adding a case

Put a unit test beside the code it tests (`test "..."` in the same file). A
case that needs the reference binary belongs in `tools/compare.sh`,
`tools/compare-bc45.sh`, `tools/compare-scalar.sh`, `tools/compare-rdo.sh`,
`tools/compare-decode.sh` or `tools/fuzz-compare.sh`; none of them is part of
`zig build test`, because the normal test run must work on a machine without
`ispc` or `cmake`. CI runs `tools/shellcheck.sh` on pushes to main and on pull
requests. The script checks `tools/*.sh` at style severity and reports diagnostics
from sourced files in each caller's shell context. It requires ShellCheck 0.11.0
because Ubuntu 24.04's 0.9.0 package skips optional checks in `.shellcheckrc`.
Use `zig build shellcheck` to run the same script locally.
A space-separated flag list or argument vector carries a `disable=SC2086`
directive that states why the split is required.

## Check

`zig build test` passes with no external tools; `tools/cli-checks.sh` and
`tools/psnr-checks.sh` print `failures=0` against the built binaries; and
`tools/compare.sh`, `tools/compare-bc45.sh`, `tools/compare-scalar.sh`,
`tools/compare-rdo.sh`, `tools/compare-decode.sh` and `tools/fuzz-compare.sh`
print `failures=0` where a reference build exists; `tools/compare-png.sh`
prints the same with ImageMagick installed, `tools/compare-containers.sh` and
`tools/compare-readers.sh` with the Khronos `ktx` tool.

CI runs the whole matrix on every push, in four jobs. `differential` builds the
no-ISPC reference and runs `compare-bc45.sh`, `compare-scalar.sh`,
`compare-decode.sh` and `compare-png.sh`. `differential-bc7e` pins ISPC 1.32.0
and KTX-Software 4.4.2 by SHA-256, builds the full reference and runs
`compare.sh`, `compare-rdo.sh`, `fuzz-compare.sh 1` and `compare-containers.sh`.
A byte change anywhere in the encoders, the decoders, RDO, the PNG reader or the
container writers therefore fails CI rather than the first benchmark run; only
`measure-rdo.sh` and `bench.sh`, which are measurements rather than checks, stay
local. `test-platforms` runs the formatter check, the docs check, the suite in
Debug and `ReleaseSafe` and the built binary's `--version` and `--help` on
`windows-latest` and `macos-latest` (Apple silicon), so the suite executes on
the release targets instead of only cross-compiling for them. Linux x86-64
runs the suite in the `test` job, which also cross-compiles all five archives
and runs the Linux ARM64 binary under qemu. Intel macOS is executed by the
release workflow on its own system. The `test` job also runs
`tools/shellcheck.sh` on the shell scripts, plus the two package checks —
the whitelisted tree building and testing itself, and a second project
consuming it — because a target rooted outside `.paths` passes every other
job, and `differential-bc7e` runs the reader-interop check alongside the
container writer check.

The same Windows execution is available without a Windows machine:
`zig build test -Dtarget=x86_64-windows` runs the test binaries under Wine where
it is installed. `zig build test -Dtarget=aarch64-macos` and
`zig build test -Dtarget=x86_64-macos` compile, and only a Mac runs them.

## Testing the fast decoder source copy

The full suite copies just the fast decoder and its tables into a fresh build directory and runs the decoder test there. This catches imports of files available only in the development checkout. Run this check alone with:

```bash
zig build test-standalone-decoder
```

## The package as a dependency

Two checks cover the thing a checkout cannot see. `tools/package-check.sh`
copies exactly `build.zig.zon`'s `.paths` into an empty directory and runs the
two commands the README gives a consumer there, so a target or a test rooted
outside the whitelist fails here rather than for a user:

```bash
tools/package-check.sh
```

`tools/consumer-check.sh` goes one step further and treats the copy as a
package: a second project's `build.zig.zon` depends on it by path, imports
`bc7enc` as a module, encodes one block, decodes it with the library's own
decoder and prints the bytes. It needs nothing but Zig:

```bash
tools/consumer-check.sh
```

Both print a line ending in `builds and tests` or `builds and works as a
dependency` and exit 0; the consumer also prints the encoded block, which is
deterministic for its input.
