---
kind: guard
---

# Changing a decoder

**Kind:** `guard`

The files: `src/decode.zig` (the reference decoder, ported from
`bc7decomp_ref.cpp`, plus BC1-BC5) and `src/decode_fast.zig` (the second BC7
decoder, from `bc7decomp.cpp`). Read this before changing what a block decodes
to, or which blocks are rejected.

## Rules, and where each is written

| Rule | Owner |
|---|---|
| Every decoder fills 16 RGBA8 texels, row-major inside the block | [`../contracts/formats.md`](../contracts/formats.md), Common |
| Only a BC7 block whose first byte has no mode bit set is invalid; every other 16-byte pattern must decode | [`../contracts/library.md`](../contracts/library.md), Decoder |
| BC1 has four decodes — ideal, ideal_round4, NVIDIA, AMD — and an encoder names the one it is compared with | [`../contracts/formats.md`](../contracts/formats.md), BC1 |
| BC3 is BC4 alpha in bytes 0..7 then BC1 colour in 8..15; the colour half uses the ordinary BC1 table, so `colour0 <= colour1` takes the punch-through path, and a decoder that reads the halves the other way round decodes alpha endpoints as RGB565 | [`../contracts/formats.md`](../contracts/formats.md), BC3 |
| BC4 and BC5 decode the unsigned form only, because rgbcx encodes only that | [`../contracts/formats.md`](../contracts/formats.md), BC4 |
| The two BC7 decoders must agree with each other and with both upstream decoders on arbitrary blocks, not only encoder output | `arbitrary bytes decode or are rejected, never trap` in `src/decode.zig` compares them texel for texel over its 4,096 random blocks and asserts all eight modes; the committed fixtures pin 1,024 generated blocks against upstream itself |
| A decoder never allocates, never reads outside its block, and never traps on any 8- or 16-byte input | `arbitrary bytes decode or are rejected, never trap` in `src/decode.zig`, and the PNG mutation sweep in [`../cookbook/testing.md`](../cookbook/testing.md) |
| BC1/BC3/BC4/BC5 decode output matches rgbcx on random blocks, through all four BC1 approximations, and BC7 matches the reference decoder on random mode-prefixed blocks | [`../../tools/compare-decode.sh`](../../tools/compare-decode.sh) |

## Reading the block, not the mode

A legal BC7 block can set bits the encoder never would: the mode prefix decides
how the rest is read, and every remaining bit is payload. A decoder that
validates more than the prefix will reject blocks a GPU decodes, so the
differential fixtures deliberately include arbitrary partitions, rotations,
index selections and endpoint extremes rather than encoder output.

## Before you say done

```bash
zig build test
tools/compare-decode.sh
```

The suite decodes every committed encoder fixture, compares both BC7 decoders
with both upstream decoders on 1,024 generated blocks, and checks the BC1-BC5
fixtures from `tools/make-decode-fixtures.sh`. The comparison script decodes
random BC1-BC5 blocks with both implementations, through every BC1
approximation, so a table or selector change that the fixtures miss still
shows. A decoder change that alters any comparison fails here; a legitimate
change means regenerating the fixture with the upstream decoder and saying why,
never editing the expected bytes by hand.
