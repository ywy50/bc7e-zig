---
kind: decision
status: Decided
---

# 0002: One block per call before SIMD lanes

**Kind:** `decision`

## Question

`bc7e.ispc` is written in ISPC: each lane of a SIMD vector holds one block, and
`programCount` is 4, 8 or 16 depending on the target. Should the Zig port
reproduce the lane structure, or encode one block per call and use threads?

## Options

1. Scalar per block. Every `varying` becomes a plain value; `foreach` becomes
   a loop over blocks, optionally parallel with `std.Thread`.
2. Lane-generic from the start: every value is `@Vector(N, T)`, every branch a
   mask select, and `foreach` advances by `N` blocks.
3. Keep the ISPC file and link it through a C ABI.

## Decision

Option 1 for the first correct port, with the option to add vectorised inner
loops later where a profile justifies them. Option 3 is excluded: it would
make the port a wrapper, not a port.

## Reasons

The intended algorithm can encode one block using only its texels and
parameters. The Zig port keeps that property, so its output is independent
of how blocks are grouped. The ISPC build can produce different bytes as the
lane count changes, because some branches assume the lanes agree. The
reference build is specified in [decision 0003](0003-exactness-target.md).
Scalar code is readable against the ISPC source, which makes the exactness
test meaningful. Option 2 triples the code and buries the algorithm in mask
plumbing before a single block has been compared with upstream.

The upstream reference itself is built with SIMD lanes; the benchmark compares
bytes, not instructions. A speed gap is expected and measured, then addressed
by threading first (which adds no divergence risk) and by `@Vector` only in
the hot endpoint and selector loops.

## Cost

The scalar port is slower than the AVX2 ISPC build at the same thread count.
The handoff records the measured ratio; the README does not claim parity until
the number supports it.

That cost is the first port's. The reopen below fired:
[decision 0008](0008-bc7e-kernels.md) compiles the vector loops per x86-64
level, and the speed after that is in the
[2026-11-17 speed report](../reports/2026-11-17-bc7e-speed.md).

## Reopens if

Profiling shows the scalar endpoint search dominates and a vectorised version
can preserve byte equality. This fired, and
[decision 0008](0008-bc7e-kernels.md) is the result: the kernels preserve byte
equality. It reopens again if a profile shows those kernels cannot.
