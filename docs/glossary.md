---
kind: glossary
---

# Glossary

**Kind:** `glossary`

| Term | Meaning here |
|---|---|
| **BC1** | 4x4 block, 8 bytes: two RGB565 endpoints and 2-bit selectors per texel. |
| **BC3** | BC4 alpha (two 8-bit endpoints, 3-bit selectors) then BC1 colour; 16 bytes. |
| **BC4** | One unsigned channel, 8 bytes: two 8-bit endpoints and 3-bit selectors. The larger endpoint selects eight interpolated values; otherwise six, plus 0 and 255. The signed form is not implemented. |
| **BC5** | Two BC4 channels (red, green); 16 bytes. |
| **BC6H** | HDR 4x4 block format. Not ported. |
| **BC7** | 4x4 block, 16 bytes, eight modes, one, two or three subsets, optional p-bits, optional alpha, optional rotation. |
| **mode** | One of the eight BC7 block layouts. Selects partition count, endpoint precision, index width and whether alpha is separate. |
| **subset** | A group of texels in a block that share an endpoint pair. Mode 1 has 2, mode 0 has 3, mode 6 has 1. |
| **partition** | An assignment of the 16 texels to subsets. Mode 0 chooses one of 16 three-subset partitions; modes 1, 2, 3 and 7 choose one of 64. Modes 4, 5 and 6 have one subset and no partition index. |
| **anchor** | The texel whose selector has one fewer bit because its high bit is zero by construction. |
| **endpoint** | One end of a subset's colour (or alpha) line. Quantised to the mode's precision; endpoints are interpolated to the 8-bit texel values. |
| **p-bit** | One extra low bit on an endpoint. Mode 1 shares one bit across the endpoint pair; modes 0, 3, 6 and 7 store one per endpoint. Modes 2, 4 and 5 have none. |
| **selector / index** | Per-texel interpolation weight. 2, 3 or 4 bits, or 2 or 3 for alpha in modes 4-5. |
| **rotation** | A mode 4/5 option that rotates RGBA channels before encoding, to make the alpha channel the one with the least error. |
| **subset 0 / 1 / 2** | The subset indices a partition writes. Subset 0's first texel, and each later subset's anchor, stores one fewer selector bit. |
| **partition filterbank** | Mode 1/7 shortcut: skip lesser-used partitions unless a key partition predicts them. Reduced entropy turns it off. |
| **uber level** | How far selector search continues after the first fit. Above 0, the encoders try one-step selector nudges, and the scalar encoder's mode 5 alpha fit takes one more pass. From 2, both scan a selector window of half-width 1, and from 4 that half-width is 2. Partition counts and `refinement_passes` are separate fields. |
| **perceptual metric** | Weighted colour error (128, 64, 16, 256 for RGBA in bc7e), rather than unweighted. |
| **linear metric** | Unweighted RGBA error, equal weights. |
| **reduced entropy** | bc7enc's parameter bias (`-e`) toward blocks that deflate or zstd better, at a small quality cost and no slowdown. |
| **RDO** | Rate-distortion optimisation: choose among valid encodings to reduce compressed size at a bounded quality cost. |
| **filesystem identity** | Whether two open paths are one file. Matching non-zero device and inode are enough. An inode of 0 (FAT and exFAT report 0 for every file) is not an identity, so the tool compares the resolved paths, ignoring case on Windows, before it truncates anything. |
| **unpacked PNG** | The optional `--unpack FILE` output: one mip level's blocks decoded to 8-bit RGBA. The top level, unless `--unpack-level` names another. |
| **ERT** | Entropy reduction transform: the pass in `ert.cpp` that rewrites blocks to create longer LZ matches. |
| **lookback window** | How many bytes back ERT may search for a match when rewriting a block. |
| **ultrasmooth** | ERT's per-block error-scale adjustment for smooth blocks, so they are not degraded for a small size win. |
| **lambda** | RDO's rate/distortion exchange rate. Higher means smaller, lower quality. |
| **quality level** | rgbcx's BC1 effort, 0..18 plus 19 for the exhaustive search. BC3's colour half uses the same level. BC4 and BC5 use the endpoint-search radius and mode flags instead. |
| **endpoint order (BC4)** | Which of the two 8-bit endpoints is larger. `endpoint0 > endpoint1` selects the 8-value interpolation, otherwise the 6-value one plus the 0/255 endpoints. |
| **BC1 decode variant** | The four BC1 unpackings: ideal (truncating 1/3 and 2/3), ideal_round4 (+1 before that division, four-colour entries only), NVIDIA (raw 5-bit red and blue, scaled 8-bit green) and AMD (scaled 8-bit endpoints). |
| **preset** | One of bc7e's seven named parameter sets: ultrafast, veryfast, fast, basic, slow, veryslow, slowest. |
| **KTX2** | Khronos container: header plus levels, each level a set of layers/faces with byte offsets and sizes. |
| **DDS** | Microsoft container: header, pixel format, then mip levels in order. |
| **cif** | ISPC's coherent `if`: a branch that asserts its varying condition is the same in every active lane. |
| **lane coherence** | Whether every SIMD lane in a gang takes the same side of a condition. `cif` requires it; the BC7 encoder's block-level `cif`s do not always have it. |
| **programCount** | The SIMD gang width: 4 for SSE2, 8 for AVX/AVX2. |
| **exactness oracle** | The build a port's bytes are required to equal: here, the scalar/SSE2 reference without fast-math. |
