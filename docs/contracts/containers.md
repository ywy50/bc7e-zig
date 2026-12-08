---
kind: contract
---

# Container contract

**Kind:** `contract`

**Owns:** what the DDS and KTX2 files this tool writes contain, and what a
reader may rely on.
**Not:** the block layout ([`formats.md`](formats.md)) or the CLI options
([`../cookbook/building.md`](../cookbook/building.md)).

The policy behind these choices is
[decision 0004](../decisions/0004-tool-inputs-containers.md).

## DDS

- `DDS ` magic, a 124-byte `DDS_HEADER`, then a 20-byte `DDS_HEADER_DXT10`;
  level data starts at byte 148.
- `dwSize` 124; flags include CAPS, HEIGHT, WIDTH, PIXELFORMAT, MIPMAPCOUNT and
  LINEARSIZE.
- `dwPitchOrLinearSize` is the level-0 size in bytes,
  `ceil(w/4) * ceil(h/4) * blockBytes`.
- `ddspf.dwFourCC` is `DX10` for every format. DX9 fourCCs are never written.
- DX10 `dxgiFormat`: BC1 71/72, BC3 77/78, BC4 80, BC5 83, BC7 98/99, where
  the second number is the `_SRGB` variant and is used only with `--srgb`.
  BC4 and BC5 have no sRGB variant.
- `resourceDimension` 3 (TEXTURE2D), `arraySize` 1.
- Levels follow the header in order: level 0 (largest) first, each level's
  blocks row-major. A level's data is exactly its block count times the block
  size; no padding.
- A level's payload must fit `dwPitchOrLinearSize`'s 32 bits. The writer
  refuses anything larger (`LevelTooLarge`) before it writes, because no DDS
  header can describe it.

## KTX2

- 12-byte identifier, then the 68-byte header, the level index, the DFD, and
  the level images.
- `vkFormat`: BC1_RGB 131/132, BC1_RGBA 133/134, BC3 137/138, BC4 139,
  BC5 141, BC7 145/146, again with the `_SRGB` variant last. The tool writes
  BC1_RGBA when BC1 three-colour or transparent-black output is enabled, and
  BC1_RGB otherwise.
- `typeSize` 1, `faceCount` 1, `layerCount` 0, `pixelDepth` 0,
  `supercompressionScheme` 0, no key/value data, no global data.
- The level index has one 24-byte entry per level with
  `byteOffset`, `byteLength` and `uncompressedByteLength`; the last two are
  equal because there is no supercompression. The sizes are 64-bit, so KTX2
  can describe a level larger than 2^32 bytes; the writer does not impose the
  DDS bound.
- **Level images are stored smallest first.** The index is still indexed by
  level, so `level[0]` points at the data nearest the end of the file and
  `level[n-1]` at the data nearest the start.
- Each level's data starts on a
  `lcm(blockBytes, 4)` boundary (8 for BC1/BC4, 16 for BC3/BC5/BC7);
  zero padding fills the gap.
- The DFD is 44 bytes for the one-sample formats and 60 for the two-sample
  ones: `totalSize` 44/60, `descriptorBlockSize` 40/56, `colorModel` 134 for
  BC7 (128/130/131/132 for BC1A/BC3/BC4/BC5), primaries BT.709 (1), transfer
  LINEAR (1) or SRGB (2), and one sample per channel: one 128-bit sample for
  BC7, one 64-bit for BC1/BC4, two 64-bit for BC3 (alpha then colour) and BC5
  (red then green). The transfer follows the declared format: SRGB only when
  the format has an sRGB variant, so BC4 and BC5 keep LINEAR even under
  `--srgb`, whose only effect there is linear-light mip averaging. BC1_RGB
  uses channel type COLOR (0); BC1_RGBA uses the
  BC1A transparency channel (1) and keeps qualifier 0 even for sRGB, which is
  what libktx expects for `VK_FORMAT_BC1_RGBA_SRGB_BLOCK`: `ktx validate`
  refuses the file with `error-6028` when that sample's linear bit is set.
  BC3's alpha sample uses channel type 15
  and, for sRGB, the linear qualifier bit (0x10), because alpha stays linear
  under an sRGB transfer. `bitLength` stores bits minus one, `sampleLower` is
  0 and `sampleUpper` is `UINT32_MAX`.

`ktx validate` accepts the writer's output for every format, sRGB variant and
mip chain. A writer check that does not use this port's reader extracts each
level with `ktx extract --raw` and compares it with the DDS payload for BC7,
BC1, BC1_RGBA, BC3, BC4 and BC5, on an even 128x64 picture, an odd 13x9 one,
and the two shapes where one axis stays 1 for the whole chain (1x64 and 64x1),
as linear data and with `--srgb`, and for a single-level file as well — 50
configurations (`tools/compare-containers.sh`). That check also pins the
declaration each metric implies — `VK_FORMAT_BC7_SRGB_BLOCK` rather than
`..._UNORM_BLOCK`, and DXGI 99 rather than 98 — because `ktx validate` only
tests that a file's own declaration is consistent, not that the writer chose
the right one.

On the 1x64 and 64x1 shapes the chain is 7 levels long and the smaller axis is
1 throughout, so the block ceiling, the halving and the KTX2 padding all meet
their edge at once. For a 1x4096 BC1 chain ImageMagick's decode of the DDS also
matches this port's `--unpack` PNG byte for byte, which is the one place a
third-party reader has seen a single-texel axis.

## Writing a file

The tool creates an output, checks that it is not the input, the alpha mask or
another output already opened, and only then writes. For a regular destination
entry, the tool writes the container to a temporary file in the same directory
and reads it back in 64 KiB chunks to verify every byte. After the header parser
checks the verified bytes against the encoded levels, the tool syncs the staged
file and checks the destination again in the directory used by the rename,
without following a substituted symlink.
It reports `OutputChanged` if the path now names a different file or a
non-regular entry. If the path is gone, a no-replace rename atomically claims
the vacant name and reports `OutputChanged` if another process claims it first.
A failed check, write, or sync leaves the previous file in place. On
POSIX, the container data is staged and published with read and write mode
bits limited to the destination's, subject to the process umask. If the owner
needs read permission to open the verification handle, the tool grants it on
the empty staging file and restores the original mode before writing data.

A symlink is written through the handle opened for the alias check after the
container is validated in memory, so the target is updated and the link itself
stays. For a regular target, an exclusive file lock covers truncation, the
write, and any rollback of a short write so concurrent runs that reach the same
target through different links cannot mix their bytes. If the filesystem reports
`FileLocksUnsupported`, the tool warns and proceeds. Other lock errors fail
before truncation.
The tool writes character devices, FIFOs and sockets through their open
handles after validating the container. `-o /dev/null` and `-o fifo` receive
the container, and `/dev/full` reports its write failure. A failed write names
the path and exits 5.

For an 8192x8192 BC4 DDS with one level, the 64 KiB read buffer replaces a copy
of the 32 MiB payload and its header. On a solid-color PNG, median peak
resident memory fell from 355 MiB to 325 MiB over three single-threaded
ReleaseFast runs on Linux. The output bytes matched.

## What a reader may rely on

- Widths and heights are the level-0 pixel dimensions; block dimensions are
  the ceiling of the pixel size divided by four.
- A file with `--mips` is a complete chain down to 1x1. Without it there is
  exactly one level.
- No file carries arrays, cubemaps or supercompression.
- The payload is valid for the declared format; every block decodes with the
  decoders in `src/decode.zig`.

`dds.parseHeader` and `ktx2.parseHeader` read those headers back for the tests
and for tools. They reject a file whose magic is wrong, whose structure sizes
are not the ones above (the DDS file header's 124 and the pixel format's 32),
whose dimensions are zero or above 2^24 texels on an axis, whose level count
is zero or more than a chain from 2^24 can have, an unknown DXGI or Vulkan
format, a DDS resource dimension other than TEXTURE2D, a DDS array size other
than 1, a non-zero DDS depth or cube-map flag, a `dwPitchOrLinearSize` that is
not the first level's byte count, a KTX2 type size other than 1, any array layer
or depth, a KTX2 face count other than 1, any supercompression scheme, a
supercompression data block, a key/value offset with no length, a key/value
block that precedes the DFD or runs past the file, a DFD that overlaps the level
index or runs past the file, a DFD whose own size disagrees with the header's,
a DFD whose length or shape does not describe the format `vkFormat` names, and
a format they have no block to read. They do not read the individual level
index entries or verify level payloads. `psnr` checks the entry's offset and
length before reading a level. The offset must start after the declared
metadata and align to the format's block size (8 bytes for BC1/BC4, 16 bytes
for BC3/BC5/BC7).

## Validation

`ktx` from KTX-Software 4.4.2 reports `Validation successful` for the written
KTX2 files, including the sRGB BC7, BC1 and BC3 mip chains. `file` reports the
DDS files as `DXGI format: BC1_UNORM`, `BC3_UNORM`, `BC5_UNORM` and
`BC7_UNORM` (or the matching format). The container writers' own tests check
every header field they emit.

The DDS header describes a level's size in 32 bits
(`dwPitchOrLinearSize`), so the writer rejects a level that does not fit
(`LevelTooLarge`) instead of trapping in the cast. Dimensions stay bounded at
2^24 by the chain validator both writers share; a BC7 level of 65536x65536 is
exactly 2^32 bytes and is refused, while the same grid in BC1's 8 bytes per
block fits. `linearSizeFits` is the helper the test calls, so no
multi-gigabyte allocation is needed.

ImageMagick 7.1.2 reads the DDS output without knowing anything about this
port, and on the 128x64 fixture its decode is byte-identical to `psnr`'s
decode of the same payload: BC1 and BC3 over RGBA, BC5 over RG, BC7 over
RGBA, maximum channel difference 0. Its DDS reader does not accept BC4.
Repeat it on the committed fixture with:

```bash
zig build
zig build psnr
in=src/bc7e/fixtures/mixed_128x64.png
zig-out/bin/bc7enc --pixel-format bc7 "$in" -o texture.dds
magick texture.dds -depth 8 rgba:texture.rgba
zig-out/bin/psnr --format bc7 --channel rgba texture.rgba 128 64 texture.dds
```

`psnr` reads any mip level (`--level N`, default 0) from the DX10 DDS or KTX2
directly (or a raw payload, which has only level 0), and also from a legacy
fourCC DDS for BC1-BC5 — the form upstream's command-line tool writes —
recognising DXT1, DXT5, ATI1/BC4U and ATI2/BC5U. With a level above zero, pass
that level's dimensions and a source of the same size. It prints
`psnr=99.000 dB channels=rgba max=0` when the two decodes agree.
For BC1 and BC3 use the same channels, for BC5 use `--channel rg`, and change
the width and height for any other image.
