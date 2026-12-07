---
kind: roadmap
---

# The port, in six steps

**Kind:** `roadmap`

## End state

A Zig library and CLI that reproduce `bc7enc_rdo`: BC7 through bc7e (all eight
modes, alpha, every preset, both metrics, threads), decoders for BC1-BC7, a
tool that reads a picture and writes a container, BC1/BC3/BC4/BC5 through
rgbcx, the scalar BC7 encoder with reduced entropy, and RDO for every format.
Every encoder is tested and measured against the vendored upstream before the
next step starts.

## Stages

1. **BC7 through bc7e.** RGBA8 texels in, 16-byte blocks out, all eight modes,
   both metrics, all seven presets, block-parallel. **Ends when:** for every
   preset and metric, an encoded fixture is byte-identical to the scalar/SSE2
   reference ([decision 0003](../decisions/0003-exactness-target.md)); every
   emitted block decodes; the AVX2 build's lane-width differences are measured
   and recorded, not matched; and the benchmark reports bytes, PSNR and time at
   one and all threads.
2. **Decoders for every format.** BC7 (both upstream decoders), BC1 with all
   four decode variants, BC3, BC4, BC5, used by the step 1 tests.
   **Ends when:** every block emitted by every encoder decodes to 16 texels of
   the expected channel count, and invalid BC7 blocks are rejected instead of
   decoded.
3. **The command-line tool.** Read a picture, write a container. The input
   formats, the containers and the mip policy are proposed in the handoff
   after step 2 and settled before implementation. **Ends when:** a PNG
   round-trips through the tool and the container decoder, mips (if made)
   average in linear light for sRGB input, and the tool's output loads in an
   independent viewer or validates against the container specification.
4. **BC1, BC3, BC4, BC5 through rgbcx.** With rgbcx's quality levels and the
   four BC1 decode variants. **Ends when:** each format's blocks are
   byte-identical to the upstream reference at a named quality level, and a
   decoded-image PSNR comparison is recorded.
5. **The scalar BC7 compressor.** Modes 1, 5, 6, 7 and the reduced-entropy
   mode. **Ends when:** blocks are byte-identical to upstream, and the
   reduced-entropy output is measurably smaller under deflate at a recorded
   quality cost.
6. **RDO for every format.** ERT, the rate model and `rdo_bc_encoder.cpp`'s
   per-format orchestration, with the upstream lambda, lookback and
   smooth-block parameters. **Ends when:** on the 70x46 photographic test image,
   lambda 1.0 makes each format's payload smaller under zstd and deflate than
   the encode with RDO disabled, and the PSNR change is recorded. The
   [step 6 measurements](../handoffs/2026-11-15-step-6-rdo.md#rate-and-quality)
   record that comparison. The RDO bytes must also match upstream `bc7enc -z`
   at the same lambda and thread count (`-zt` when the pass is sequential;
   [decision 0006](../decisions/0006-scope-remainder.md)).

## Out of scope

- BC6H. The original does not implement it.
- lodepng and miniz. The tool gets a Zig PNG reader; compression for RDO
  measurement is external.
- A back-end that is not CPU SIMD/scalar. No GPU encoder.
- The original's exact command-line syntax. The tool is designed from the
  original's behaviour, not copied.
