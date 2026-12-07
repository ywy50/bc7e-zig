---
kind: report
---

# A crafted container could trap `psnr`'s level walk

**Kind:** `report`

## Finding

`dds.parseHeader` and `ktx2.parseHeader` checked that a header's dimensions were
nonzero, but not that they fit the block-grid bound the writer and
`dds.levelSize` use. That was harmless while `psnr` measured level 0 only: the
payload size came from the caller's W and H, which are capped at 65536.

`psnr --level N` changed that. The DDS paths walk levels by multiplying the
header's dimensions into a block size, so a header declaring `0xFFFFFFFF` for
width and height with more than one level made the walk compute
`((2^32/4))^2 * 16`, which overflows `usize` — a trap in Debug and
`ReleaseSafe`, wrapped offsets in `ReleaseFast`. The legacy fourCC reader had
the same shape with no validation at all.

## Reproduction

The library mutation tests patch a valid header's width to `(1<<24)+1`; the
`psnr` test builds a valid four-level DX10 chain, patches width and height to
`0xFFFFFFFF`, and asks for level 1. Before the fix the walk overflowed instead
of returning an error. A legacy header with the same dimensions and
`mipMapCount` 2 reproduced it on the fourCC path.

## Fix

- `dds.parseHeader` and `ktx2.parseHeader` reject dimensions above
  `dds.max_dimension` (2^24) with `BadDimensions`, the same bound `validateChain`
  already applied to the writer.
- `psnr`'s legacy fourCC reader applies the same bound, since it parses that
  header itself.
- Tests: one mutation for each library parser, one crafted DX10 chain and one
  crafted legacy header in `psnr`, and a 512-round mutation sweep over valid
  DDS and KTX2 chains that calls every level.

## Why the bound is safe

2^24 per axis is far above Direct3D's 16384 maximum texture dimension, and a
level's payload at the bound is 2^48 bytes — the existing bounds checks refuse
a file that actually carries it. The check is on what a header may claim, so a
real texture is unaffected.

## Limits

The sweep mutates a fixed chain with four byte flips per round; it is not an
exhaustive search over header fields. The crafted cases cover the two fields
the walk multiplies.
