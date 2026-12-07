---
kind: contract
---

# PNG contract

**Kind:** `contract`

**Owns:** what the tool's PNG reader accepts and rejects, what it does with
each chunk, what the optional alpha mask contributes, and what the optional
unpacked PNG contains.
**Not:** the container writers ([`containers.md`](containers.md)), the block
formats ([`formats.md`](formats.md)) or the mip policy
([decision 0004](../decisions/0004-tool-inputs-containers.md)).

The reader and writer are `src/png.zig`, written for this port; lodepng is not
used. A disagreement between this page and the module is a defect in one of
them; the tests and `tools/compare-png.sh` decide which.

## Accepted files

- The eight-byte PNG signature, then chunks whose length and CRC are checked.
- `IHDR` first, exactly once, 13 bytes, with positive dimensions no larger than
  2^24 and compression and filter methods 0.
- Colour types `grey` (0), `rgb` (2), `palette` (3), `grey_alpha` (4) and
  `rgba` (6), at the bit depths the specification allows: 1, 2, 4, 8 and 16 for
  grey, 8 and 16 for the others, 1, 2, 4 and 8 for palette.
- Non-interlaced and Adam7 rows, with all five filter types.
- `PLTE` at most once, before `IDAT`, with one to 256 entries; for indexed
  input its entry count must not exceed 2^depth. For truecolour input it is
  read as the suggested palette and otherwise ignored, but its position and
  length are still checked.
- `tRNS` at most once, and after `PLTE` when the image has one. Grey has no
  palette, and a truecolour `tRNS` with no `PLTE` is legal; an indexed `tRNS`
  before `PLTE` is not. The payload matches the colour
  type: two bytes for grey, six for RGB, one to `PLTE`'s entry count for
  indexed, and none at all for the alpha-bearing types. For grey and RGB the
  key must be inside the bit depth's range.
- One or more consecutive `IDAT` chunks forming one zlib stream without a
  preset dictionary.
- `IEND` last, empty, with no bytes after it.

## Chunks and names

- A chunk type is four ASCII letters and its third byte's reserved bit must be
  clear, as the specification requires; anything else is `BadChunkType`.
- An unrecognised chunk whose first byte has the critical bit set is
  `UnknownCriticalChunk`.
- An unrecognised ancillary chunk is skipped uninterpreted. That includes
  colour-management chunks (`gAMA`, `sRGB`, `iCCP`, `cHRM`), text chunks,
  `sBIT` and APNG's `acTL`/`fcTL`/`fdAT`, so an APNG decodes as its default
  image.

## Pixel conversion

- Palette indices are bounds-checked against the populated palette.
- Sub-byte samples scale by replication (1 bit to 255, 2 bits to 85, 4 bits to
  17, 8 bits unchanged); 16-bit samples become 8-bit by `(v + 128) / 257`,
  which rounds.
- **The 16-bit rounding is a kept improvement over the original.** The
  original's lodepng takes the high byte, `v >> 8`. Measured over all 65,536
  sample values against the exact `v / 257`, the rounding's worst error is
  0.498 of an 8-bit step and the high byte's is 0.992; both average zero, and
  the two disagree on 16,256 values. The rounding halves the worst-case error
  at the same cost, so it is kept under the project's rule on deviations
  ([orders](../../AGENTS.md), order 2). The consequence: a 16-bit PNG does not
  encode to the original's bytes while an 8-bit one does. On a 64x64 16-bit
  gradient at preset 6, 448 of 4,096 BC7 payload bytes differ
  ([report](../reports/2026-12-07-port-review.md)). The 16-bit unit fixtures
  in `src/png.zig` pin the conversion. `tools/compare-png.sh` independently
  decodes with ImageMagick at 16-bit depth and rounds the exported samples.
- Rows come back top-down: row 0 is the file's first row. The tool's
  `--flip-y` reverses them before encoding for a bottom-up source; the reader
  itself never flips.
- The reader does no transfer-function conversion and no colour management. An
  `sRGB` or `gAMA` chunk does not change the bytes; `--srgb` is the caller's
  statement about the data, and only affects mip averaging and the declared
  output format.
- A `tRNS` key produces alpha 0 on the matching texel and 255 elsewhere; a
  grey or RGB key compares the stored sample, including a 16-bit sample before
  the 8-bit reduction. Palette transparency produces the table's alpha, 255
  past its end.

## The alpha mask

`--alpha-from FILE` (upstream's `-a`) reads the same PNG rules as the source
and copies `FILE`'s **green** channel into the source's alpha. The tool pastes
over the region the two share, top-left aligned: a smaller mask covers that
corner and leaves the rest of the source's alpha alone, and a larger one is cut
at the source's edges. Neither image is scaled, and a size mismatch is not an
error, because upstream's tool rejects none either. The mask is applied before
`--flip-y` and before mip generation, so both are flipped and halved together.

The copy takes green rather than the mask's own alpha, which matters for a grey
mask (all three channels equal, so green is its value) and for an RGB mask with
no alpha at all: what it carries is its green byte. A mask that fails to read
exits 3 naming the file; one that is not a PNG exits 4 with the reader's error
name (for example `NotPng`). A container or unpacked PNG naming the mask as its
output is refused the same way one naming the source is (`AlphaIsOutput`,
`AlphaIsUnpack`).

The status line `alpha: FILE WxH, covered CxD` reports what was pasted, so a
partial cover is visible rather than silent. It is printed on stdout, or on
stderr when stdout is a report or a CSV row (`--report -` or `--csv -`).

## Rejected files

| Condition | Error |
|---|---|
| Not a PNG signature, or a chunk cut short | `NotPng`, `TruncatedChunk` |
| `IHDR` not first, repeated, wrong length, zero or oversized dimensions, bad depth or colour type | `BadHeader` |
| A chunk before `IHDR`, or no `IEND`, or no `IDAT`, or a palette image without `PLTE` | `BadHeader`, `MissingChunk` |
| CRC mismatch | `BadCrc` |
| Chunk type not four letters, or reserved bit set | `BadChunkType` |
| Unknown critical chunk | `UnknownCriticalChunk` |
| `PLTE` repeated, after `IDAT` or after `tRNS`, wrong length, more entries than the depth allows, or on a grey colour type | `BadPalette` |
| `tRNS` repeated, before `PLTE` on an indexed image, after `IDAT`, wrong length or type, or out of range | `BadTransparency`. A truecolour `tRNS` that precedes a later `PLTE` is accepted, and that `PLTE` is then `BadPalette` |
| Non-consecutive `IDAT` | `BadChunkOrder` |
| `IEND` with a payload | `BadChunk` |
| Bytes after `IEND` | `TrailingData` |
| Filter type outside 0..4 | `InvalidFilter` |
| A zlib stream that fails to inflate, fails its header check, requests a preset dictionary, or has an incorrect Adler-32 checksum, even when the `IDAT` CRC is valid | `InvalidData` |
| Inflated data whose length differs from the image's row layout, or compressed data that continues past the end of the zlib stream | `InvalidData` |
| More pixels than 16384 times the `IDAT` length, which a deflate stream of that size cannot expand to | `InvalidData`, before the RGBA buffer is allocated. 16384 is twice the densest row this reader turns into RGBA. A picture the `IDAT` can hold is allocated, up to 2^30 texels. The test `an unknown compression, a missing image and a bad filter are refused` pins a 2^20 by 2^20 header with a one-byte `IDAT` |
| The scanline layout needs more than 1032 inflated bytes per `IDAT` byte | `InvalidData`, before the scanline and RGBA buffers are allocated. The test `IDAT too short for a 16-bit RGBA scanline is refused before allocation` covers the effect of sample depth and channel count |
| A palette index past the populated palette | `BadPalette` |
| Memory exhausted while inflating or allocating the image, or more than 2^30 texels (4 GiB of RGBA8) | `OutOfMemory`, not `InvalidData`. A legal image can be larger than memory, which is the caller's condition rather than a malformed file's. The ceiling is applied before the buffer is allocated, including when the allocator would overcommit. The test `a picture past 4 GiB of RGBA is refused before allocation` pins a 65536 by 16385 header whose `IDAT` passes the expansion check |
| Compression or filter method not 0, or an interlace value above 1 | `Unsupported`, `BadHeader` |
| The row walk reading past the inflated data | `TruncatedData`, a defensive name: the size check makes it unreachable while the two agree on the pass geometry |

## Output

`--unpack FILE` writes 8-bit RGBA: one filter-0 scanline per image row, one or
more consecutive `IDAT` chunks of at most 1 MiB each, and no ancillary chunks.
The dimensions are the chosen level's, under the same 2^24-per-axis bound as
the reader. `--unpack-level N` (needs `--unpack`; above 0 it also needs
`--mips`; range 0..30) writes that level instead of the top one and is refused
if the chain does not contain it. The bytes are the output container's blocks decoded with the port's
decoders, so BC1 and BC3 use the `--bc1-approx` in force.

On the 128x64 fixture the unpacked PNG equals ImageMagick's decode of the same
DDS for BC1, BC3, BC5, BC7 and scalar BC7, including an RDO run and the
BC1_RGBA flags; ImageMagick's DDS reader does not accept BC4. A 1024x1024 noise
image produced three IDAT chunks, and ImageMagick's decode of it still matched
the container's decode. If writing the PNG fails after the container is
written, the run exits 5 naming the PNG and the container remains.

## Limits

- A single `IDAT` payload is read from the input buffer. For consecutive
  chunks, the reader validates the chunks, totals their payload lengths and
  allocates one buffer for the joined stream. In 21 paired ReleaseFast
  `raw-png` runs on a 1024×1024 RGBA noise image split into 32 KiB IDATs,
  median peak RSS fell from 17,972 KiB to 14,460 KiB with RGBA output sent to
  `/dev/null`, as measured by `/usr/bin/time`. The test
  `a zlib stream split across IDAT chunks decodes with empty chunks` checks
  the decoded bytes when even the zlib header spans multiple chunks.
- Dimensions are bounded at 2^24 per axis, which the reader enforces. A pixel
  count above 16384 times the `IDAT` length is `InvalidData` before
  allocation; that allowance is not a memory cap. A count above 2^30 texels
  is `OutOfMemory` before allocation. That is 4 GiB of RGBA8, a 32768x32768
  texture, and it holds even when the `IDAT` is long enough to pass the
  expansion check.
- The required scanline bytes, including filter bytes, must also fit within
  deflate's maximum expansion of 1032 bytes per compressed byte. The reader
  rejects an impossible layout with `InvalidData` before allocating pixels.
  The test `a PNG whose scanlines exceed deflate expansion is refused before
  allocation` covers a 16-bit RGBA header that passes the pixel-count check.
- The decoder writes RGBA texels as it decodes each scanline. If the stream
  stops early, the decoder releases the buffer without touching texels in
  the missing scanlines. The test `a short PNG stream leaves undecoded
  texels untouched` checks this on a short zlib stream.
- The reader does not check ancillary payloads against their own specs, and
  does not reject a `PLTE` whose entries no index uses.
- These rules are tested by the decodable fixtures, the malformed table (one
  file per named error), and a deterministic truncation and mutation sweep;
  see [`../cookbook/testing.md`](../cookbook/testing.md). `tools/compare-png.sh`
  additionally compares twelve ImageMagick-written variants — colour, palette,
  grey, interlaced, 8- and 16-bit, 1/4-bit and odd size — and the twenty-one
  decodable fixtures, 33 files in all, byte for byte. The fixtures cover 2-bit
  grey and palette, an indexed `tRNS` shorter than `PLTE`, and Adam7 passes
  whose rows use every filter type rather than only filter 0. That sweep is a
  check, not a proof: a file that passes every rule above and exercises a
  combination the fixtures do not name is not covered.
