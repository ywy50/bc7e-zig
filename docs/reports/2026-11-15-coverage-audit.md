---
kind: report
---

# Coverage audit: upstream's surface against this port

**Kind:** `report`

## Question

Does the port expose everything the pinned original ships, and where it does
not, is the reason recorded? This audit was run mechanically rather than from
memory: the flag list came from `test.cpp`'s `switch (pArg[1])`, the usage text
and the `-o`-style cases, and the library list from the public functions in
`bc7enc.h`, `rgbcx.h` and `ert.h` plus the ISPC entry points.

## Tool flags

| Upstream | This port | Notes |
|---|---|---|
| `-1 -3 -4 -5` | `--pixel-format` | |
| `-aFILE` | `--alpha-from FILE` | upstream attaches the name; ours is a separate argument, because a separated `-a` in the original makes the mask a second input image and can overwrite it |
| `-b -c` | `--bc1-3color`, `--bc1-transparent-black` | upstream's flags *disable* a pair that is on by default; ours enable a pair that is off, so `--pixel-format bc1 --bc1-3color --bc1-transparent-black` reproduces a bare upstream `-1`, checked byte for byte against the reference |
| `-n -m -r` | `--bc1-approx` | four decodes: ideal, ideal_round4, nvidia, amd |
| `-L` | `--bc1-level` | 0..19, 19 being the hidden exhaustive mode |
| `-X -Y` | `--bc4-channel`, `--bc5-channels` | |
| `-hl -h6 -h8 -hr` | `--bc45-hq`, `--bc45-modes`, `--bc45-radius` | |
| `-U -C` | `--bc7-encoder bc7e\|scalar` | |
| `-u` | `--preset`, `-u`, `--scalar-uber` | the scalar encoder's uber level comes from its own option; upstream derives it as `min(4, -u)`, and the identity holds byte for byte (`-C -u0` equals `--scalar-uber 0`, `-C -u6` equals `--scalar-uber 4`) |
| `-s` | `--perceptual`, `--linear` | |
| `-p` | `--scalar-max-partitions` | |
| `-e` | `--reduced-entropy` | |
| `-6` | `--scalar-mode6-only` | upstream's `m_bc7enc_mode6_only`: the scalar encoder tries mode 6 alone |
| `-zq -zw -zp -zo` | `--reduced-quant-mode6`, `--reduced-weight-modes`, `--reduced-low-freq-partitions`, `--reduced-pbit1-weighting` | |
| `-z# -zb -zc -zd -ze -zm -zn -zt -zu -zv` | `--rdo-lambda`, `--rdo-smooth-scale`, `--rdo-lookback`, `--rdo-debug`, `--rdo-two-matches off`, `--rdo-relative`, `--rdo-two-matches on`, `--rdo-sequential`, `--rdo-ultrasmooth`, `--rdo-max-smooth-stddev` | |
| `-y` | `--flip-y` | |
| `-G LIST` | `--sweep LIST` | writes the same `graph5.csv` shape |
| `-vFILE` | `--csv FILE` | appends `lambda,rate,psnr`; found by this audit |
| `-g` | none | no unpacked PNG and no measurement by default; both are opt-in |
| `-f` | none | the DX10 header is the only one written |
| `-o` | none | writing beside the source is the default |
| `-q` | none | there is no verbose output to quiet |
| `-apng_filename` | `--alpha-from` | the pinned `test.cpp` lists it in its usage but parses only `-a` |

## Library

| Upstream | This port |
|---|---|
| `bc7e_compress_block_init`, `bc7e_compress_blocks`, the seven `bc7e_compress_block_params_init_*` | `bc7e.init`, `compressBlock(s)`, `Params.init` and the seven presets |
| `bc7enc_compress_block_init`, `bc7enc_compress_block`, the three params initialisers | `bc7enc.init`, `compressBlock`, `Params.init/initLinear/initPerceptual`, plus `reducedEntropyParamsPolicy` for the `-e` weights |
| `rgbcx::init` | `rgbcx.init` |
| `encode_bc1(level, …, pForce_selectors)` | `encodeBc1`, `encodeBc1Force` |
| `encode_bc1(flags, orderings, …)` | `encodeBc1LowLevel` |
| `encode_bc1_solid_block` | `encodeBc1SolidBlock` |
| `encode_bc3(level)`, `encode_bc3(flags)`, `encode_bc3_hq` | `encodeBc3`, `encodeBc3WithFlags`, `encodeBc3`'s HQ parameters |
| `encode_bc4`, `encode_bc4_hq` | `encodeBc4Basic`, `encodeBc4Hq` |
| `encode_bc5`, `encode_bc5_hq` | `encodeBc5Basic`, `encodeBc5Hq` |
| `unpack_bc1`, `unpack_bc3`, `unpack_bc4`, `unpack_bc5` | `decode.decodeBc1/3/4/5` |
| `unpack_bc1_block_colors` | `decode.decodeBc1Colors`, added by this audit |
| `unpack_bc1`'s `set_alpha`, `unpack_bc4`'s single channel, `unpack_bc5`'s `chan0`/`chan1` | `decode.decodeBc1Into`, `decodeBc4Into`, `decodeBc5Channels`, added by this audit |
| `unpack_bc3`'s returned punch-through flag | `decodeBc3`'s return value, added by this audit; it returned `void` before |
| `ert::reduce_entropy`, `compute_block_mse_scales` | `ert.reduceEntropy`, `computeBlockMseScales`, plus `applyLevel` for upstream's `postprocess_rdo` orchestration |
| `rdo_bc_encoder`'s class and its `get_*` accessors | not reproduced as a class: `ert.applyLevel` is the function, and the tool owns the pipeline. A C++ caller porting line by line would not find the same objects |

## Findings this audit produced

- **`-vFILE` was missing.** It is handled in `test.cpp`'s parser but absent from
  the usage text, which is how earlier passes missed it. Ported as `--csv`.
- **`unpack_bc1_block_colors` was missing.** Ported as `decodeBc1Colors`; a test
  checks it against the texel decode for every fixture block and both palette
  modes.
- **`unpack_bc3`'s flag was dropped.** The port's `decodeBc3` returned `void`,
  so a caller could not see that a block's colour half took the punch-through
  path. It now returns the flag, as upstream does.
- **The parameterised decode forms were missing.** `unpack_bc1`'s `set_alpha`,
  `unpack_bc4`'s single-channel write and `unpack_bc5`'s `chan0`/`chan1` all let
  a caller composite into an existing buffer; the port's decoders always wrote
  a whole RGBA texel. Ported as `decodeBc1Into`, `decodeBc4Into` and
  `decodeBc5Channels`, with tests that check each leaves the channels it was not
  asked to write.
- **The rate's denominator was wrong.** Upstream divides by the block-padded
  texel count; the port divided by the picture's own count, so a picture with
  partial edge blocks reported a different rate for the same payload. Both
  `--report` and `--csv` now divide by the padded count, and the per-run row's
  PSNR matches the original's to six decimals.

## Not shipped upstream, so not gaps

- **SSIM**: `test.cpp` sets `#define COMPUTE_SSIM (0)`, so the released tool
  never computes one. A reference build with the macro on would reopen it.
- **Signed BC4/BC5**: rgbcx neither encodes nor decodes them.
- **BC6H**: the original has no encoder for it.
- **AVX2 lane-exact bytes and hand-written SIMD**: excluded by decision 0003's
  exactness target.

## Limits

The audit compares surfaces, not behaviour: that each mapped entry produces the
reference's bytes is the job of the harnesses and the committed fixtures, and
this page does not re-run them. `tools/compare.sh`, `compare-bc45.sh`,
`compare-scalar.sh`, `compare-rdo.sh`, `compare-decode.sh`, `compare-png.sh`,
`compare-containers.sh` and `fuzz-compare.sh` are the evidence for behaviour and
are listed with their counts in [`../cookbook/testing.md`](../cookbook/testing.md).
