---
kind: decision
status: Decided
---

# 0004: Tool inputs, containers and mip policy

**Kind:** `decision`

## Question

What should the command-line tool read, what should it write, and should it
generate mip levels?

## Options

Input:

1. PNG only: all standard colour types, 8- and 16-bit samples, interlaced or
   not, decoded to RGBA8.
2. PNG plus PPM/PGM as a simple fallback.
3. PNG plus JPEG.

For the optional alpha mask (`--alpha-from`): take the mask's green channel
(upstream's rule), or take the mask's own alpha channel (the intuitive reading,
but not what the original does).

Containers:

1. DDS with a DX10 header for every format, and KTX2.
2. DDS only.
3. KTX2 only.
4. KTX1 and DDS.

Mips:

1. Opt-in with `--mips`, full chain to 1x1, sRGB averaged in linear light.
2. Always generate mips.
3. Never generate mips.

## Decision

- **Input:** PNG only (option 1). JPEG is excluded because its lossy
  pre-encoding would confound the encoder comparison, and PPM/PGM adds no
  capability the committed PNG fixtures do not give the tests.
- **Containers:** DDS with a DX10 header for every format, and KTX2
  (option 1). DX10 for BC1-BC5 too, so one writer covers every format and the
  sRGB DXGI value is explicit; DX9 fourCCs are not written.
- **Mips:** opt-in with `--mips`, full chain to 1x1 (option 1). For an sRGB
  image the RGB channels are converted to linear light, averaged, and
  converted back; alpha and non-sRGB data are averaged as stored. Each new
  texel is the area average of an integer source region, `[x*W/nw,
  (x+1)*W/nw)` by `[y*H/nh, (y+1)*H/nh)`, where `nw = max(1, W/2)` and `nh =
  max(1, H/2)`. An odd trailing row or column therefore joins the last bin of
  that axis instead of being dropped, which is a box resample over the whole
  source, not an edge-clamped 2x2 filter. An image with a zero dimension is
  rejected by `generateMips` as `EmptyImage`, and a pixel count that does not
  match its dimensions as `LengthMismatch`; the PNG reader never produces
  either.

The tool takes `--srgb` to declare the input sRGB and to select the sRGB
DXGI/Vulkan format when one exists. BC4 and BC5 keep their linear format
declarations and still use linear-light mip averaging with `--srgb`.
Without the flag the tool treats the input as linear data and averages the
stored samples. The format mappings are in the
[container contract](../contracts/containers.md).

`--alpha-from FILE` is a second read of the same PNG reader, and it exists
because upstream's tool has `-a`: the mask's green channel becomes the source's
alpha over the shared top-left area. It is applied after the source is decoded
and before `--flip-y` and mip generation, which is upstream's order, so a mask
is pasted unflipped and then moves with the picture. The green channel is the
one upstream reads; keeping that rather than "the mask's alpha" is what lets a
grey or RGB mask stand in for an alpha channel, and it is the documented
contract in [`../contracts/png-input.md`](../contracts/png-input.md) rather than
an accident of the reader.

The container is 2D, one surface, no arrays, cubemaps or supercompression.
The shipped pixel formats are BC1, BC3, BC4, BC5 and BC7. They landed as BC7
in step 3 and BC1/BC3/BC4/BC5 in step 4; the RDO post-pass landed in step 6.

## Reasons

PNG is what upstream reads and what the two target consumers (DDS and KTX2)
expect as a source. Supporting every PNG colour type means a gray mask or a
paletted sprite needs no conversion tool. PPM would be easy but untested by
any real use; the committed PNG fixtures are generated once and are stable.

One DDS writer with a DX10 header is less code and less ambiguity than the
upstream's DX9/DX10 split, and every current DDS reader accepts it. KTX2 is
the Khronos container in active use and carries the Vulkan format explicitly;
KTX1 is legacy.

Mip averages in linear light because averaging gamma-encoded values darkens
the result. Alpha is not gamma-encoded, so it averages linearly even in an
sRGB image. Opt-in keeps the default a single level, which is what a texture
author who already made mips wants.

## Cost

- No JPEG, no PPM, no KTX1; a caller with those formats converts first.
- DX9-only consumers cannot read the DDS output; they are rare and can read
  KTX2 or convert.
- The first KTX2 writer must emit a data format descriptor (DFD); that is
  more work than a DDS header and is validated against the specification and
  an independent reader.

## Reopens if

A consumer needs KTX1 or a DX9 header, a real workflow supplies PPM/JPEG, or
KTX2 requires a feature (arrays, cubemaps) the first version omits.
