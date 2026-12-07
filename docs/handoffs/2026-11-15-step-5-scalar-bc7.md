---
kind: handoff
---

# 2026-11-15: step 5, the scalar BC7 compressor

**Kind:** `handoff`

## State

`src/bc7enc.zig` is the whole of `bc7enc.cpp`: the `bc7enc_compress_block_params`
struct, the default/linear/perceptual initialisers, the derived tables, and
`compressBlock`, which emits modes 1, 5, 6 and 7 with every upstream path.

The port keeps the upstream integer widths (including the wrapping `uint32_t`
products in the error estimates), the signed shifts, the `(int)` truncations,
and the f32 operation order in the least-squares and PCA code. The published
BC7 tables come from `src/bc7e/tables.zig`; the tables bc7enc derives from them
(the mode 1 and mode 7 single-colour endpoint tables, the endpoint midpoints,
the reduced mode 6 quantiser) are built once by `init()`, which is
mutex-guarded and idempotent.

`reducedEntropyParams(metric, has_alpha)` starts from the metric default and
applies exactly what `rdo_bc_encoder::init_encoder_params` does when
`m_bc7enc_reduce_entropy` is set: filterbank off; mode 5 weight 0.7 and mode 6
weight 0.6 with alpha, mode 6 weight 0.4 without; low-frequency partition
weight 0.9999; mode 6 endpoint quantisation on; p-bit 1 weight 1.3.

The tool learns both encoders. `--bc7-encoder bc7e|scalar` selects one
(default `bc7e`), and the scalar encoder shares the block extraction, mip
chain, DDS/KTX2 writers and the `--threads` worker split with bc7e. The scalar
knobs are `--scalar-uber 0..4`, `--scalar-max-partitions 0..64` and
`--scalar-filterbank on|off`; the uber default is 4, the upstream tool's
default quality. `--reduced-entropy` requires `--bc7-encoder scalar` and is
rejected otherwise; its weights use the image-level alpha flag (any texel with
alpha < 255), computed once for the whole texture as upstream does.

*Corrected later:* upstream does not do that — its `m_has_alpha` member is
never assigned, so the encoder always takes the opaque branch. The tool now
passes `false` to match it, and `--scalar-filterbank` no longer overrides
reduced entropy's filterbank-off. See
[the wiring report](../reports/2026-11-15-reduced-entropy-wiring.md).

## Evidence

`tools/make-bc7enc-fixtures.sh` compiles `tools/bc7enc-encode-probe.cpp`
against the vendored `bc7enc.cpp` and writes 40 block files under
`src/bc7enc/fixtures/`: 38 from the committed 128x64 RGBA image and 2 from a
generated 16x16 bright image. Every file is regenerated identically on a
second run. The 128x64 configurations are:

- default linear and default perceptual weights;
- `max_partitions` 0 and 64;
- `uber_level` 0..4 with linear weights and with perceptual weights;
- mode masks 1, 1+6, 6, 5, 7, 5+7, 6+7 and 5+6+7;
- mode 1 alone at uber levels 1, 2 and 4, mode 5 alone at uber level 1, and
  mode 7 alone at uber levels 1, 2 and 4, so the uber paths run for the modes
  the default mask does not select on this image;
- the reduced-entropy set for an opaque image, an image with alpha, and the
  perceptual metric with alpha, all at uber level 4 (the tool default);
- `force_alpha`, `force_selectors`, `bias_mode1_pbits`,
  `quant_mode6_endpoints`, `try_least_squares = false`, and the filterbank off.

The probe transforms the source image where a configuration needs it: `opaque`
forces alpha to 255 so the mode-1-only masks can run over every block, and
`alpha` clamps alpha to 254 so the mode-5/7-only masks can. The Zig test
applies the same transform. The three reduced-entropy configurations set uber
level 4 in both the probe and the test; the level is part of the configuration,
so a change to it has to move both together.

The test encodes all 512 blocks of each 128x64 configuration and compares
every block byte for byte: 38 configurations, 19,456 blocks, 311,296 block
bytes. A further pair exercises the mode 1 p-bit bias on a generated 16x16
near-white image, where the 253/255 bias threshold is crossed: 2
configurations, 32 blocks, 512 bytes. All 19,488 blocks are identical to
upstream. Because the encoders are identical, the mode histograms implied by
the fixtures are also upstream's; for this image mode 6 wins every block
unless a mask forbids it, which is why the mode-6-only, `max_partitions = 0`
and 5+6+7 fixtures are the same bytes.

The CLI path was checked on `src/png/fixtures/rgba8_5x4.png`:

```bash
bc7enc --bc7-encoder scalar src/png/fixtures/rgba8_5x4.png -o scalar.dds
bc7enc --bc7-encoder scalar --reduced-entropy src/png/fixtures/rgba8_5x4.png -o reduced.dds
bc7enc --bc7-encoder scalar --format ktx2 src/png/fixtures/rgba8_5x4.png -o scalar.ktx2
bc7enc --bc7-encoder scalar --reduced-entropy --srgb --mips --format ktx2 src/png/fixtures/rgba8_5x4.png -o reduced_srgb.ktx2
```

`file` reports `BC7_UNORM` for both DDS files and `BC7_UNORM_SRGB` for the
sRGB one, and `BC7_UNORM_BLOCK` / `BC7_SRGB_BLOCK` for the KTX2 files.
KTX-Software 4.4.2 `ktx validate` accepts both KTX2 files, including the
three-level sRGB chain. Encoding the 128x64 PNG through the tool with the scalar default (uber 4)
produces the same block bytes as the committed `mixed_128x64_uber4.bc7`
fixture, and `--reduced-entropy` matches `mixed_128x64_reduced-alpha.bc7`.
The `linear` fixture is the same parameters at uber 0, so it matches only with
`--scalar-uber 0`. This confirms that the PNG and the raw RGBA fixture are the
same image and that the CLI and library paths agree.

## Quality

`tools/measure-reduced-entropy.sh` encodes the 128x64 image twice with the
tool (default scalar parameters, then `--reduced-entropy`), keeps the DDS
block payload, compresses both with Python's `zlib` at level 9 (`uv run
--no-project python`), and reports PSNR from `tools/psnr.zig --format bc7`.
Both runs use the tool's scalar default, uber level 4. The image has alpha
regions, so the reduced set used the alpha weights.

| Encoding | zlib-9 bytes | RGB PSNR | Alpha PSNR | RGBA PSNR |
|---|---|---|---|---|
| scalar, default | 874 | 51.379 dB | 56.963 dB | 52.245 dB |
| scalar, reduced entropy | 845 | 48.924 dB | 56.773 dB | 49.942 dB |

The reduced-entropy blocks are 29 bytes smaller, a 3.32% saving, at a cost of
2.46 dB RGB PSNR (2.30 dB RGBA). Alpha PSNR moves by 0.19 dB: the alpha
weights make the mode choice cheaper for colour and the quantiser keeps alpha
smooth. These are the vendored encoder's numbers, since the block bytes are
identical.

*Corrected later:* those rows used the alpha weights. The tool now always
passes the opaque branch (`has_alpha` false), and the cost of that run on
this image is the one [the README](../../README.md) quotes: 1.83% smaller
under zlib level 9, at 3.26 dB RGB PSNR.

## Open

- No fixture covers mode 4, which upstream's scalar compressor never emits;
  only modes 1, 5, 6 and 7 exist here.
- The scalar encoder is not part of `tools/compare.sh`, which compares bc7e
  presets against the reference tool; the committed fixtures are the
  comparison instead.
- No benchmark of scalar versus bc7e speed or quality is recorded. bc7e is
  still the default encoder.

## Next

Step 6, RDO for every format: ERT and the per-format orchestration, with the
lambda/lookback parameters, and reduced entropy on top of it.
