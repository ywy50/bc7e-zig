---
kind: decision
status: Decided
---

# 0008: bc7e picks its x86-64 kernel at run time

**Kind:** `decision`

## Question

The encoder's hot loops are 16-lane vectors. Built for any x86-64, as a
release binary must be, they ran 2.3 times slower than built for the machine.
How does a binary that runs everywhere get the speed of one built for the CPU
it runs on?

## Options

1. Build releases for x86-64-v2. One flag; the binary stops with an illegal
   instruction on a CPU without SSE4.2, and leaves AVX2 unused.
2. Compile `bc7e.zig` once per feature level as separate objects, link them
   into the module, and choose with CPUID on the first call. More build code,
   three copies of the encoder in the binary (about 0.5 MiB).
3. Rewrite `@floor` and the selects so the baseline build is fast without
   SSE4.1. No build change; hand-written float tricks whose exactness would
   have to be proved lane by lane.

## Decision

Option 2. On x86-64, `build.zig` links separate v2 and v3 kernels for the
feature levels the build target does not already guarantee. The first bulk
encode or an explicit `bc7e.init` call picks and caches the last usable kernel
in `build`, `base`, `v2`, `v3` order. `bc7e.compressBlock` uses the build's own
code. This is the vector work [decision 0002](0002-scalar-port-first.md)
deferred until a profile justified it.

## Reasons

On the 1024x1024 crop at the slowest preset, one thread: 5962 ms built for any
x86-64, 3037 ms for v2, 2755 ms for v3, 2575 ms for v4, 2571 ms for the
machine ([report](../reports/2026-11-17-bc7e-speed.md)). The step from the
baseline to v2 is the large one, and v3 is what almost every x86-64 CPU sold
since 2015 supports. v4 gains 7% on a Zen 4, and on the Intel CPUs that lower
their clock for 512-bit instructions it could lose more than that across 32
threads, so it has no kernel; a build for the machine still uses whatever the
machine has.

The original does the same thing: ISPC compiles each routine for SSE2, SSE4,
AVX and AVX2 and dispatches. Here every kernel is one source file with strict
float semantics and no fused multiply-add, so they write the same bytes, and
the golden test in `src/bc7e.zig` runs each kernel the machine supports
against the same digests.

ARM64 needs none of this: NEON is in the baseline.

Release binaries are `ReleaseSafe`, and the safety checks cost the encoder's
loops a quarter of their speed: 2924 ms against 2312 ms on the same crop. So a
`ReleaseSafe` build links one more kernel on every architecture, `base`: the
build's own target without the checks, and the x86-64 levels are compiled the
same way. The checks stay on everything that parses a file or an argument; the
encoder takes sixteen texels of any value and a parameter set, and is pinned
by the golden digests and the differential harness. With that the portable
`ReleaseSafe` binary takes 2306 ms.

## Cost

A `ReleaseSafe` binary no longer traps on an encoder defect inside a block; a
`Debug` build and the test suite's own `build` kernel still do.
`build.zig` builds extra objects on x86-64, and the three parameter structs
are `extern` so their layout is the same in every object. A kernel is chosen
once per process and cannot be chosen by the caller; `bc7e.kernelName` reports
which: `build`, `base`, `v2` or `v3`. A feature level the list lacks needs a line in `src/bc7e/levels.zig`.

## Reopens if

Zig gains per-function target features, which would replace the objects; or a
measurement on an Intel AVX-512 machine shows a v4 kernel is a gain across all
threads.
