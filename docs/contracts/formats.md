---
kind: contract
---

# Block format contract

**Kind:** `contract`

**Owns:** the byte layout of each block format this tree encodes and decodes,
the row order, and what counts as an invalid block.
**Not:** the API ([`library.md`](library.md)) or the algorithms
([`../architecture/architecture.md`](../architecture/architecture.md)).

Sources: Microsoft, *Texture Block Compression in Direct3D 11* (BC1-BC7), and
the Khronos Data Format Specification, sections S3TC, RGTC and BPTC. A
disagreement between this page and the code is a defect in one of them, not
automatically in the code: two audits found this page describing layouts the
implementation had right (BC3's half order, mode 5's missing index-selection
bit). The tests decide, and the page is updated in the same commit.

## Common

- A block covers 4x4 texels and is decoded independently.
- Texel order inside a block is row-major: index `y*4 + x`, `y` down.
- Blocks are stored in row-major order over the image's block grid.
- Multi-byte integers are little-endian, as D3D and Khronos store them. BC1's colour endpoints are 16-bit RGB565; BC4's are two bytes; BC7 packs endpoints into the mode's bit fields.

## BC1 (S3TC, 8 bytes)

```
0..1  colour0, RGB565
2..3  colour1, RGB565
4..7  16 selectors, 2 bits each, texel i in bits 2i and 2i+1
```

`colour0 > colour1` selects the four-colour mode: entry 0 is `colour0`, entry 1
`colour1`, and entries 2 and 3 are `(2*c0 + c1)/3` and `(c0 + 2*c1)/3`.
Otherwise the three-colour mode applies: entry 2 is `(c0 + c1)/2`,
entry 3 is transparent black, and selector 3 selects it.
`ideal` uses truncating division for both formulas. `ideal_round4` adds 1
before the four-colour division only (`(2*c0 + c1 + 1)/3`), which is what
AMD's Compressonator does; its three-colour entry stays `(c0 + c1)/2`.
NVIDIA interpolates red and blue from the raw 5-bit endpoints and green from
the scaled 8-bit values. AMD interpolates the scaled 8-bit endpoints. An
encoder names its decode in the API so tests compare like with like.

## BC3 (16 bytes)

Bytes 0..7 are BC4 alpha for the same texels; bytes 8..15 are BC1 colour. This
is the order D3D, Khronos and rgbcx use (`encode_bc4` writes the block's first
half), so a block here can be read by any of them. Alpha is endpoint `a0`, `a1`,
then 16 selectors of 3 bits each; `a0 > a1` gives eight interpolated values,
else six interpolated values plus 0 and 255.

The colour half is decoded through the ordinary BC1 table, exactly as rgbcx's
`unpack_bc3` does it: a block with `colour0 <= colour1` therefore takes the
punch-through path and selector 3 yields RGB 0,0,0. D3D hardware treats a BC3
colour block as always four-colour, so such a block is not one an encoder
should emit; the port matches the decoder it ports rather than the hardware.
`decodeBc3` returns that punch-through flag, as `unpack_bc3` does: true when
`colour0 <= colour1`.

## BC4 (8 bytes)

One channel. Endpoint `r0`, `r1`, then 16 selectors of 3 bits.
`r0 > r1`: eight values `((7-i)*r0 + i*r1)/7` (with the published rounding).
Else six values plus 0 and 255. The signed form, which the port does not
implement and rgbcx does not either, uses the same two rules with the two extra
values at -1 and +1 instead of 0 and 255; a block here is always BC4_UNORM.

## BC5 (16 bytes)

Two BC4 channels, red then green, 8 bytes each, both unsigned (BC5_UNORM).

## BC7 (16 bytes)

```
bits 0..    mode: unary, a 1 bit then zero bits; mode 0 is bit 0 set, mode 7
            is seven 0 bits then a 1 at bit 7. All-zero is invalid.
then        partition selection: 4, 6 or 0 bits
mode 4      rotation (2 bits), index selection (1 bit)
mode 5      rotation (2 bits)
then        endpoints: R0..Rk, G0..Gk, B0..Bk, [A0..Ak], each with the mode's
            precision, optionally followed by shared or per-endpoint p-bits
then        colour selectors, then alpha selectors for modes 4 and 5
```

Mode table, from the BPTC specification:

| Mode | Subsets | Partition bits | Colour bits | Alpha bits | Colour index bits | Alpha index bits | p-bits |
|---|---|---|---|---|---|---|---|
| 0 | 3 | 4 | 4 | 0 | 3 | 0 | per endpoint |
| 1 | 2 | 6 | 6 | 0 | 3 | 0 | shared |
| 2 | 3 | 6 | 5 | 0 | 2 | 0 | none |
| 3 | 2 | 6 | 7 | 0 | 2 | 0 | per endpoint |
| 4 | 1 | 0 | 5 | 6 | 2 | 3 | none |
| 5 | 1 | 0 | 7 | 8 | 2 | 2 | none |
| 6 | 1 | 0 | 7 | 7 | 4 | 4 | per endpoint |
| 7 | 2 | 6 | 5 | 5 | 2 | 2 | per endpoint |

Selector order and anchors: subset 0's first texel and each subsequent
subset's anchor texel store one fewer bit; the tables
`g_bc7_table_anchor_index_second_subset`, `..._third_subset_1` and
`..._third_subset_2` give the anchor index for each partition. Endpoints are
interpolated with the published weights
`[0,21,43,64]/64`, `[0,9,18,27,37,46,55,64]/64`,
`[0,4,9,13,17,21,26,30,34,38,43,47,51,55,60,64]/64`.

## Invalid blocks

A decoder must reject, not guess:

- BC7: a block with no mode bit set, which is a zero first byte. Every other
  pattern is a mode 0..7 block, and the partition field is always exactly as
  wide as the mode's partition count (4 bits for 16 partitions, 6 for 64), so a
  partition index cannot be out of range. The first byte's low bit is mode 0's
  bit, so a block whose *first byte* is zero is invalid even if a later byte has
  bits set.
- BC1/BC3/BC4/BC5: no invalid bit patterns; every 8- or 16-byte block decodes
  under one of the two endpoint rules.
- RDO callbacks get arbitrary rewritten blocks and must apply the same checks;
  a decoder that panics on invalid input is a defect.

## Alpha and colour spaces

Encoders take 8-bit values in the input's encoding. No implicit sRGB conversion
happens in a block encoder: the metric weights are applied to the stored
values, as upstream does. Mip generation is where the tool converts, and it
averages in linear light for sRGB images.
