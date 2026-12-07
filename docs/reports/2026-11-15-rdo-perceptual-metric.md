---
kind: report
---

# RDO kept the perceptual metric, which upstream clears

**Kind:** `report`

## Finding

`--perceptual --rdo-lambda X` encoded a perceptual base and then ran the RDO
pass over it. Upstream does not: `rdo_bc_encoder::init_encoder_params` clears
`m_params.m_perceptual` and rebuilds the linear weights when the format is
BC7 and the lambda is above zero, before either encoder's parameters are
built. Its comment gives the reason: the pass scores linear RGB and does not
support the perceptual metric.

The upstream tool therefore ignores `-s` whenever `-z` is also given. The
port's RDO bytes did not match the reference for that combination — the only
option pair in the RDO comparison that disagreed.

## Reproduction

Against the reference build over the committed 128x64 image:

```bash
zig-out/reference/bc7enc -g -s -z1.0 src/bc7e/fixtures/mixed_128x64.png ref-perceptual.dds
zig-out/reference/bc7enc -g -z1.0 src/bc7e/fixtures/mixed_128x64.png ref-linear.dds
cmp ref-perceptual.dds ref-linear.dds
```

The two reference files are identical. Before the fix, the port's
`--perceptual --rdo-lambda 1.0` and `--linear --rdo-lambda 1.0` outputs
differed.

## Fix

`tool.run` selects the base-encode metric once: it is the requested metric
unless the format is BC7 and the lambda is above zero, in which case it is
linear. Both the preset choice and the scalar encoder's initialiser use that
value, so `bc7e`, the scalar encoder and reduced entropy all follow upstream.

The option list now says RDO forces linear. `--perceptual` without RDO still
selects the perceptual weights, which a command-line check asserts by
requiring that encode to differ from the linear default.

## Evidence

`tools/compare-rdo.sh` gained a BC7 `-s` case and passes for both images it
runs, which means the port's payload equals the reference's under `-s -z1.0`.
`tools/cli-checks.sh` asserts the two lambda runs are byte-identical and that
a non-RDO perceptual encode is not.

## Limit

The comparison covers lambda 1.0 on two images. Upstream's condition is the
lambda being above zero, not a threshold, and the port copies that condition
literally; no other lambda was measured.
