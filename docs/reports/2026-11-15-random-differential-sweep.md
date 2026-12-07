---
kind: report
---

# Random-image differential sweep

**Kind:** `report`

## What was run

`tools/fuzz-compare.sh` was added and run against the SSE2 reference. It
generates deterministic images from a seeded generator — four 64x64 RGBA
images, seven odd sizes (5x3, 7x5, 13x9, 1x1, 3x10, 1x7, 7x1), and one 16x16
image whose sixteen blocks are curated extremes (opaque black and white,
single colours, a fully transparent block, a checker, grey and alpha ramps,
the mode 1 p-bit boundary, near-black and near-white) — and compares the block
payload for the shipped option surface:

| Area | Cases per image |
|---|---|
| bc7e | seven presets times two metrics, 14 |
| Scalar BC7 | default, reduced entropy, mode 6 only, uber 2, partitions 0, reduced entropy plus mode 6, and each reduced-entropy weight reverted on its own (`-zw`, `-zp`, `-zq`, `-zo`) |
| BC1 | levels 0, 5, 10, 18 and 19; NVIDIA, AMD and round4 approximations; both transparency flags, three-colour only, transparent-black only, and neither |
| BC3 | default, each endpoint order, the fast encoder, radius 9 |
| BC4 | default, green channel, mode 6, fast encoder, radius 0 |
| BC5 | default, blue and alpha, mode 8, radius 32 |
| Alpha mask | bc7e's preset 2 and BC3, each with a generated mask: a full-size one, and a smaller odd one that covers only the top-left area and is applied with `--flip-y` so the mask and picture move together |

Each image also gets two generated RGB masks — green carries the intended
alpha, red and blue differ so the wrong channel cannot match — for the
`--alpha-from` cases, which compare against the reference's `-a`.

RDO runs once, on the first image, for BC1, BC3, BC4, BC5, BC7 and the scalar
reduced-entropy path, each at lambda 1.0 with the reference's `-zt` so both
sides are one sequential pass. It runs again on the first odd-size image for
BC1, BC3, BC4, BC5 and BC7, where the padded block grid is the place a
divergence could hide.

## Result

No mismatch. The run reported `failures=0` over 623 comparisons at the default
four rounds (twelve images: 51 per image, six RDO cases on the first, and five
more on the first odd size), including the
extreme-block image and the single-row and single-column sizes. An earlier
manual sweep over six further random 64x64 images and the same option families
also matched, and odd dimensions matched for every format.

## Why it matters

The committed fixtures use one 128x64 image and one generated 16x16 image.
Two defects found earlier in this session were invisible on those images: the
BC4 mode flags needed a single-order fixture, and the reduced-entropy
filterbank override changed bytes only on a photographic image. A seeded
random sweep is a cheaper guard against that class than another curated
fixture, and it names the seed when it fails.

## Decoder sweep

`tools/compare-decode.sh` adds the same idea for the decoders: COUNT
deterministic random blocks per format, decoded by this port and by the
vendored rgbcx, compared byte for byte. BC1 and BC3 run through ideal,
ideal_round4, NVIDIA and AMD; BC4 and BC5 have one decode, and BC7 uses random
blocks whose first byte sets exactly one mode bit, decoded by upstream's
reference decoder. A run of 65,536 blocks per format (720,896 blocks across the
eleven comparisons, seed 999) matched with no difference, and the default
4,096-block run matched as well.

Random blocks matter here for a different reason than for the encoders: every
8- or 16-byte pattern is a valid BC1/BC3/BC4/BC5 block, including endpoint
orders and selector combinations an encoder rarely emits. BC7's contract is
that only a first byte with no mode bit set is invalid, and the sweep accepted
every one-hot-prefix block it generated, which is one more check of that rule.

## Limits

The generator is not an adversarial fuzzer: it does not explore block
structure, parameter combinations or container bytes. The images are byte
PNG without interlacing or 16-bit channels, and the sweep runs the CLI, so a
library-only entry point is covered only through its option surface. RDO is
sampled with one lambda on one image. The sweep is evidence of no mismatch in
its matrix, not a proof of exactness.
