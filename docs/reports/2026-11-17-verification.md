---
kind: report
---

# What was verified before the first release, and what was not

**Kind:** `report`

## Question

The tool is new and nothing has used it. Its own tests compare it with the
original on one 128x64 picture and a few generated ones, and decode what it
writes with its own decoders. Does it agree with the original over a wider set
of pictures, do decoders that share nothing with it read the same texels from
its blocks, and do outside tools accept its files?

## Method

AMD Ryzen 9 7950X, Radeon RX 7900 XTX (Mesa 26.2.6, radeonsi), Linux, Zig
0.17.0, 2026-11-17, at the commit that adds this page.

```bash
zig build -Doptimize=ReleaseFast
zig build psnr -Doptimize=ReleaseFast
tools/build-reference.sh
KTX=/path/to/ktx tools/corpus-compare.sh kodim04.png kodim05.png kodim15.png kodim23.png
```

`tools/corpus-compare.sh` builds 23 pictures with ImageMagick, all 8 bits a
channel:

| Kind | Pictures |
|---|---|
| Photographs | ImageMagick's `rose:` (70x46) and four of the Kodak test photographs, 768x512 and one 512x768; the Kodak files are passed in and are not committed |
| Flat colour | 64x64 of one colour |
| Gradients | 128x128 red to blue, and a diagonal green to yellow |
| Noise | 96x96 uniform random, seeded |
| Alpha | `rose:` with a cut-out (0 or 255) circle, and with a smooth radial alpha |
| Not a multiple of four | 13x9, 127x65, and `rose:` at 70x46 |
| Not square | 256x16, 8x200, and the photographs |
| One to eight texels a side | 1x1, 2x2, 3x3, 4x4, 5x5, 6x6, 7x7, 8x8 |

The original is the vendored tree built by `tools/build-reference.sh`: the SSE2
build, which [decision 0003](../decisions/0003-exactness-target.md) makes the
byte oracle, and the AVX2 build, which is what upstream's own CMake project
produces. PSNR is `psnr`'s pooled RGBA figure on the blocks of either encoder,
so both are measured by one decoder. The Khronos tool is KTX-Software 4.4.2.
The outside decoders are `tools/decode-outside.py`.

## Result

### Closeness per preset against the original

RGBA PSNR in dB at each bc7e preset, linear metric; in brackets the port minus
the original's AVX2 build. Higher is closer; "exact" is a decode with no
error.

| Picture | Size | ultrafast | veryfast | fast | basic | slow | veryslow | slowest |
|---|---|---|---|---|---|---|---|---|
| photo-rose | 70x46 | 32.58 (+0.00) | 38.57 (+0.00) | 37.63 (+0.00) | 39.15 (-0.01) | 39.09 (-0.02) | 39.52 (-0.01) | 39.63 (-0.00) |
| photo-kodim04 | 512x768 | 42.90 (+0.00) | 46.81 (-0.00) | 46.91 (+0.00) | 47.20 (-0.00) | 47.13 (+0.00) | 47.57 (+0.00) | 47.54 (+0.00) |
| photo-kodim05 | 768x512 | 40.22 (+0.00) | 43.64 (-0.00) | 43.52 (+0.00) | 43.88 (+0.00) | 43.86 (-0.00) | 44.28 (-0.00) | 44.27 (-0.00) |
| photo-kodim15 | 768x512 | 42.77 (+0.00) | 46.83 (+0.00) | 46.82 (+0.00) | 47.30 (-0.00) | 47.21 (-0.00) | 47.67 (-0.00) | 47.66 (-0.00) |
| photo-kodim23 | 768x512 | 44.90 (+0.00) | 47.81 (+0.00) | 47.89 (+0.00) | 48.32 (+0.00) | 48.22 (-0.00) | 48.66 (+0.00) | 48.63 (+0.00) |
| flat | 64x64 | exact | exact | exact | exact | exact | exact | exact |
| gradient | 128x128 | 51.21 (+0.00) | 51.40 (+0.00) | 53.13 (+0.00) | exact | exact | exact | exact |
| gradient-diagonal | 128x128 | 54.28 (+0.00) | 55.73 (+0.00) | 55.84 (+0.00) | 57.06 (+0.13) | 56.29 (-0.04) | 56.42 (-0.06) | 56.28 (+0.00) |
| noise | 96x96 | 15.03 (+0.00) | 17.97 (+0.00) | 17.28 (+0.00) | 18.91 (-0.00) | 18.99 (-0.00) | 19.18 (-0.00) | 19.30 (-0.00) |
| alpha-cutout | 70x46 | 33.09 (+0.00) | 35.24 (+0.00) | 35.10 (+0.00) | 35.48 (-0.00) | 35.42 (+0.00) | 35.64 (+0.00) | 35.77 (-0.00) |
| alpha-smooth | 70x46 | 32.94 (+0.00) | 35.33 (+0.00) | 35.33 (+0.00) | 35.54 (+0.00) | 35.50 (+0.00) | 35.72 (+0.00) | 35.78 (+0.00) |
| odd-13x9 | 13x9 | 24.48 (+0.00) | 32.63 (+0.00) | 30.90 (+0.00) | 32.76 (+0.00) | 33.39 (+0.00) | 33.48 (+0.00) | 33.69 (+0.00) |
| odd-127x65 | 127x65 | 38.16 (+0.00) | 42.41 (+0.00) | 42.19 (+0.00) | 43.02 (-0.01) | 42.96 (+0.00) | 43.45 (-0.01) | 43.57 (-0.01) |
| wide-256x16 | 256x16 | 33.91 (+0.00) | 43.31 (+0.00) | 42.58 (+0.00) | 43.75 (-0.00) | 43.94 (+0.00) | 44.75 (+0.00) | 44.89 (+0.01) |
| tall-8x200 | 8x200 | 27.11 (+0.00) | 41.91 (+0.00) | 41.08 (+0.00) | 42.62 (+0.00) | 42.80 (+0.00) | 43.86 (+0.00) | 44.12 (+0.00) |
| tiny-1x1 | 1x1 | exact | exact | exact | exact | exact | exact | exact |
| tiny-2x2 | 2x2 | 33.01 (+0.00) | 54.15 (+0.00) | 54.15 (+0.00) | 60.17 (+0.00) | 54.15 (+0.00) | 60.17 (+0.00) | 54.15 (+0.00) |
| tiny-3x3 | 3x3 | 22.41 (+0.00) | 30.60 (+0.00) | 28.74 (+0.00) | 32.45 (+0.00) | 32.45 (+0.00) | 32.45 (+0.00) | 32.45 (+0.00) |
| tiny-4x4 | 4x4 | 20.97 (+0.00) | 27.77 (+0.00) | 27.77 (+0.00) | 31.70 (+0.00) | 31.39 (+0.00) | 31.70 (+0.00) | 31.70 (+0.00) |
| tiny-5x5 | 5x5 | 26.33 (+0.00) | 34.72 (+0.00) | 31.60 (+0.00) | 35.20 (+0.00) | 34.87 (+0.00) | 35.21 (+0.00) | 35.06 (+0.00) |
| tiny-6x6 | 6x6 | 22.36 (+0.00) | 32.78 (+0.00) | 30.18 (+0.00) | 32.83 (+0.00) | 33.27 (+0.00) | 33.51 (+0.00) | 34.29 (+0.00) |
| tiny-7x7 | 7x7 | 21.24 (+0.00) | 32.16 (+0.00) | 29.09 (+0.00) | 32.49 (+0.00) | 32.39 (+0.00) | 32.99 (+0.00) | 33.00 (+0.00) |
| tiny-8x8 | 8x8 | 21.39 (+0.00) | 31.55 (+0.00) | 28.78 (+0.00) | 31.82 (+0.00) | 31.87 (+0.00) | 32.25 (+0.00) | 32.26 (+0.00) |

**Bytes.** 322 of 322 encodes — 23 pictures, seven presets, the linear and the
perceptual metric — equal the original's SSE2 build byte for byte. The
bracketed differences above are therefore the original's own SSE2-against-AVX2
differences, not the port's: at most +0.13 dB and -0.06 dB.

### Packed size with RDO

Slowest preset, `--rdo-lambda 1.0 --rdo-sequential` against the original's
`-z1.0 -zt`. Sizes in bytes; packed is `zstd -19` of the blocks; PSNR is RGBA,
in dB.

| Picture | BC7 payload bytes | Packed | Packed with RDO | Saved | PSNR | PSNR with RDO | RDO blocks equal the original |
|---|---|---|---|---|---|---|---|
| photo-rose | 3456 | 3469 | 3175 | 8.5% | 39.632 | 36.788 | yes |
| photo-kodim04 | 393216 | 369286 | 298699 | 19.1% | 47.537 | 40.706 | yes |
| photo-kodim05 | 393216 | 379232 | 340923 | 10.1% | 44.267 | 38.614 | yes |
| photo-kodim15 | 393216 | 355377 | 263009 | 26.0% | 47.662 | 40.970 | yes |
| photo-kodim23 | 393216 | 373448 | 309612 | 17.1% | 48.634 | 43.080 | yes |
| flat | 4096 | 37 | 37 | 0.0% | exact | exact | yes |
| gradient | 16384 | 232 | 232 | 0.0% | exact | exact | yes |
| gradient-diagonal | 16384 | 818 | 706 | 13.7% | 56.283 | 52.184 | yes |
| noise | 9216 | 9229 | 9190 | 0.4% | 19.295 | 19.292 | yes |
| alpha-cutout | 3456 | 3377 | 3023 | 10.5% | 35.772 | 34.270 | yes |
| alpha-smooth | 3456 | 3413 | 3249 | 4.8% | 35.778 | 34.786 | yes |
| odd-13x9 | 192 | 205 | 205 | 0.0% | 33.686 | 33.686 | yes |
| odd-127x65 | 8704 | 8538 | 7138 | 16.4% | 43.569 | 38.191 | yes |
| wide-256x16 | 4096 | 4073 | 2402 | 41.0% | 44.887 | 33.092 | yes |
| tall-8x200 | 1600 | 1613 | 674 | 58.2% | 44.120 | 30.454 | yes |
| tiny-1x1 | 16 | 29 | 29 | 0.0% | exact | exact | yes |
| tiny-2x2 | 16 | 29 | 29 | 0.0% | 54.151 | 54.151 | yes |
| tiny-3x3 | 16 | 29 | 29 | 0.0% | 32.449 | 32.449 | yes |
| tiny-4x4 | 16 | 29 | 29 | 0.0% | 31.695 | 31.695 | yes |
| tiny-5x5 | 64 | 77 | 77 | 0.0% | 35.062 | 35.062 | yes |
| tiny-6x6 | 64 | 77 | 77 | 0.0% | 34.294 | 33.926 | yes |
| tiny-7x7 | 64 | 77 | 77 | 0.0% | 32.998 | 32.998 | yes |
| tiny-8x8 | 64 | 77 | 77 | 0.0% | 32.258 | 32.258 | yes |

The RDO blocks equal the original's on all 23 pictures, so the sizes are the
original's too. The pass saves nothing on a picture of one or four blocks,
which has no earlier block to match, and nothing on a flat one, which is
already as small as it gets.

### Decoders that are not the tool's own

`tools/decode-outside.py` takes a DDS the tool wrote and the PNG its `--unpack`
wrote, and decodes the blocks three more times: with texture2ddecoder, an
unrelated C++ decoder; with Pillow, which reads the DDS file itself; and on
the graphics card, where a fragment shader fetches every texel of the
compressed texture into an RGBA8 target. Pillow agrees with texture2ddecoder
in every row below.

| Format | Pictures | texture2ddecoder, largest difference | Radeon RX 7900 XTX, largest difference |
|---|---|---|---|
| BC7, slowest preset | 23 | 0 | 0 |
| BC1, level 5 | 23 | 0 | 2 |
| BC3, level 5 | 23 | 0 | 2 |
| BC4 | 23 | 0 | 2 |
| BC5 | 23 | 0 | 2 |

BC7's decode is defined exactly, and three decoders agree on every texel —
at the top level above, and on all 140 levels of the 23 pictures' mip chains,
which `tools/corpus-compare.sh` checks with `--level`. The
other formats leave the interpolation's precision to the decoder, and the card
uses its own: on a Kodak photograph in BC4, 244 of 393,216 texels differ by
two, and one of them is a value the format puts at 191.857 that the tool reads
as 191 (upstream's formula truncates) and the card as 193. With
`--bc1-approx amd` the tool's BC1 decode of the 128x64 fixture equals the
card's exactly, which is what that option is for.

ImageMagick's DDS reader agrees with the tool on the 12 pictures whose sides
are multiples of four. On the other 11 it is not a witness: it misplaces
texels in an edge block the picture clips — on the 70x46 photograph it differs
from the tool in columns 68 and 69 only, where the card and texture2ddecoder
agree with the tool.

### Files checked by an outside validator

| File | Check | Result |
|---|---|---|
| KTX2, BC7, full mip chain, linear and sRGB, each of the 23 pictures | `ktx validate` | 46 of 46 accepted |
| KTX2 and DDS, six formats (BC7, BC1, BC1 with alpha, BC3, BC4, BC5), four shapes, with and without mips, linear and sRGB | `tools/compare-containers.sh`: `ktx validate`, the declared format, and every level extracted by `ktx extract` against the DDS level | 50 configurations, `failures=0` |
| KTX2 written by libktx | `tools/compare-readers.sh`: this tool's reader | 6 formats, `failures=0` |
| DDS, five formats, each of the 23 pictures | Pillow's DDS reader, which parses the header itself: every file opened at the right size and decoded to the tool's own texels (BC1 to BC5 included). ImageMagick's reader likewise on the 12 pictures without a clipped block | 115 of 115 accepted and equal |
| DDS | **not validated field by field.** No DDS validator was at hand; two independent readers accepting every file shows the headers are usable, not that every field is right |

### Fuzz and hostile-input checks: what they cover

They were run again for this page, all clean.

| Check | What it reaches | Run |
|---|---|---|
| Mutation sweeps inside `zig build test` | The PNG reader on prefixes and byte flips of four fixtures; the DDS and KTX2 header parsers on 2,048 mutations and every prefix; all decoders on 4,096 blocks of arbitrary bytes; `psnr`'s level walk on 512 mutated chains | every test run |
| Allocation failure | Seven entry points, each run once per allocation with that allocation failing | every test run |
| `tools/fuzz-inputs.sh` | The built `bc7enc` on a PNG with one to four random bytes changed, and `psnr` on a DDS and a KTX2 likewise, plus four built shapes: dimensions at the bound, no image data, a chunk longer than the file, a file cut in half | 120 rounds per input, `bad=0` |
| `tools/cli-checks.sh`, `tools/psnr-checks.sh` | Twelve and seven hostile argument vectors, the error path of every kind of failure, and files that alias one another through links | `failures=0` |
| `tools/fuzz-compare.sh` | Random pictures and odd sizes through the shipped options, against the original | `tools/fuzz-compare.sh 6`, six seeds, `failures=0` |

What they do not cover:

- **Only the PNG reader is fuzzed with coverage feedback.** Its fuzz target
  (`zig build test-lib --fuzz`) ran 30 million inputs in `ReleaseSafe` and 3
  million in Debug on 2026-11-20 with Zig 0.17.1, reaching 786 and 962
  coverage points, with no failure. It had first appeared not to work: the
  fuzzer stopped with "corrupted coverage file: pcs_len was zero", because
  Zig's own x86-64 backend emits no coverage instrumentation and the step now
  builds with LLVM. The DDS and KTX2 readers and the argument parser have no
  fuzz target. The same PNG target is also driven by a seeded generator: it mutates a byte, a 32-bit field or
  the length, and repairs every chunk's checksum seven times in eight, which
  the older byte-flip sweeps never got past. 20,000 inputs run with the suite,
  and 3,000,000 were run once in `ReleaseSafe`: about a quarter still decode,
  the rest fail with twelve different errors, and none trapped or leaked.
- **Only one thing is fuzzed at a time**: a hostile PNG with hostile arguments,
  or a hostile mask beside a valid picture, is not swept.
- **A PNG that is valid but extreme** — a very large one near the memory limit,
  or one whose deflate stream expands enormously — is checked by four built
  shapes, not searched for.
- **Thread-creation failure** is still unwalked, and so is a full disk part-way
  through a write other than `/dev/full`.
- **Only Linux.** No hostile-input check has run on Windows or macOS, where
  paths and file identity work differently.

## Reading

**What this shows.** On every kind of picture asked for, the port writes the
bytes the original's scalar algorithm writes, with and without RDO; three
unrelated BC7 decoders, one of them hardware, read the same texels from those
bytes; and the Khronos validator accepts every KTX2. A mistake shared by the
port's encoder and decoder would have to be shared by the original, by
texture2ddecoder and by the card as well.

**Four findings came out of it.**

1. *A 16-bit PNG does not encode to the original's bytes.* The port's reader
   rounds a 16-bit sample to 8 bits, `(v + 128) / 257`; the original's lodepng
   takes the high byte. On a 16-bit gradient 29.7% of the samples differ by
   one, so nearly every block differs. This is the reader, not the encoder,
   and it is now stated in [the PNG contract](../contracts/png-input.md);
   which of the two the tool should do is an open choice. The corpus is 8-bit
   for that reason.
2. *ImageMagick's DDS reader is wrong on clipped edge blocks*, so it cannot be
   used as a witness for pictures whose sides are not multiples of four.
3. *Under Wine the Windows binary could not open a relative path.* A ten-line
   program with none of this project's code fails the same way: Zig 0.17's
   standard library resolves a relative path against the current-directory
   handle the process inherits, and Wine 10 refuses that handle. The tool now
   opens the current directory again by its absolute path and resolves against
   that, and under Wine it reads and writes relative paths and writes a file
   identical to the Linux binary's.
4. *The vendored original was not the pinned commit alone.* Ten files under
   `vendor/bc7enc_rdo/` were ISPC build output committed with the first
   commit, and the reference build was including one of them. They are
   removed; the other 25 files equal a fresh download of the pin byte for
   byte, and a tree exported without `vendor/` fetched the original, built it,
   matched its bytes on `tools/compare.sh` and regenerated identical fixtures.

**What was not verified.**

- **macOS**: no binary has been executed on it, by anyone.
- **Windows itself**: only Wine.
- **ARM64 hardware**: the suite and the archive pass under qemu, which checks
  bytes, not speed.
- **The release workflow and CI**: neither has run; every job on the account
  fails to start on a billing error.
- **Other graphics cards**: one AMD card. An NVIDIA or Intel card rounds BC1
  to BC5 differently, and its BC7 decode, which must be exact, was not read.
- **DDS by a validator**, as above.
- **Closeness of the scalar BC7 encoder and of BC1 to BC5 over this set**:
  their bytes are compared with the original by `compare-scalar.sh`,
  `compare-bc45.sh` and `fuzz-compare.sh` on other pictures, not on these 23.
- **A mip level other than the top in BC1 to BC5** against an outside
  decoder. For BC7 every level of every picture's chain is decoded by
  texture2ddecoder and the card and agrees with the tool.
- **A real consumer**: no engine or asset pipeline has loaded these files in
  this work.
