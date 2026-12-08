---
kind: contract
---

# Library contract

**Kind:** `contract`

**Owns:** the public Zig surface `src/root.zig` exports, `src/bc7e.zig` and the
other format modules: names, arguments, guarantees, errors and threading.
**Not:** how the encoder works ([`../architecture/architecture.md`](../architecture/architecture.md)),
the bit layout ([`formats.md`](formats.md)), or which presets to use
([`../cookbook/benchmarking.md`](../cookbook/benchmarking.md)).

## Names

The module mirrors the upstream public surface, Zig-cased:

| Upstream (bc7e.ispc) | Zig |
|---|---|
| `bc7e_compress_block_init()` | `init()` |
| `bc7e_compress_blocks(...)` | `compressBlocks(blocks, pixels, params)` |
| `bc7e_compress_block_params_init(p, perceptual)` | `Params.init(metric)` |
| `..._init_ultrafast` | `Params.ultrafast(metric)` |
| `..._init_veryfast` | `Params.veryfast(metric)` |
| `..._init_fast` | `Params.fast(metric)` |
| `..._init_basic` | `Params.basic(metric)` |
| `..._init_slow` | `Params.slow(metric)` |
| `..._init_veryslow` | `Params.veryslow(metric)` |
| `..._init_slowest` | `Params.slowest(metric)` |

The metric is `Metric.perceptual` or `Metric.linear`, replacing the upstream
`bool perceptual`.

## Guarantees

- **Texels** are `[4]u8` RGBA and are grouped into consecutive 4x4 blocks.
  Within each block, texels are row-major with the top row first. For an
  image stored as full scanlines, use `image.blockTexels` to gather the
  blocks before calling the batch encoder. The pixel slice holds
  `block_count * 16` texels and the output slice holds `block_count * 16` bytes.
- **Block order** is row-major over the block grid.
- **Purity.** A block's bytes depend only on its 16 texels and `params`.
  Two calls with the same input produce the same bytes, in any order, on any
  thread count and on any target: the vector loops keep the scalar order of
  every float operation, so the register width cannot reach the result. (This
  is the property the upstream determinism fix restored.) The golden test in
  `src/bc7e.zig` pins fourteen SHA-256 digests and the closeness of their
  decode, and `tools/determinism-check.sh` runs it built for each x86-64
  level and for ARM64.
- **Kernels.** On x86-64 the module carries the encoder compiled for
  x86-64-v2 and x86-64-v3 wherever the build's own target does not guarantee
  them. `init` and the batch encoders select and cache the highest usable
  kernel. Direct calls to `compressBlock` use the current compilation's code.
  `bc7e.kernelName` reports the batch choice as `build`, `base`, `v2` or `v3`.
  A ReleaseSafe build links `base` on every architecture, compiled for the
  build's target with safety checks disabled. `OpaqueSettings`, `AlphaSettings`
  and `Params` are `extern struct` so every kernel reads the same layout.
  See [decision 0008](../decisions/0008-bc7e-kernels.md).
- **Partial blocks.** A caller whose image is not a multiple of four fills the
  edge itself; the library sees 16 texels per block. The tool repeats the last
  row and column.
- **No allocation** in `compressBlocks`. The caller owns both slices.
- **Exactness target.** For the upstream presets and metrics, the output is
  byte-identical to the scalar algorithm, as built by ISPC with
  `--target=sse2` and without fast-math, and to the scalar C++ port in
  basis_universal. The default CMake build dispatches to AVX2, whose bytes
  differ on some blocks because bc7e.ispc uses `cif` on conditions that vary
  between blocks; the port measures that difference and does not copy it
  ([decision 0003](../decisions/0003-exactness-target.md)). Silent divergence
  from the scalar target is a defect.

`Params` fields are public, and three of them have a boundary rule:

- `uber_level` above 4 is capped at 4, the presets' maximum (the reason is in
  the scalar section below).
- `alpha_settings.mode67_error_weight_mul` multiplies the weight vector with
  wrapping `u32` arithmetic, as upstream's unsigned multiply does, so any
  multiplier is accepted.
- The four `max_*_partitions_to_try` counts behave as the mode's partition
  count when asked for more, because no more solutions exist; the value is
  converted to a signed count internally and cannot trap.
- A mode can be switched off twice: its `use_mode` bit can be set while the
  field that gates its sub-options is zero — a partition count of zero for
  modes 0, 1, 2, 3 and 7, `mode4_rotation_mask` or `mode4_index_mask` zero for
  mode 4, `mode5_rotation_mask` zero for mode 5. Every such set still writes a
  block: the mode runs zero candidates, the encoder reports that nothing ran,
  and the mode 6 fallback in [Errors](#errors) applies. Upstream leaves the
  block uninitialised for the same sets. A test drives ten such sets over an
  opaque and an alpha block, including zero and one refinement pass, the lowest
  uber level with and without the p-bit search, and a partition count past any
  mode's count.

Two internal details are reproduced rather than corrected, because the encoded
bytes depend on them:
- **The mode 7 endpoint table's `best` is a running minimum.** Upstream
  declares it once per component and writes it once per p-bit pair without
  resetting, so the four stored entries are non-increasing in error and an
  entry's endpoints can belong to an earlier pair. The port does the same; a
  per-pair reset would be a different table, and the encoder's p-bit choice
  depends on it. A test pins both properties: some stored entry's endpoints do
  not achieve the error stored beside them, and the errors never rise across
  the pair order.
- **The alpha error term wraps in `u32`.** Upstream multiplies `be * be` (an
  `int32_t`) by `weights[3]` (a `uint32_t`), so the product wraps modulo 2^32
  before the `u64` accumulator sees it. The presets' weights are far below the
  point where that matters; a caller's large weight would otherwise score
  differently from upstream.

Two internal details are defined choices where upstream is undefined, and
are stated here because an undocumented difference would be a defect:

- **A mode 3 cell packed as one colour, or through the average-colour path,
  keeps p-bits of zero.** The one-colour packers (`packMode24ToOneColor`) and the
  average-colour pack write endpoints, selectors and error but never the p-bits;
  modes 2 and 4 have none, and mode 3 has one per endpoint, two per subset.
  `encodeBc7Block` writes both bits for the subset from the result. Upstream
  reads those bits from a result structure it never initialised there.
  The port initialises them to zero for deterministic output. The decoded
  endpoints are within one quantisation step of the one-colour value.
  The committed fixtures and the 623-case sweep match the reference, so the
  choice coincides with the reference build's output on those images.
- **A mode 6 trial whose endpoints match keeps selector 0.** The 16-weight
  projection divides by the sum of squared endpoint gaps. That sum is an
  integer, and it is zero when the two endpoints are the same colour, which a
  block one code off a constant reaches after quantisation. Upstream's
  division is then NaN and the cast to a selector index is undefined. Every
  selector is the same colour, and the exhaustive selector loop keeps 0 on a
  tie, so the projection uses a factor of 0 and lands on that selector.

## Threading

`compressBlocks` is single-threaded. `compressBlocksThreaded` takes an
allocator and a thread count (`0` means one per CPU); its workers take chunks
of blocks from a shared counter until none are left, so a worker that drew
easy blocks takes more. Because blocks are pure, the result is identical to
the single-threaded path for the same input, whichever worker encodes a block. The count is capped at four times the
CPU count and at the block count: threads past the CPU count buy no throughput
on a pure block-parallel loop, and an unbounded request would spawn whatever
number the caller typed. Upstream's tool clamps its own thread count to 128 for
the same reason; the port's cap is a multiple of the CPU count instead, so it
follows the machine. Errors are allocation failures, `std.Thread.spawn`
failures (thread or resource limits), and misuse (wrong slice lengths; a thread
count above the cap is clamped, not rejected). If a spawn fails after some
workers have started, those workers are told there is nothing more to take and
joined before the error is returned, and
may already have written their blocks; the caller must treat the output as
undefined on error.

## Initialisation

`init()` builds the lookup tables the encoder uses to choose endpoint
quantisation. It is idempotent and thread-safe in this port (upstream requires
a single call before any worker starts). `compressBlock` checks readiness
before encoding. Batch kernels check once per invocation before their block
loop. When the tables are ready, the check reads one atomic flag. An earlier
lock taken on every block cost 89% of an ultrafast run on 32 threads
([report](../reports/2026-11-17-bc7e-speed.md)). The explicit call remains for
symmetry with upstream and to keep the first block's latency out of a timed loop.

`rgbcx.init(mode)` selects the process-wide BC1 approximation under an
exclusive lock. The common tables and each mode's match tables are built
once. BC1 and the colour half of BC3 take one atomic snapshot per block, so
each block uses one complete set of tables. Select the approximation before
starting workers and keep it fixed for the batch when every block must use
the same mode.

BC1, BC3 and `encodeBc5Basic` initialise the tables with `.ideal` on first
use when no explicit initialisation has happened. Lazy initialisation checks
again under the exclusive lock and preserves any mode installed by an explicit
`rgbcx.init(mode)` while it waited. Basic BC5 enters the same initialisation
path, and its blocks are two BC4 encodes independent of the approximation.
BC4 and the other BC5 entry points can run without initialising the tables.
Upstream requires explicit initialisation before encoding.

The mode-change regression tests in `src/rgbcx.zig` exercise encoding
concurrently with initialisation. ThreadSanitizer detected a race on the
endpoint match table before the fix and passed the regression test after it.


## Errors

| Condition | Result |
|---|---|
| `blocks.len % 16 != 0` (a partial block) | `error.LengthMismatch` |
| `pixels.len != blocks.len` (one 16-texel block per 16 output bytes) | `error.LengthMismatch` |
| allocation failure in the threaded path | `error.OutOfMemory` |
| thread creation failure | the `std.Thread.spawn` error, after joining any workers already started |
| a mode the parameter set disables for every block | never an error: the encoder falls back to mode 6 |

The fallback covers both block classes: with every `opaque_settings.use_mode`
false an opaque block is encoded as mode 6, and with all four
`alpha_settings.use_mode*` false an alpha-bearing block is. Upstream leaves the
block uninitialised in both cases (its `opt_results` is never filled), so there
is no upstream byte sequence to match; encoding it as mode 6 keeps the call
total and matches what the scalar encoder's contract already promised.

Allocation-failure tests inject failures through the allocator passed to
`ert.applyLevel`, `bc7e.compressBlocksThreaded`, `image.generateMips` and
`png.decode`. For the decoder, this is the returned pixel buffer. Its
temporary buffers use a separate arena. The `png.encode` tests distinguish
an allocation failure while compressing (`error.OutOfMemory`) from a failure
while writing the result to the caller's writer (`error.WriteFailed`).

## Stability

The module is 0.x. A change to the block bytes is a quality change, gets a
CHANGELOG entry, and is measured against the previous commit; a change to a
name or a signature is a minor-version change.

## Support modules

`root.zig` also exports the modules the tool is built from. Their guarantees are
on the page named, so this is an inventory rather than a second statement:

| Module | Public surface | Guarantees live in |
|---|---|---|
| `image` | `Image`, `Rgba8`, `ColorSpace`, `srgbToLinear`, `linearToSrgb`, `average4`, `extractBlock`, `blockTexels`, `generateMips`, `generateMipsThreaded`, `MipChain`, `flipVertically`, `applyAlphaFrom` | the mip policy in [decision 0004](../decisions/0004-tool-inputs-containers.md); `generateMipsThreaded` splits each level's rows over a thread count (0 is one per CPU, a CPU count of zero is one worker, and a request above 64 is capped there) and returns the chain `generateMips` does at every count, which the test `a mip chain is the same at every thread count` pins; `srgbToLinear` reads a 256-entry compile-time table checked against the runtime formula with a relative tolerance of four times the `f32` machine epsilon; `generateMips` rejects an image with a zero dimension as `EmptyImage` and a pixel count that does not match its dimensions as `LengthMismatch`; `blockTexels` rejects that same mismatched count, and a block grid whose texel count does not fit `usize`, as `LengthMismatch`; `flipVertically` reverses rows in place, is a no-op for an empty image or fewer than two rows, and returns `LengthMismatch` when the buffer length does not match; `applyAlphaFrom` pastes a mask's green channel into the source's alpha over the shared top-left area, returns the covered size, and checks both buffers' lengths the same way; `extractBlock` and `blockTexels` read the 4x4 blocks the encoders and the RDO pass share, repeating the image's last row and column where a block runs past the edge |
| `png` | `decode`, `DecodedImage`, `encode` | [`png-input.md`](png-input.md) |
| `dds` | `Format`, `Level`, `Header`, `blockBytes`, `levelSize`, `linearSizeFits`, `validateChain`, `write`, `parseHeader`, `dxgiFormat`, `max_dimension` | [`containers.md`](containers.md) |
| `ktx2` | `Level`, `Header`, `write`, `parseHeader`, `vkFormat`, `hasSrgbVariant`, `header_size`, `level_index_size`, `identifier_bytes` | [`containers.md`](containers.md) |
| `tool` | `run`, `Exit`, `help_text`, `encodeLevel`, `Bc1Options`, `Bc45Options`, `Bc7Options`, `Bc7Encoder` | the README's option list and `--help` |

`tool.run` is the command-line entry point and exits the process on a usage or
input error with a code from `tool.Exit`: 0 when the run finished (a container
or a sweep CSV was written, or `--help` or `--version` printed), 2 for
a bad argument, a missing value or an output path that names the same file as
the input, 3 when an input cannot be read, 4 when it cannot be decoded, 5 when
an output cannot be written, and 1 for anything else
([contract](cli.md)). Exits 3, 4 and 5 name the
file — `cannot read <path>`, `cannot decode <path>`, `cannot write
<path>` — including a picture in a `--sweep` listing and the `--alpha-from`
mask, because a batch run otherwise cannot tell which file failed. Before
truncating a measurement output or replacing the container,
the tool compares the filesystem identity (device and inode) of every file
that run opened: the input, the alpha mask, the container, the unpacked PNG,
the CSV and the report. A sweep does the same for the listing, each picture,
the mask and the CSV it will write. A symbolic link, a hard link or an aliased
parent directory is refused as well as a different spelling of one path. Where
`statx` is unavailable, or on another OS, it falls back to the inode alone,
which still catches an alias on one filesystem. An inode of 0 is not an
identity: FAT and exFAT report 0 for every file, and matching it would refuse
every output on that volume. On those volumes the tool compares the resolved
paths instead, and on Windows that comparison ignores case, so `texture.png`
and `Texture.PNG` are still one file. On Windows a path whose final component is a
reserved device name (`CON`, `NUL`, `AUX`, `PRN`, `COM1`–`COM9`, `LPT1`–`LPT9`,
with or without an extension) is refused before it is opened.

Allocation and ownership depend on the entry point. For example,
`tool.encodeLevel` returns a caller-owned payload but uses a temporary arena
for BC7 scratch storage. `png.decode` also uses a temporary arena and returns
pixels owned by the caller.

## Scalar BC7

`src/bc7enc.zig` ports `bc7enc.cpp`, the compressor bc7e replaces. It encodes
modes 1 and 6 for opaque blocks and modes 5, 6 and 7 for blocks with alpha.

| Upstream (bc7enc.h) | Zig |
|---|---|
| `bc7enc_compress_block_init()` | `init()` |
| `bc7enc_compress_block(pBlock, pPixels, pParams)` | `compressBlock(block, pixels, params)` |
| `bc7enc_compress_block_params_init(p)` | `Params.init()` |
| `..._init_perceptual_weights` | `Params.initPerceptual()` |
| `..._init_linear_weights` | `Params.initLinear()` |
| the RDO encoder's reduced-entropy settings | `reducedEntropyParams(metric, has_alpha)` |
| the same, per weight | `reducedEntropyParamsPolicy(metric, ReducedEntropyPolicy)` |
| `bc7enc_compress_block_params` | `Params` |
| `bc7enc_compress_blocks` (the tool's loop) | `compressBlocks` / `compressBlocksThreaded` |

`compressBlock` writes 16 bytes to `block` and returns true when any of the 16
texels has alpha < 255, or when `Params.force_alpha` is set — upstream's return
value, which is not an error code.

The texel layout, block order, purity and thread guarantees are the same as
bc7e's above. `Params` mirrors `bc7enc_compress_block_params` field for field:
`mode_mask`, `max_partitions` (0 disables mode 1), `weights[4]`, `uber_level`,
`perceptual`, `try_least_squares`, `mode17_partition_estimation_filterbank`,
`force_alpha`, `force_selectors` and `selectors[16]`,
`quant_mode6_endpoints`, `bias_mode1_pbits`, `pbit1_weight`, the four mode
error weights and `low_frequency_partition_weight`.

A forced selector is a precondition, not a checked argument: each of the 16
entries must be below the selector count of the mode that ends up encoding the
block — 4, 8 or 16 depending on the mode, and the mode depends on the block and
the mask. Upstream indexes a 16-entry table with the value and reads
uninitialised stack for anything past the mode's count, so there is no upstream
byte sequence to match; generating the mode-5 fixture with values above 3
segfaulted the reference probe, which is why that fixture forces 0..3. The port
indexes the same table, asserts the 0..15 range that keeps the index inside it,
and states the narrower rule here: a caller who forces selectors should force
them for a mask that admits one mode, so the count is known.

`weights` are u32 and are multiplied by 4, and by the perceptual
luma/chroma factors, when `perceptual` is set. Upstream casts that product
straight to `int`, which is undefined outside the int range; the port
saturates at `u32`'s limit instead, so any weight value is accepted and no
call traps. `low_frequency_partition_weight` above 1 can push the partition
estimate past the 64-bit range, where upstream's cast is undefined; the port
saturates that too. The error accumulators use upstream's unsigned 64-bit
arithmetic, which is modular: an estimate that encodes a negative term wraps
instead of trapping.

`uber_level` is documented as 0..`MAX_UBER_LEVEL` (4). A larger value is
capped at that maximum: upstream's selector-window width is `uber_level - 2`,
which for a larger value becomes an unbounded scan and, in the Zig port as
written, an undefined float-to-int cast. Upstream's own command line clamps
its uber option the same way. bc7e's `Params.uber_level` is capped at 4 for
the same reason.

The four mode-error weights and `pbit1_weight` are `f32` multipliers. Upstream
scales an error estimate in `f32` and casts the result straight to
`uint64_t`, which is undefined for a negative or non-finite weight and for a
product at or above 2^64. The port keeps that arithmetic for every weight
upstream defines — any finite weight at or above 0 whose product fits — and
otherwise maps the weight to the neutral 1.0 before scaling; a product that
would not fit saturates at `u64`'s limit. Any `f32` value is therefore
accepted and no call traps. Weight 0 is defined upstream and still zeroes that
mode's estimate.

Each of those fields has a committed fixture made by
`tools/make-bc7enc-fixtures.sh`: `weight-mode1`, `weight-mode5`,
`weight-mode6`, `weight-mode7`, `pbit1-weight`, `lowfreq-weight` and
`weights-rgba`, the last with an asymmetric weight vector. They pin the
scaling against the reference encoder rather than only the neutral 1.0 that the
preset cases use, and each one's bytes differ from the unweighted run, so a
port that ignored the field would fail.

Seven more fixtures exercise *combinations* of two settings that reach the same
code path, where either alone would not show the interaction: reduced entropy
with `uber_level` 2, reduced entropy with the filterbank back on (the tool's
`--scalar-filterbank on` under `-e`), forced selectors on the mode 5 alpha path,
the mode 1 p-bit bias at uber 2, quantised mode 6 endpoints with a mode 6 error
weight, modes 1 and 6 without least squares, and a forced-alpha mode 7 run.

`init()` builds the derived tables and is idempotent and thread-safe.
Single-block and batch calls check that the tables are ready before encoding
starts. The published tables come from
`src/bc7e/tables.zig`.

`reducedEntropyParams(metric, has_alpha)` starts from the metric default and
applies the upstream RDO encoder's `m_bc7enc_reduce_entropy` settings:

| Field | Value |
|---|---|
| `mode17_partition_estimation_filterbank` | false |
| `mode5_error_weight` | 0.7 when the image has alpha, else unchanged |
| `mode6_error_weight` | 0.6 with alpha, 0.4 without |
| `low_frequency_partition_weight` | 0.9999 |
| `quant_mode6_endpoints` | true |
| `pbit1_weight` | 1.3 |

The caller decides `has_alpha`. Upstream's RDO encoder *intends* to pass the
image-level flag, but `init_source_image` computes a local `has_alpha` and
never stores it in the `m_has_alpha` member, which stays false (only assigned
in the constructor and `clear`). Its `-e` path therefore always takes the
opaque branch, even for an image with alpha. Matching upstream's bytes means
passing `false`; the tool does that, and the parameter stays so a library
caller can choose the alpha weights.

`reducedEntropyParamsPolicy(metric, policy)` takes the same set one change at
a time. Each `ReducedEntropyPolicy` field left `true` applies its row above;
set to `false` it skips only that row, which is what upstream's `-zw`, `-zp`,
`-zq` and `-zo` do inside its `-e` branch — the filterbank stays off and the
other rows stay applied. `policy.has_alpha` selects the alpha pair, so the
shorthand is exactly `reducedEntropyParamsPolicy(metric, .{ .has_alpha =
has_alpha })`.

If a parameter set enables none of the modes a block needs, the port forces
mode 6 for that block. Upstream asserts instead; the fallback keeps a library
call total for an otherwise valid call. "Enables none" includes a mode that is
switched off twice: mode 1 needs both its mask bit and a non-zero
`max_partitions`, so `mode_mask = 1 << 1` with `max_partitions = 0` runs no
opaque mode and takes the fallback.

The tool exposes this encoder as `--bc7-encoder scalar`, with
`--reduced-entropy` for the parameter set above and `--scalar-uber`,
`--scalar-max-partitions` and `--scalar-filterbank` for the matching
parameters. `--reduced-entropy` is rejected unless the scalar encoder is
selected. Because the reduced-entropy set turns the filterbank off, the
filterbank option changes nothing unless it is given: an explicit
`--scalar-filterbank` is the only override, so the default `-e` output keeps
upstream's setting.

The four weights of the set are reachable one at a time, matching upstream's
`-zw`, `-zp`, `-zq` and `-zo`: `--reduced-weight-modes`,
`--reduced-low-freq-partitions`, `--reduced-quant-mode6` and
`--reduced-pbit1-weighting`, each `on|off` and each on by default. A toggle
given without `--reduced-entropy` is `ReducedToggleNeedsReducedEntropy`
(exit 2) rather than silently ignored, because upstream's options sit inside
its `-e` branch and would have no effect there either.

`reducedEntropyParams` leaves `uber_level` alone, as upstream does: the RDO
encoder applies its reduced-entropy settings on top of whatever uber level the
parameters already hold. The upstream RDO encoder defaults that level to 6
(`rdo_bc_encoder.h`) and clamps it to `BC7ENC_MAX_UBER_LEVEL`, which is 4
(`rdo_bc_encoder.cpp`), so the tool's `--scalar-uber` default is 4; both plain
and reduced-entropy encodes through the CLI run at that level unless the
option overrides it.

## Decoder

`src/decode.zig` exposes one function per format:

```zig
pub fn decodeBlock(block: *const [16]u8, pixels: *[16][4]u8) error{InvalidBlock}!void
pub fn decodeBc1(block: *const [8]u8, pixels: *[16][4]u8, variant: Bc1Variant) bool
pub fn decodeBc1Colors(block: *const [8]u8, variant: Bc1Variant) Bc1Colors
pub fn decodeBc3(block: *const [16]u8, pixels: *[16][4]u8, variant: Bc1Variant) bool
pub fn decodeBc4(block: *const [8]u8, pixels: *[16][4]u8) void
pub fn decodeBc4Values(block: *const [8]u8, values: *[16]u8) void
pub fn decodeBc5(block: *const [16]u8, pixels: *[16][4]u8) void
pub fn decodeBc5Channels(block: *const [16]u8, pixels: *[16][4]u8, chan0: usize, chan1: usize) void
```

Each fills 16 RGBA8 texels in row-major order. `Bc1Variant` is `ideal`,
`ideal_round4`, `nvidia` or `amd`; `decodeBc1` returns true for a
punch-through block (selector 3 is transparent black), and `decodeBc3` returns
its colour half's flag, as rgbcx's `unpack_bc3` does. `decodeBc1Colors` is
upstream's `unpack_bc1_block_colors`: the four palette colours and the flag,
without the selectors, and a test checks every fixture block's palette against
the texel decode in all four variants.

`decodeBc5Channels` is upstream's `unpack_bc5(block, pixels, chan0, chan1,
stride)`: it writes the block's two channels into the channels the caller names
and leaves the others as they were, which is what a BC5 texture encoded from
blue and alpha needs. `decodeBc5` is the red-and-green case with zeros in blue
and an opaque alpha. The stride-taking forms are `decodeBc4Strided` and
`decodeBc5Strided`, which take a byte slice and a stride instead of sixteen
`Rgba` values; they refuse a layout the slice cannot hold and write nothing
but the named channels, and the encoders' `StridedError` note in the BC4/BC5
section covers the same checks on the way in.

`decodeBc1Into(block, pixels, variant, set_alpha)` and `decodeBc4Into(block,
pixels)` are the same idea for the other two: upstream's `unpack_bc1` takes a
`set_alpha` flag and its `unpack_bc4` writes one channel, so a caller
compositing into an existing buffer keeps that buffer's alpha or its green,
blue and alpha respectively. The plain `decodeBc1` and `decodeBc4` are the
convenience forms, which is why the table below lists zeros and an opaque alpha
for the channels a format does not carry.

Conventions for channels a format does not carry:

| Format | R | G | B | A |
|---|---|---|---|---|
| BC4 | value | 0 | 0 | 255 |
| BC5 | first BC4 | second BC4 | 0 | 255 |

`decodeBlock` (BC7) returns `error.InvalidBlock` when no mode bit is set. It
does not panic on any byte pattern; the RDO callback in step 6 relies on that.
A block whose mode is valid always decodes, as the format has no other invalid
patterns. BC1, BC3, BC4 and BC5 have no invalid patterns.

### The two BC7 decoders

Upstream ships two BC7 decoders with different internals and the same output,
and both are ported:

| Upstream | Zig | Shape |
|---|---|---|
| `bc7decomp_ref.cpp` | `src/decode.zig`, `decodeBlock` | reads each field with a bit cursor |
| `bc7decomp.cpp` | `src/decode_fast.zig`, `decodeBlockFast` | slices each channel out of a shifted 64-bit word and splices the anchor index's zero back into the packed index stream |

```zig
pub fn decodeBlockFast(block: *const [16]u8, pixels: *[16][4]u8) error{InvalidBlock}!void
```

`decodeBlockFast` uses the same conventions as `decodeBlock`: RGBA8, row-major
4x4, `error.InvalidBlock` exactly when the first byte has no mode bit set. The
SSE2 intrinsics are not ported; the shared arithmetic is the C++ scalar
fallback, which the SIMD path also computes. `src/root.zig` exports it as
`decode_fast.decodeBlockFast`.

One difference between the two on the error path is upstream's, and is kept:
`bc7decomp.cpp` zeroes all 16 texels before returning false, so
`decodeBlockFast` zeroes the buffer, while `bc7decomp_ref.cpp` leaves it
untouched and so does `decodeBlock`. A caller that ignores the error therefore
reads zeros from the fast decoder and stale texels from the reference one —
which is what the two upstream decoders do, and a reason to check the error.

For a source-only consumer, copy `src/decode_fast.zig` and `src/bc7e/tables.zig` preserving their relative paths, with the licence notices listed in NOTICE. These two files compile and test together on Zig 0.17.1. The fixture comparison with the reference decoder runs in the full library suite.

Exactness evidence, all through `zig build test`:

- 1,024 generated blocks (128 per mode) decode texel for texel against both
  upstream decoders. `src/decode_fast/fixtures/` holds the blocks and each
  decoder's pixels; the set covers every mode, every partition of every
  partitioned mode (16 for mode 0, 64 for modes 1, 2, 3 and 7), all four
  rotations, both index-selection values of mode 4, and blocks whose endpoints,
  p-bits and indices sit at the extremes. Mode 5 has no index-selection bit: it
  reads rotation and then the endpoints.
- Both upstream decoders produce identical pixels for all 1,024 blocks, so the
  fixture asserts the two Zig decoders against each other as well.
- An out-of-tree run of 50,000 random valid blocks found no difference between
  either Zig decoder and the upstream bytes (`bc7dec-probe ref`/`fast`, both
  linked in one binary).
- The all-zero block is rejected by both.

Generation is `tools/make-bc7dec-fixtures.sh`; see
[`../cookbook/testing.md`](../cookbook/testing.md) for how to rerun it.

Every decoder was checked against the upstream rgbcx decoder on hand-made
blocks that cover both endpoint orderings, punch-through alpha, constant
endpoints and all selectors; the fixtures are committed under
`src/decode/fixtures/`. The BC7 decoder's output was checked against the
upstream tool's unpacked PNG and reproduces its PSNR numbers exactly on the
same DDS.

## BC1, BC3, BC4 and BC5

`src/rgbcx.zig` ports the rgbcx encoders:

| Upstream | Zig |
|---|---|
| `rgbcx::init(mode)` | `init(Bc1Approx)` |
| `encode_bc1(level, ...)` | `encodeBc1(level, pixels, allow_3color, transparent_black)` |
| `encode_bc1(flags, orderings, ...)` | `encodeBc1LowLevel(pixels, flags, total4, total3, force)` |
| `encode_bc1(level, ..., pForce_selectors)` | `encodeBc1Force(...)` |
| `encode_bc1_solid_block` | `encodeBc1SolidBlock(r, g, b, allow_3color)` |
| `encode_bc3(level, ...)` | `encodeBc3Basic(level, pixels)` |
| `encode_bc3(flags, orderings, ...)` | `encodeBc3WithFlags(pixels, flags, total4)` |
| `encode_bc3_hq(level, ...)` | `encodeBc3(level, pixels, radius, modes)` |
| `encode_bc4` | `encodeBc4Basic(pixels)` |
| `encode_bc4_hq` | `encodeBc4Hq(pixels, radius, modes, force)` |
| `encode_bc5` | `encodeBc5Basic(pixels, chan0, chan1)` |
| `encode_bc5_hq` | `encodeBc5Hq(pixels, chan0, chan1, radius, modes)` |
| `encode_bc4(..., stride)` | `encodeBc4Strided(pixels, stride)` |
| `encode_bc4_hq(..., stride, ...)` | `encodeBc4HqStrided(pixels, stride, radius, modes, force)` |
| `encode_bc5(..., stride)` | `encodeBc5Strided(pixels, chan0, chan1, stride)` |
| `encode_bc5_hq(..., stride, ...)` | `encodeBc5HqStrided(pixels, chan0, chan1, stride, radius, modes)` |
| `unpack_bc4(..., stride)` | `decode.decodeBc4Strided(block, pixels, stride)` |
| `unpack_bc5(..., stride)` | `decode.decodeBc5Strided(block, pixels, chan0, chan1, stride)` |

Upstream's six stride-taking entry points take a raw pointer and a byte stride
over interleaved data; these six take a slice and refuse a layout that does not
fit it instead of reading or writing past the end. `StridedError` names both
refusals: `StrideTooSmall` for a zero stride or a channel at or past the stride,
and `BufferTooShort` for a slice shorter than sixteen samples, the last one at
`15 * stride + channel`. A channel is a byte offset inside a pixel, as
upstream's is, so it is bounded by the stride and not by four — an eight-byte
texel can encode channels 4 and 7, and the tests cover a sixteen-byte stride at
6 and 13 as well as the RGBA cases. Gather and scatter are the packed call's
own input, so the bytes are identical to it at every stride: the tests compare
stride 1, 2, 3, 4, 5 and 8 against the packed entry point, including the HQ
error value and the forced-selector path. A strided decode writes only the
named channels, matching `decodeBc5Channels`' preservation of the others.
Upstream has no channel argument on the BC4 forms, so both read channel 0 of
each slot.

`encodeBc1` ignores alpha. Quality levels run 0..19: 0..18 are the published
levels and 19 is upstream's hidden exhaustive mode, which its tool accepts as
`MAX_LEVEL + 1` and which this port's `--bc1-level` also accepts. Forced
selectors and the low-level flag interface are exposed separately.
`encodeBc4Hq` returns both the block and its squared error, as upstream does.

The BC4 mode flags keep upstream's bit values: `BC4_USE_MODE8_FLAG` is 1,
`BC4_USE_MODE6_FLAG` is 2 and `BC4_USE_ALL_MODES` is 3. Bit 0 selects the
8-value endpoint order and bit 1 the 6-value order, so the two single-mode
constants are not interchangeable; a caller that passes the wrong value gets
the other order, not an error.

The HQ search radius is clamped to 255: a radius that large already covers
every endpoint value, so larger requests produce the same block, and clamping
keeps the candidate loop bounded. `encodeBc5Hq` and `encodeBc3` pass their
radius through the same clamp. The tool's `--bc45-radius` accepts 0..32,
upstream's own clamp for `-hr#`; that range is a subset of the library's. Forced selectors are 0..3 for BC1 (a 2-bit
field) and 0..7 for BC4/BC5 (3 bits); both are asserted in safe builds, as
upstream asserts the BC1 case. The BC1 approximation is
shared state; see the initialisation note above. These encoders are
single-threaded per call. The tool splits their blocks across `--threads`
workers, which is a pure speed change: every block is independent, so the bytes
do not depend on the thread count.

## ERT, the RDO post-processor

`src/ert.zig` ports `ert.cpp` and the two helpers `rdo_bc_encoder.cpp` uses for
the pass. Upstream's RDO encoder base-encodes each block once and then calls
ERT; there is no per-block candidate search in the pinned source. `applyLevel`
ports that orchestration, so the caller supplies the base encoding and gets
the same blocks upstream `bc7enc -z` produces for the same parameters.

| Upstream | Zig |
|---|---|
| `ert::reduce_entropy_params` | `ert.Params` |
| `ert::reduce_entropy` | `ert.reduceEntropy` |
| `ert::pUnpack_block_func` | `ert.UnpackFn` |
| `rdo_bc_encoder.cpp::compute_block_mse_scales` | `ert.computeBlockMseScales` |
| the per-format call shapes in `postprocess_rdo` | `ert.applyLevel` |

`Params` mirrors the upstream struct field for field, with upstream's defaults:
`lambda` 1.0, `lookback_window_size` 256, `max_allowed_rms_increase_ratio` 10,
`max_smooth_block_std_dev` 18, `smooth_block_max_mse_scale` 10,
`color_weights` 1/1/1/1, and `try_two_matches`, `allow_relative_movement`,
`skip_zero_mse_blocks` and `debug_output` false.

The pass scores in linear RGB and upstream's `init_encoder_params` clears the
perceptual flag for BC7 whenever the lambda is above zero, before either
encoder's parameters are built. The tool does the same: `--perceptual` selects
the base encode's metric only when RDO is off, so its bytes for
`--perceptual --rdo-lambda` equal the linear run's.

```zig
pub fn reduceEntropy(
    blocks: []u8,
    num_blocks: u32,
    total_block_stride_in_bytes: u32,
    block_size_to_optimize_in_bytes: u32,
    block_width: u32,
    block_height: u32,
    num_comps: u32,
    block_pixels: []const [4]u8,
    params: Params,
    total_modified: *u32,
    unpack: UnpackFn,
    user_data: ?*anyopaque,
    block_mse_scales: ?[]const f32,
) bool
```

- **Blocks.** `blocks` is the block payload, `total_block_stride_in_bytes`
  between blocks and `block_size_to_optimize_in_bytes` per block. A call may
  address one 8-byte channel of a 16-byte block (`stride` 16, size 8), which is
  how BC3's colour and BC5's channels are handled; the last block then only
  needs `size` bytes. `total_block_stride_in_bytes` must be at least
  `block_size_to_optimize_in_bytes`.
- **Pixels.** `block_pixels` holds `block_width * block_height` RGBA texels per
  block, block-major. `block_width * block_height` must be at most 16, the
  size the callback fills. Only `num_comps` channels are compared, weighted by
  `params.color_weights`; weights beyond `num_comps` must be zero.
- **Weights.** The four weights are summed in `u32`, so a set whose sum passes
  2^32 wraps exactly as upstream's `uint32_t` sum does, and a wrapped total of
  zero is rejected. Each term `weights[i] * d * d` is also `u32` arithmetic
  upstream, so a product past 2^32 wraps and the four terms of one texel are
  added in that width before the `u64` total receives them; the port does the
  same, which is why an unusually large weight produces upstream's number
  rather than an exact one. Any set upstream accepts is normalised by the same
  total; no weight value can trap. The reciprocal is taken in `f32`, as
  upstream does, so it is upstream's rounded value, not a mathematical exact
  one.
- **Callback.** `unpack` decodes the current bytes of one block into 16 RGBA
  texels and returns false to reject it. A rejected *original* block aborts the
  call with false; a rejected *trial* block is skipped. BC7 passes an invalid
  block through this path.
- **Scales.** `block_mse_scales`, when given and at least `num_blocks` long,
  overrides the computed smooth-block scale for entries greater than zero.
  At `max_smooth_block_std_dev` zero, a flat block has normalized deviation 0
  and a varying block has normalized deviation 1. These are the limits as the
  threshold approaches zero from above, selecting the full smooth-block scale
  and the 1.0 interpolation endpoint, respectively. The test
  "ERT scores flat blocks with a zero smoothness threshold" pins a BC4 match
  that removes one code of error from each texel of the second block.
  The test "a zero smoothness threshold keeps exact matches for flat blocks"
  checks the same replacement at positive and negative zero and at the
  smallest CLI threshold (0.000125).
  The test "zero smoothness threshold still scores flat blocks" checks that
  two flat BC4 blocks whose initial encodings are exact produce the same
  bytes and one modification at zero and at 0.000125. Before the zero-threshold
  guard, the flat block's score became NaN and the pass made zero modifications.
  Blocks whose deviation reaches the threshold use the exact 1.0 endpoint.
  With a smooth scale of 33,554,432, the original interpolation rounds this
  endpoint to zero in `f32`. The test "ERT keeps the distortion cost for
  varying blocks at a large smooth scale" pins a BC4 case where the zero
  weight let a replacement raise mean squared error from 1 to 26.
  The test "rough BC4 blocks keep their distortion cost at a large smooth
  scale" checks that a BC4 replacement keeps MSE at 121, where the zero
  weight previously let it rise to 122.
- **Out-params.** `total_modified` is incremented once per block written and is
  not reset, as upstream does; the caller starts it at zero.
- **No allocation and no I/O.** The hash table and work buffers are on the
  stack. Debug output, when enabled, goes to stderr. An empty pass reports
  0.00% for smooth blocks and second matches.
- **Return value.** `false` means an argument was out of range or a block could
  not be decoded; nothing is claimed about the bytes in that case. Valid
  arguments and blocks return true.
- **Exactness.** With the same blocks, pixels, parameters and callback, the
  output bytes and modified count match the pinned `ert.cpp` except in the
  zero-threshold flat-block and large-scale endpoint cases above. The remaining
  f32 operation order, the Deflate cost tables, the `hash_hsieh` arithmetic,
  the 256-block hash reset and the always-compiled continue handling are kept.
  `ERT_FAVOR_REP0_MATCHES` is 0 upstream, so REP0 matches are never favoured in
  the port either.

`computeBlockMseScales(allocator, block_pixels, blocks_x, blocks_y) ![]f32`
returns one value per block — 120.0 for an ultrasmooth block, -1.0 otherwise —
from the padded source texels. `adjustMseScales(scales, smooth_scale, lambda)`
applies `max(smooth_scale, scale * min(lambda, 3))` in place, as upstream does
before the BC1, BC3-colour and BC7 calls.

`applyLevel(allocator, blocks, block_pixels, blocks_x, blocks_y, format,
settings, bc1_settings) !u32` is the whole post-process for one level and
returns the number of blocks written. Both block-grid dimensions must be
positive. A zero dimension returns `error.LengthMismatch` in every format,
as tested in `src/ert.zig`. The tool calls it for these formats.

| Format | What runs |
|---|---|
| `.bc1` | one call, 3 components, the BC1 unpack named by `Bc1Settings.approx`, three-colour and transparent-black flags from `Bc1Settings`, MSE scales |
| `.bc3` | BC4 alpha (1 component, at offset 0), then BC1 colour (3 components, at offset 8), both flags off, the same approximation for the colour half, MSE scales on the colour call |
| `.bc4` | one call, 1 component, red |
| `.bc5` | red (offset 0), then green (offset 8), 1 component each |
| `.bc7` | one call, 4 components, the whole block, MSE scales |

The BC4 and BC5 encoders can read any of the four source channels — `encodeBc4Hq`
takes the chosen channel's array, `encodeBc5Hq` takes `chan0`/`chan1` — but
`applyLevel` scores BC4 on red and BC5 on red and green, because upstream's
`m_bc45_channel0/1` reach its base encoder and not the RDO pass. The tool's
`--bc4-channel` and `--bc5-channels` therefore change the encoder only.


`Bc1Settings.approx` is upstream's `m_bc1_mode`: the BC1 decode used to score
trial blocks. It does not select the encoder's own approximation tables, which
are global state chosen by `rgbcx.init`; the tool calls both with the same value
so encoding and scoring agree, as upstream's encoder does. `.ideal` is the
default and the value every committed ERT fixture was made with except the two
`*_nvidia_rdo_a` files, which pin the NVIDIA path.

`Bc1Settings.allow_3color` and `transparent_black` default to `true`, which is
upstream's `rdo_bc_params` default and means a library call with `.{}` scores
punch-through blocks the way the original does. The tool chooses its own values
for those two flags (both off unless `--bc1-3color` and
`--bc1-transparent-black` are given), so the struct default affects a library
caller only.

A block payload longer than `2^31 - 1` **bytes** is refused as
`error.TooManyBlocks`: the pass addresses blocks and window offsets with the
same `int` upstream uses, and those offsets are byte offsets into the payload,
so the byte length is the bound — not the block count. A plain `int` cast past
its range is implementation-defined upstream, so the port refuses the input
instead of trapping on the cast in a checked build. A BC7 level that large is
2 GiB of blocks, which no reachable image produces; the bound exists so a
library caller cannot trap.

Upstream, built with `NDEBUG`, accepts three arguments the port refuses, which
is the price of a total call rather than a trap: `num_comps` of zero (its
comparisons are all skipped and the pass still returns true), a block grid whose
area is zero (its own `uint32_t` product can wrap to zero and pass), and a
stride or lookback past `INT_MAX`. Each is `false` here, and the tool never asks
for any of them.

The lookback floor of 16 bytes applies to BC3, BC5 and BC7 only, matching
`postprocess_rdo`; BC1 and BC4 pass the configured value through.

`Settings` carries the command-line values (`lambda` 0, lookback 128,
`smooth_scale` 15, `custom_smooth_scale` false, maximum smooth std-dev 18, RMS
ratio 10, two matches on, relative movement off, zero-MSE skip off, ultrasmooth
on, debug off). A lambda of zero means the caller does not run the pass;
`applyLevel` itself does not treat zero specially. When
`custom_smooth_scale` is false, `applyLevel` uses upstream's per-format
automatic formulas: 15..50 with lambda/4 for BC7, 15..50 with lambda/8 for BC1
and BC3 colour, and 10..30 with lambda/4 for BC4, BC5 and BC3 alpha. Setting
`custom_smooth_scale` uses `smooth_scale` instead; the tool's
`--rdo-smooth-scale` does that.

The block grid must be passed correctly for `computeBlockMseScales`: its
dilation, growth and region filters work on a 2D neighbourhood, so a 32x16
block image is not the same as a 512x1 list.

### Composing an encode

Upstream's `rdo_bc_encoder` is one object that owns the source, the padded
copy, the parameters, the base blocks and the final blocks. This port ships the
same steps as functions, and
[decision 0007](../decisions/0007-rdo-composition.md) records that the object
is not part of parity. A caller composes them in this order:

1. Decode the picture (or receive texels). Keep the source: `measureLevel0`
   style scoring needs it, and it is the only copy the encoder does not modify.
2. Build the padded, block-major texels with `image.blockTexels`: sixteen
   texels per block, blocks row-major, with `image.extractBlock`'s edge
   repetition. The encoders read full 4x4 blocks from it and the RDO pass
   compares trial blocks against it, so both want the same buffer.
3. Base-encode the padded image into the block payload. bc7e, the scalar
   encoder and rgbcx each take padded RGBA and write one block per call; the
   tool splits the block list across threads, and bytes do not depend on the
   split.
4. **Copy the payload** if the pre-RDO blocks matter: `applyLevel` rewrites the
   payload in place and its `total_modified` count is the number of blocks it
   wrote. Upstream's `get_blocks()` and its pre-RDO blocks are the same two
   buffers.
5. Call `ert.applyLevel` with the padded texels and the format's settings.
6. Write the container, and decode it with `decode.zig` (or `decode_fast.zig`)
   if a measurement or an unpacked image is also wanted.

Only step 4 is a difference from the C++ object: the buffers belong to the
caller, so nothing is retained that the caller did not ask for. `applyLevel`
allocates working storage for the pass — MSE scales for BC1, BC3 and BC7, and
per-channel texel copies for BC3 and BC5 — and frees it before returning.
Its return value counts writes across both component passes for BC3 and BC5,
so one block can contribute two writes.

### Threads

`Settings.multithreading` is upstream's `m_rdo_multithreading` and defaults on;
`Settings.threads` is upstream's `m_rdo_max_threads`, with 0 meaning one per CPU
and the count capped at **128**, upstream's own clamp on
`omp_get_max_threads()`. The cap is not the base encoders' four-times-the-CPU
one: that cap exists because a mistyped thread count should not spawn thousands
of OS threads, and it cannot change their output; the chunk count here *is* the
bytes, so it follows upstream's number exactly.

When multithreading is on, the count is above 1 and the level has at least
`min_multithreading_blocks` (4096) blocks, `applyLevel` splits the level into
that many consecutive ranges — `total / threads` blocks each, the remainder to
the last — and each range runs the per-format work with its own empty match
history, exactly as upstream's OpenMP loop does. A range's first blocks cannot
match anything before the range, so the split changes the bytes wherever the
source offered such a match. That is upstream's behaviour, not an artefact of
this port, and the tool exposes it as `--threads` (both encodes and the pass)
with `--rdo-sequential` for upstream's `-zt`. Below the block threshold the
settings are ignored and the sequential bytes come out.

**A block the scoring decoder rejects** stops its range where it is: the blocks
before it keep their new bytes, the rest of that range keeps the old ones, and
the call still succeeds, on one thread and on many. Upstream ignores
`reduce_entropy`'s return value, so this is its behaviour too. The tool passes
blocks produced by its own encoders.

`applyLevel` validates the payload, grid and settings before starting any
range. The lambda and smooth-block deviation must be finite and nonnegative,
the RMS ratio must be finite and positive, and a custom smooth scale must be
finite and nonnegative. Invalid values return `error.InvalidBlock`.
Allocation and CPU-count lookup errors also propagate. If spawning a worker
fails, the call joins workers already started and returns the spawn error.
Those workers may already have modified their ranges.

Two committed 256x256 fixtures per format pin the port to the reference: the
same source encoded at `OMP_NUM_THREADS=1` and at `OMP_NUM_THREADS=4`, both of
which the port reproduces byte for byte from the same base encode, for BC7 and
for BC1, BC3, BC4 and BC5. The source is built so the eight blocks after each
chunk boundary are near-copies of the eight before it, which is what makes a
threaded run differ from a sequential one; every fixture pair differs, so the
comparison can tell the two paths apart.
