---
kind: tuning
---

# Tuning the encoders

**Kind:** `tuning`

Which knob to turn for what, with the shipped value, the direction and the file.
The values and their reasons are pinned in the option list (`bc7enc --help` and
[`../../README.md`](../../README.md)) and the defaults in
[`../contracts/library.md`](../contracts/library.md); this page only maps goals to
knobs.

## At a glance

| Knob | Shipped | Does | Turn it to | Lives in |
|---|---|---|---|---|
| `--preset` | `slowest` | bc7e effort: modes tried, partition scans, refinement | down for speed, at some quality | `src/bc7e.zig` presets |
| `--perceptual` | linear | scores in YCbCr instead of RGB | on for photographic content judged by eye; RDO forces linear | `bc7e.Metric`, `Params.perceptual` in `src/bc7e.zig`; `--linear` is the opposite flag |
| `--scalar-uber` | 4 | scalar BC7 selector-window and least-squares effort | down for speed. Upstream derives this from `-u` as `min(4, -u)`, so `-C -u0` is `--bc7-encoder scalar --scalar-uber 0` here; the two controls are separate because `--preset` drives bc7e | `bc7enc.Params.uber_level` |
| `--scalar-max-partitions` | 64 | mode 1 partition scan | down, or 0 to disable mode 1 | `bc7enc.Params.max_partitions` |
| `--scalar-mode6-only` | off | restricts the scalar encoder to mode 6 | on to reproduce upstream's `-6` | `bc7enc.Params.mode_mask` |
| `--reduced-entropy` | off | biases the scalar encoder for deflate/zstd size | on for smaller files: 1.83% under zlib level 9 for 3.26 dB RGB PSNR on the 128x64 fixture (`tools/measure-reduced-entropy.sh`) | `bc7enc.reducedEntropyParams` |
| `--reduced-weight-modes`, `--reduced-low-freq-partitions`, `--reduced-quant-mode6`, `--reduced-pbit1-weighting` | on | each weight of the reduced-entropy set, one at a time | `off` to reproduce upstream's `-zw`, `-zp`, `-zq`, `-zo` | `bc7enc.ReducedEntropyPolicy` |
| `--scalar-filterbank` | on (off under `-e`) | mode 1/7 partition filterbank | an explicit `on` or `off` overrides reduced entropy's off | `bc7enc.Params.mode17_partition_estimation_filterbank` |
| `--alpha-from` | off | pastes a mask's green channel into the source's alpha before the flip and the mips | on to give an opaque source an alpha mask; BC3 and BC7 use it, BC1 only with `--bc1-3color` or `--bc1-transparent-black`, and BC4/BC5 only when a chosen source channel is alpha (3) — the tool warns when the format cannot carry it and the mask cannot change the bytes | `image.applyAlphaFrom` |
| `--bc7-encoder` | `bc7e` | which BC7 encoder | `scalar` only to reproduce `bc7enc.cpp` | `src/tool.zig` |
| `--bc1-level` | 18 | rgbcx BC1/BC3 effort, 0..19 | down for speed; 19 is exhaustive | `rgbcx.encodeBc1` |
| `--bc1-3color` | off | permits three-colour BC1 blocks | on with alpha, declares BC1_RGBA | `rgbcx.encodeBc1` |
| `--bc1-transparent-black` | off | uses transparent black for dark texels | on with `--bc1-3color` | `rgbcx.encodeBc1` |
| `--bc1-approx` | `ideal` | decode used for tables and RDO scoring | the target GPU's decode | `rgbcx.init`, `ert.Bc1Settings` |
| `--bc4-channel`, `--bc5-channels` | 0, `0,1` | which source channels BC4/BC5 read | the channels the texture stores — but not with `--rdo-lambda`: the pass scores BC4 on red and BC5 on red and green whatever the block stores (upstream's split), so a channel it does not score loses quality and the tool warns. On the committed fixture `--bc4-channel 2` alone stores blue exactly and measures 15.6 dB against that channel at lambda 1 | `src/tool.zig` |
| `--bc45-hq` | on | BC3 alpha, BC4, BC5 endpoint search vs the fast one-order encoder | `off` for a much faster, coarser encode (upstream `-hl`) | `rgbcx.encodeBc3Basic`, `encodeBc4Basic`, `encodeBc5Basic` |
| `--bc45-modes` | `all` | BC4 order search: both endpoint orders, or one | `6` or `8` to halve the search (upstream `-h6`/`-h8`) | `rgbcx.BC4_USE_MODE*` |
| `--bc45-radius` | 5 | BC4 endpoint search radius, 0..32 | up for quality, down for speed (upstream `-hr#`) | `rgbcx.encodeBc4Hq` |
| `--rdo-lambda` | 0 (off) | ERT's rate/distortion trade, 0..500 | 0.5..2 for a deflate/zstd win | `ert.Settings.lambda` |
| `--rdo-lookback` | 128 | bytes ERT searches for a match, 8..131072 | up for more matches, slower | `ert.Settings` |
| `--rdo-smooth-scale` | per format | smooth-block error ceiling, 1..500 | up keeps smooth blocks cleaner | `ert.Settings` |
| `--rdo-max-smooth-stddev` | 18 | std dev below which a block is smooth, 0.000125..256 | down treats fewer blocks as smooth | `ert.Settings` |
| `--rdo-rms-ratio` | 10 | allowed RMS increase per block, above 0 | down for stricter quality | `ert.Settings` |
| `--rdo-two-matches` | on | tries a second match per block | off for speed | `ert.Settings` |
| `--rdo-relative` | off | allows matches at a relative offset | on for a little more rate | `ert.Settings` |
| `--rdo-skip-zero` | off | leaves zero-MSE blocks alone | on to protect flat blocks | `ert.Settings` |
| `--rdo-ultrasmooth` | on | passes the ultrasmooth MSE scales | off if smooth blocks smear | `ert.Settings` |
| `--threads` | 0 (one per CPU) | BC7 and BC1-BC5 worker count, and the RDO chunk count | 1 for reproducible timing | `src/tool.zig`, `src/bc7e.zig`; capped at four times the CPU count and at the block count, while the RDO pass caps at 128, upstream's own cap, because its chunk count decides the bytes |
| `--mips` | off | full chain to 1x1 | on for sampled textures | `src/image.zig` |
| `--srgb` | off | linear-light mips and an `_SRGB` declaration for formats with that variant | on for colour textures | `src/image.zig`, container writers |
| `--flip-y` | off | reverses source rows | on for bottom-up sources | `src/image.zig` |
| `--alpha-from FILE` | the source's own alpha | pastes FILE's green channel into the source's alpha, top-left over the shared area | a separate mask, or to reproduce upstream's `-a` | `image.applyAlphaFrom` |

The numeric ranges are the ones upstream's command-line tool clamps to. This
tool rejects a value outside them with exit 2 rather than silently clamping, so
a run always uses the value that was asked for; the library entry points keep
their wider acceptance for callers that want it.

## Smaller files at some quality

`--rdo-lambda 0.5` to `2` is the largest lever. On photographic content every
format gets smaller under both zlib and zstd at lambda 1.0; the synthetic test
image grows for the formats it already compresses well, which the measurements
in [`../handoffs/2026-11-15-step-6-rdo.md`](../handoffs/2026-11-15-step-6-rdo.md)
show and explain, so measure on the content you ship.
`--reduced-entropy` (scalar BC7 only) is the other: 1.83% smaller under zlib
level 9, at a cost of 3.26 dB RGB PSNR, on the 128x64 fixture.
`tools/measure-reduced-entropy.sh` prints both figures. The tool always uses
the opaque weight pair, because upstream never stores `m_has_alpha`.
Combine them only after measuring: both bias the same error terms. Its four
weights can be turned off one at a time with `--reduced-weight-modes`,
`--reduced-low-freq-partitions`, `--reduced-quant-mode6` and
`--reduced-pbit1-weighting`, which reproduce upstream's `-zw`, `-zp`, `-zq` and
`-zo`; the defaults are upstream's `-e`, so leave them on unless you are
matching a specific upstream run.

## Higher quality

BC7: raise the preset before anything else, and use `bc7e` rather than the
scalar encoder. BC1/BC3: `--bc1-level` up to 18 (19 is exhaustive and slow).
BC4/BC5: the tool already runs the HQ encoder at radius 5 with both modes.

## Speed

BC7: lower the preset; `ultrafast` is mode 6 only. BC1: lower `--bc1-level`.
RDO: turn `--rdo-two-matches off`, or keep the pass off. `--threads` sets the
worker count for BC7, BC1-BC5 and the RDO pass; the RDO split changes the bytes
it produces, as upstream's does, so a byte comparison pins the thread count on
both sides and `--rdo-sequential` is upstream's `-zt`
([`../contracts/library.md`](../contracts/library.md), ERT).

## Matching a target

A GPU's BC1 decode: `--bc1-approx` with that vendor's name, which changes the
encoder's tables and RDO's scoring together
([`../handoffs/2026-11-15-tool-parity-and-docs.md`](../handoffs/2026-11-15-tool-parity-and-docs.md)).
A bottom-up source: `--flip-y`. A container expectation: a `.ktx2` name in
any case, or `--format ktx2`, for KTX2, otherwise DDS with a DX10 header
([`../contracts/containers.md`](../contracts/containers.md)).
