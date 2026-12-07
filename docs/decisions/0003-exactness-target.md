---
kind: decision
status: Decided
---

# 0003: The exactness target is the scalar/SSE2 lane count

**Kind:** `decision`

## Question

`bc7e.ispc` gives different bytes to the same block depending on the SIMD lane
count. Which build is the port required to match byte for byte?

## Options

1. Match the shipped CMake build, which dispatches to AVX2 on a current x86-64.
2. Match the scalar algorithm, and separately report the SIMD builds'
   differences.
3. Match nothing byte for byte; compare decoded quality only.

## Decision

Option 2. The exactness oracle is ISPC built with `--target=sse2` and
`--opt=disable-assertions` without fast-math, which agrees with the scalar
C++ port and with this port. The AVX2 build is measured and its differences
are reported, never copied.

## Reasons

The file contains `cif` on varying values: `cif(all_same)` in
`color_cell_compression`, `cif(lo_a == hi_a)` in the mode-5 alpha path, and
`cif(vec4F_dot(&axis, &axis) < .5f)` on a varying vector. ISPC's `cif` asserts
the condition is coherent across the gang; when lanes hold different blocks it
is not. The resulting bytes depend on how many blocks share a gang, so "match
AVX2" would mean reproducing an artifact of lane packing, not the algorithm.

With `programCount` 4 the corpus happened to agree with scalar; with 8 it did
not. The basis_universal scalar port agrees with this port on the differing
blocks. The measured quality difference between the byte sets is at most
0.62 dB RGB PSNR on the test corpus.

## Cost

The port cannot claim byte equality with the default upstream binary. The
report states the split and the quality difference; the release notes do not
say "identical to bc7enc" without that qualification.

## Reopens if

Upstream replaces the `cif` uses with ordinary varying conditionals, or makes
the encoder lane-count independent; then the AVX2 build becomes a second
oracle.
