---
kind: cookbook
---

# Benchmarking against upstream

**Kind:** `cookbook`

The benchmark answers three questions, in this order: are the bytes identical,
is the decoded quality the same, and how fast is the port.

## Build the reference

Fetch the pinned upstream source before building the reference. The
byte-comparison target is the SSE2 ISPC build without fast-math. The build
script applies the compiler flags needed by the original source.

```bash
tools/fetch-upstream.sh
tools/build-reference.sh
```

It refuses to compile unless `ispc --version` reports 1.32.0, the release CI
pins and the one the fixtures were generated with. Another version still
produces a binary, and the byte comparison then fails without naming the
compiler.

It writes `zig-out/reference/bc7enc` (SSE2, the exactness oracle) and
`zig-out/reference/bc7enc_avx2` (AVX2, for the lane-width comparison). The
source in `vendor/` is not patched.

A machine without ISPC, such as a CI runner, can still build the part of the
oracle that covers BC1, BC3, BC4, BC5 and the scalar BC7 encoder:

```bash
tools/fetch-upstream.sh
tools/build-reference.sh zig-out/reference-nobc7e --no-bc7e
```

That binary answers the byte questions for those formats and is what CI's
`differential` job uses. The bc7e presets need the full build.

`tools/build-upstream.sh` builds the vendored tree through its own CMake
project, which dispatches to AVX2 on a current x86-64 and uses CMake's flags
rather than the ones `build-reference.sh` fixes:

```bash
tools/build-upstream.sh
```

It writes `zig-out/upstream/bc7enc` and needs `cmake`, `ispc` and a C++
compiler. It answers "which blocks depend on lane packing at all", but its
byte differences are a different set from the pinned AVX2 build's, so do not
quote a number from it: `tools/compare.sh zig-out/reference/bc7enc_avx2` is the
build whose differences [decision 0003](../decisions/0003-exactness-target.md)
and the step 1 report record.

## Compare block bytes

`tools/compare.sh` generates the test images with ImageMagick, encodes each
with both encoders for all seven presets and both metrics, and compares the
DDS payload:

```bash
tools/compare.sh
```

Against the SSE2 oracle it must print `failures=0`. To see the AVX2 effect:

```bash
tools/compare.sh zig-out/reference/bc7enc_avx2
```

## Compare RDO block bytes

`tools/compare-rdo.sh` encodes each format at lambda 1.0 with both encoders
and compares the DDS payload. Upstream runs `-zt`, one sequential RDO pass,
which is the shape this port implements; BC1 is compared with
`--bc1-3color --bc1-transparent-black` because upstream's RDO defaults enable
both.

```bash
tools/compare-rdo.sh
```

It uses the committed 128x64 fixture and, when ImageMagick is installed, a
70x46 photographic image; pass PNG paths to use others. It must print
`failures=0`.

Each image gets ten comparisons: the five formats, then the option surfaces
against their upstream forms — `--bc1-approx` at `nvidia`, `ideal_round4` and
`amd` against `-n`, `-r` and `-m`, `--bc4-channel 2` against `-X2`, and
`--bc5-channels 2,3` against `-X2 -Y3`. Those five go through the whole pass, so
they check that the option reaches both the encoder and RDO's scoring decode,
not just the block encoder.

## Look at the result

`--unpack` writes the container's top level back as an 8-bit RGBA PNG, decoded
with the same approximation the encoder used:

```bash
zig-out/bin/bc7enc --unpack unpacked.png texture.png
```

Open it beside the source; a mistake in a block format or an option shows up
faster by eye than in a PSNR number.

## Measure quality

`tools/psnr.zig` decodes a block file and measures RGB and RGBA PSNR against
the source:

```bash
zig build psnr
zig-out/bin/psnr zig-out/fixtures/opaque_64x64.rgba 64 64 /tmp/blocks.bin
```

The decoder's numbers reproduce the upstream tool's own PSNR line on the same
DDS, so a difference is a difference in blocks, not in decoders. `psnr` reads
this port's DX10 files and the upstream tool's legacy fourCC DDS for BC1-BC5
(DXT1, DXT5, ATI1/BC4U, ATI2/BC5U). This port never writes those fourCCs.
BC2 and the signed BC4/BC5 fourCCs have no decoder here. For a BC1 or
BC3 file encoded for a vendor's decode, pass the same approximation the encoder
used — upstream's own metrics do — or the measurement scores the wrong texels:

```bash
src=texture.rgba
zig-out/bin/psnr --format bc1 --bc1-approx nvidia "$src" 128 64 texture.dds
```

A channel the decoded format does not store is refused: BC4 carries `r`, BC5
`rg`, and `--format bc4 --channel rgb` exits 2 instead of scoring decoded
zeros against the source. Without `--channel`, those two formats default to
the channels they carry, so a plain BC4 or BC5 measurement is the `channels=r`
or `channels=rg` line rather than the RGB/alpha pair.

`--level N` measures a mip level instead of the top one. Pass that level's own
dimensions and a source of the same size; the container must carry a level of
those dimensions at index N, so the wrong level is refused rather than scored
against another level's pixels:

```bash
zig-out/bin/psnr --format bc7 --level 2 level2.rgba 32 32 texture.dds
```

## Measure speed

Both timing scripts require `cc` or `zig cc` to build a monotonic clock
reader. They stop before timing if the reader is unavailable, since a
wall-clock correction can distort elapsed time.

`tools/bench.sh` prints a row for presets 0, 3 and 6 (ultrafast, basic and
slowest), which bracket the range: the port at one thread and at 32 threads,
then the SSE2 and AVX2 references the same way. The 32 is fixed, whatever the
machine has. The port will not run more workers than four times the CPU
count, so when that cap is below 32 the script records nothing instead of
calling a smaller run 32 threads. It is 512x512, linear, and takes the fastest
of three runs, so the numbers are the machine's best case, not an average. The
table is withheld unless every column of every row was timed, and a sample
whose output is short or whose clock did not advance is not a sample.

```bash
tools/bench.sh
```

`tools/bench-presets.sh` times all seven presets on a picture of your own
through the command-line tool, and prints the RGB PSNR beside each: the
compressing time the tool reports, the whole run's wall time and its processor
time. A third argument sets the thread count, and the PSNR run uses that same
count. A count above four times the CPU count is refused: the encoders would
run fewer workers and the row would not be that count. The table is withheld
unless every preset produced a row. Each timed encode must write a nonempty
texture and report wall and processor times and a nonzero compress time.

```bash
tools/bench-presets.sh picture.png
```

One thread:

```bash
tools/bench-presets.sh picture.png zig-out/bin/bc7enc 1
```

The 8192x8192 figures, before and after the vector work, are in
[the speed report](../reports/2026-11-17-bc7e-speed.md).

The exact numbers for step 1, and the machine they came from, are in
[the report](../reports/2026-11-15-step-1-bc7e.md). A new claim goes there or
in the handoff that cites it; a quality claim without that record is not a
measurement.

Read the two columns differently. Single-thread figures repeat to within 1% and
carry every ratio a page quotes. All-core figures swing by up to 20% between
runs of the same script on the same machine — 32 threads on 16 physical cores
depend on scheduling and clock scaling — so a ratio computed from one all-core
run is good to about a fifth, which is why the AVX2 comparison at the slowest
preset is quoted as a range.

## Check

`tools/compare.sh` prints `failures=0`, `zig build test` passes, and the
timing table has both thread counts.
