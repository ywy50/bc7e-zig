---
kind: report
---

# Two reduced-entropy wiring defects in the tool

**Kind:** `report`

## Findings

Both are in the scalar encoder's reduced-entropy path (`--reduced-entropy`,
upstream's `-e`), not in the library's parameter set.

1. **The tool passed a live has-alpha flag where upstream always passes
   false.** `rdo_bc_encoder::init_source_image` computes a local `has_alpha`
   over the padded blocks and never stores it; the `m_has_alpha` member is
   only assigned in the constructor and `clear()`, so it stays false. Its
   reduced-entropy block therefore always takes the opaque branch (mode 6
   error weight 0.4) even for an image with alpha, and its status output says
   "Source image is opaque." for such an image. The port computed the flag
   from the pixels, so `--reduced-entropy` on an image with alpha used the
   alpha weights and produced bytes upstream never would.

2. **`--scalar-filterbank` overrode reduced entropy's filterbank-off.** The
   option defaulted to on and was applied unconditionally after
   `reducedEntropyParams`, which sets the filterbank off. On the committed
   128x64 image the two settings happen to produce the same blocks, so the
   fixtures and the first comparison did not see it; on a photographic
   ImageMagick rose image, three of 216 blocks differed.

## Reproduction

Over the committed 128x64 image, the port's `--reduced-entropy` output did not
match `bc7enc -C -e` before either fix. The second defect needs an image whose
mode 1 partitions differ between the two filterbank settings: the rose image
at 70x46 shows it, three blocks of 216, with the port choosing different mode 1
partitions and endpoints.

The library was not at fault: `reducedEntropyParams(.linear, false)` with the
tool's uber level reproduced the reference bytes on the extracted blocks. The
port's own output was reproduced by flipping only
`mode17_partition_estimation_filterbank` to true.

## Fix

- The tool passes `false` as `has_alpha`, with a comment naming the upstream
  dead field. The library keeps the parameter.
- `--scalar-filterbank` records that it was given; only then does it override
  the parameter set. Reduced entropy's off stands otherwise.
- The parameter construction moved into `scalarEncoderParams` so a unit test
  can pin both rules without spawning the binary.

## Evidence

`tools/compare-scalar.sh` compares five CLI configurations with the reference
payload over the committed image: default, reduced entropy, mode 6 only, uber
2 and partitions 0. `tools/compare-rdo.sh` gained a reduced-entropy case under
RDO, which exercises the same wiring on both its images. Both scripts pass;
the reduced-entropy comparison fails if either fix is reverted on the image
that distinguishes the filterbank setting.

## Limit

The has-alpha defect is visible on any image with alpha, so the committed
image covers it. The filterbank defect is not: the committed image produces
the same blocks either way, and the scripted comparison uses it. The rose case
was measured while investigating and is not a committed fixture, so a
regression in the filterbank override alone would only be caught by the unit
test in `src/tool.zig`.
