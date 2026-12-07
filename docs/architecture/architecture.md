---
kind: architecture
---

# Architecture

**Kind:** `architecture`

**Owns:** the modules of the library and the tool, the data flow between them,
and where new work goes.
**Not:** the public API's exact guarantees
([`../contracts/library.md`](../contracts/library.md)), the block layout
([`../contracts/formats.md`](../contracts/formats.md)), or the port order
([`../roadmaps/port.md`](../roadmaps/port.md)).

## Shape

One Zig module, `bc7enc` (`src/root.zig`), and one executable, `bc7enc`
(`src/main.zig`), which imports it. The library has no dependencies outside
Zig's standard library. The tool adds only its own PNG reader and container
writers; it does not link C.

```
src/
  root.zig            module root: re-exports, 64-bit check, version, tool entry
  main.zig            executable entry point
  bc7e.zig            BC7 compressor: the bc7e.ispc port, presets and params
  bc7e/tables.zig     the published BC7 tables (partitions, anchors, weights)
  bc7e/levels.zig     the x86-64 feature levels bc7e is also compiled for
  bc7e_kernel.zig     root of one such compilation, exported under its level
  bc7enc.zig          scalar BC7 compressor: the bc7enc.cpp port (step 5)
  rgbcx.zig           BC1/BC3/BC4/BC5: the rgbcx.cpp port (step 4)
  rgbcx/tables.bin    the ordering and selector tables, generated from rgbcx
  ert.zig             ERT and the per-format RDO post-process (step 6)
  decode.zig          BC1-BC7 decoders (step 2)
  decode_fast.zig     the second BC7 decoder: the bc7decomp.cpp port
  image.zig           texel buffers, sRGB, mip generation (step 3)
  png.zig             inflate + PNG decode, RGBA encode (step 3)
  dds.zig             DDS write and read (step 3)
  ktx2.zig            KTX2 write and read (step 3)
  tool.zig            argument parsing and the encode pipeline (step 3)
```

`compressed_texture.zig` defines the block formats, encoded mip levels and
mip-chain validation shared by both container writers.

## Data flow

The encoder is block-in, block-out. A caller supplies sixteen RGBA8 texels
per block, blocks in row-major order, and receives one 16-byte block each.
An image whose width or height is not a multiple of four is padded first.
The tool repeats the last row and column, which is the upstream convention.

```
RGBA8 image ──► image.blockTexels ──► bc7e.compressBlocksThreaded ──► BC7 payload
                (16 texels/block)    (params: preset + metric)       (16 bytes/block)
```

`bc7e` is per-block pure: a block's output depends only on its 16 texels and
the parameters, never on neighbouring blocks. Inside a block its texel loops
are 16-lane vectors. On x86-64, the build links kernels for feature levels
the target does not guarantee. ReleaseSafe also links a kernel for the
build target with safety checks disabled, on every architecture. Batch
encoding uses the highest usable kernel and produces the same bytes with
each one. [Decision 0008](../decisions/0008-bc7e-kernels.md) records the kernel
choices and measurements. Block independence makes parallel encoding safe.
The RDO pass looks at neighbouring blocks to find matches, so it runs after
all blocks are encoded.

`bc7enc.compressBlock` is the scalar alternative, selected with
`--bc7-encoder scalar`. Its single-block API writes to a caller-provided
buffer and returns whether it used the alpha path. Both BC7 encoders share the
tool's block extraction, mip chain and container writers. Their batch encoders
schedule work differently: bc7e claims chunks from a shared counter, and the
scalar encoder gives each worker a fixed range. Both preserve the same block
order regardless of scheduling.

`ert.applyLevel` is the post-process. It takes the encoded level in place, the
padded block-major source texels and the block grid, and runs `ert.cpp`'s ERT
over one base encoding in the upstream per-format shapes: BC1 with its
three-colour flags and the decode named by `Bc1Settings.approx` (the tool fills
that from `--bc1-approx`, so the scoring decode follows the flag), BC3 alpha
then colour, BC4 one channel, BC5 red then green, BC7 whole blocks. With
`Settings.multithreading` enabled and at least 4096 blocks, the pass can split
the level into consecutive ranges. A request of zero uses the CPU count, and
the resulting worker count is clamped to 1 through 128. Each range starts
with an empty match history, so changing the count can change the bytes.
`--rdo-sequential` is upstream's `-zt` and uses one range.
The tool runs it after every level is encoded and before the container write,
for every `--pixel-format`, when `--rdo-lambda` is above zero.

This is the upstream RDO encoder's post-process stage. `rdo_bc_encoder.cpp`
base-encodes each block once and then calls ERT with the per-format component,
weight, lookback and MSE-scale settings; it contains no separate candidate
search. The tool's RDO bytes match upstream `bc7enc -z -zt` for every format
when BC1 is given `--bc1-3color --bc1-transparent-black`, the two flags
upstream turns on by default and this tool leaves off.

The tool's path is: decode PNG to RGBA8, generate mips if asked, encode each
level, then write DDS or KTX2. It encodes all levels into memory before
writing, so a container writer receives complete levels in order. `--unpack`
adds a second output: the chosen level's blocks are decoded back to RGBA8 with
the same decoder the tests use, and written as a PNG.

## Where new work goes

- A new BC7 mode or a change to block selection: `bc7e.zig`, with the table it
  needs in `bc7e/tables.zig`.
- A new format encoder: its own file, plus a decoder in `decode.zig` so the
  quality harness can measure it; the format's block layout goes in
  [`contracts/formats.md`](../contracts/formats.md).
- A change to the RDO pass: `ert.zig` for the transform, `applyLevel` for the
  per-format call shape. A new format's RDO callback and weights belong there,
  not in the encoder.
- A new container or input format: its own file; the tool calls it in
  `tool.zig`.
- A tuning knob that upstream exposes: the parameter struct in `bc7e.zig`
  (bc7e) or `bc7enc.zig` (scalar BC7), then the contract page.
- Test data and comparison harness: `tools/`, never in the library.
