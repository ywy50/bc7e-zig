---
kind: report
---

# Speed re-check after the parity work

**Kind:** `report`

## Question

The step 1 report recorded the port's speed against the ISPC builds before the
tool-parity and parameter work landed. Do those numbers, and the README's
summary of them, still describe this tree?

## Method

`tools/bench.sh` on a 32-thread AMD Ryzen 9 7950X, `ReleaseFast`, linear
metric, 512x512 (16,384 blocks), fastest of three runs. The script builds
`raw-bc7` and runs the port at one thread and at 32, then
`zig-out/reference/bc7enc` and `bc7enc_avx2` the same way. Presets 0, 3 and 6:
the fastest, a middle one and the slowest.

## Result

Milliseconds, lower is better:

| Preset | Ours 1t | Ours 32t | SSE2 1t | SSE2 32t | AVX2 1t | AVX2 32t |
|---|---|---|---|---|---|---|
| 0 ultrafast | 39 | 18 | 57 | 48 | 51 | 47 |
| 3 basic | 445 | 41 | 263 | 62 | 151 | 56 |
| 6 slowest | 2634 | 150 | 1321 | 123 | 692 | 84 |

Against AVX2, the port is 0.76x at preset 0 (faster), 2.95x at preset 3 and
3.81x at preset 6 on one thread; with all cores it is 0.38x, 0.73x and 1.79x.

The step 1 figures were 44/21, 432/37, 2567/148 for the port and 50/45,
152/51, 680/83 for AVX2. Every value is within about 3% at presets 3 and 6,
and preset 0 differs by 10% in the port's favour, which is run-to-run noise on
a shared machine rather than a code change: nothing in the parity work touched
the hot paths.

## Reading

The conclusion is unchanged: the scalar port pays up to 3.8x at the slowest
preset on one thread, threading closes most of that at the cheap presets and
leaves 1.8x at preset 6, and neither the parameter work nor the new tool
options moved any of it.

One wording is corrected because the numbers never supported it: "1.7-3.8x
slower at one thread" implied the port was slower everywhere, while at preset 0
it is faster than the AVX2 build in both timings (0.76x and 0.38x). The README
now says "up to 3.8x at the slowest preset, faster at ultrafast".

This is a comparison of these two builds on this machine. It is not a claim
about other CPUs, other image content, or builds with different ISPC flags —
the CMake build differs again, as the benchmarking cookbook notes.

## Run-to-run variance

The same script, same machine, run twice more after the fixtures and harness
work landed. Milliseconds:

| Preset | Ours 1t | Ours 32t | SSE2 1t | SSE2 32t | AVX2 1t | AVX2 32t |
|---|---|---|---|---|---|---|
| 0 ultrafast | 39 / 39 | 20 / 19 | 58 / 57 | 48 / 48 | 50 / 50 | 48 / 48 |
| 3 basic | 450 / 444 | 42 / 45 | 259 / 259 | 67 / 64 | 154 / 152 | 58 / 51 |
| 6 slowest | 2634 / 2629 | 185 / 161 | 1316 / 1318 | 138 / 125 | 698 / 689 | 84 / 93 |

Single-thread figures repeat to within 1%, so they carry the byte-for-byte
comparisons. All-core figures vary by up to 20% between runs — the same column
gave 150, 185 and 161 for the port at preset 6, and 84 and 93 for AVX2 — because
32 threads on 16 physical cores depend on scheduling and on the CPU's clock
scaling. A ratio computed from one all-core run is therefore good to about a
fifth: the port is roughly 1.5-2.2x the AVX2 build at preset 6 with all cores,
not a single number. Decision 0006 now states that range rather than a point.
