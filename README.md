<p align="center">
  <a href="https://github.com/ywy50/bc7e-zig/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/ywy50/bc7e-zig/actions/workflows/ci.yml/badge.svg"></a>
  <a href="https://github.com/ywy50/bc7e-zig/releases/latest"><img alt="latest release" src="https://img.shields.io/github/v/release/ywy50/bc7e-zig?color=6aa84f"></a>
  <img alt="license" src="https://img.shields.io/badge/license-MIT%20%2B%20Apache--2.0-blue">
  <img alt="platforms" src="https://img.shields.io/badge/platform-linux%20%7C%20macOS%20%7C%20windows-lightgrey">
  <img alt="zig" src="https://img.shields.io/badge/zig-0.17.1-orange">
</p>

# bc7enc (Zig)

A Zig port of [bc7enc_rdo](https://github.com/richgel999/bc7enc_rdo) that
compresses PNG pictures into BC7, BC1, BC3, BC4 and BC5 textures, and writes
them as DDS or KTX2. It carries the original's two BC7 encoders, its four other
block encoders, an RDO pass that trades quality for better compression of the
block data under deflate or zstd, and decoders for every format it writes.

## Quick start

Build a release binary:

```bash
zig build -Doptimize=ReleaseSafe
```

Encode a picture. The output defaults to a DDS beside the source:

```bash
zig-out/bin/bc7enc texture.png
```

Print the version and the full option list:

```bash
zig-out/bin/bc7enc --version
zig-out/bin/bc7enc --help
```

Building the port needs **Zig 0.17.1**.

## Features

- **Measured upstream parity.** The bc7e port matched the pinned upstream
  SSE2 build in all 322 comparisons across 23 pictures, seven presets and two
  metrics. The corpus includes four Kodak photographs, and separate fixtures
  cover selected custom parameters. Some inputs produce different blocks.
  For example, [rounding 16-bit PNG samples](docs/contracts/png-input.md) to
  eight bits halves the worst-case conversion error and can change the encode.
- **BC7 two ways.** `bc7e` ports the ISPC compressor with all eight block
  modes, seven presets and both metrics. `--bc7-encoder scalar` selects the
  older `bc7enc.cpp` encoder with modes 1, 5, 6 and 7 and its reduced-entropy
  settings. [Exactness](#exactness) includes the SSE2 and AVX2 comparisons
  and the timing for the 8192×8192 benchmark.
- **BC1, BC3, BC4 and BC5** through rgbcx, with quality levels for BC1 and BC3
  colour and separate endpoint search controls for BC3 alpha, BC4 and BC5.
  BC1 has punch-through flags, and BC1 and BC3 offer three non-default decode
  approximations.
- **RDO** with upstream's lambda, lookback, smooth-block and match settings.
  Base encoding is independent of the thread count. Parallel RDO can change
  the output, and `--rdo-sequential` uses a single pass.
- **Linear-light mipmaps** for sRGB images, DDS (DX10) and KTX2 output, and
  measurements through `--report`, `--csv` and `--sweep`.

## Install a release

Releases carry five archives. The static Linux x86-64 and ARM64 binaries
target kernel 5.10 or later. The Windows x86-64 binary targets Windows 10 or
later, and the macOS x86-64 and ARM64 binaries target macOS 15 or later. Each
archive has a `.sha256` beside it, and `checksums.txt` lists all five.

Download, verify, and unpack. The `awk` step keeps only the line for the
archive being installed, so `checksums.txt` can list the rest:

```bash
release_url=https://github.com/ywy50/bc7e-zig/releases/latest/download
mkdir -p ~/.local/bin && cd ~/.local/bin &&
  curl -fLO "$release_url/bc7enc-x86_64-linux.tar.gz" -fLO "$release_url/checksums.txt" &&
  awk '$2 == "bc7enc-x86_64-linux.tar.gz"' checksums.txt > asset.sha256 &&
  sha256sum -c asset.sha256 &&
  tar xzf bc7enc-x86_64-linux.tar.gz &&
  rm -f asset.sha256 checksums.txt
```

On macOS use `shasum -a 256 -c` where the block says `sha256sum -c`, and
substitute `aarch64-macos` or `x86_64-macos` for the archive name. A copy
downloaded through a browser is quarantined until `xattr -d
com.apple.quarantine bc7enc` runs on it. On Windows take the
`bc7enc-x86_64-windows.zip` archive and check it against `checksums.txt` with
`Get-FileHash` before unpacking.

Put the unpacked directory on `PATH`; the binary needs no runtime files. To
build and install from source instead:

```bash
zig build -Doptimize=ReleaseSafe --prefix ~/.local
```

## Usage

The tool reads PNG: every standard colour type at the bit depths the
specification allows for it — grey at 1, 2, 4, 8 and 16, palette at 1, 2, 4 and
8, and RGB, grey-alpha and RGBA at 8 and 16, interlaced included. It writes DDS
with a DX10 header, or KTX2 with `--format ktx2` or a `.ktx2` output name in any
case. A `.ktx` name means KTX1 to a reader and is left to DDS. The KTX2 files
validate with the Khronos `ktx` tool.

Four examples, each with the default path a source build writes:

Encode to a DX10 DDS:

```bash
zig-out/bin/bc7enc texture.png
```

Generate a full mip chain for an sRGB texture with a faster preset:

```bash
zig-out/bin/bc7enc --preset fast --mips --srgb texture.png -o texture.dds
```

Optimise the blocks for further compression. The DDS still stores the same
number of bytes per block.

```bash
zig-out/bin/bc7enc --rdo-lambda 1.0 texture.png -o texture.dds
```

Write the decoded top level beside the container:

```bash
zig-out/bin/bc7enc --unpack unpacked.png texture.png
```

### Encoder options

`--help` is the complete list with ranges and defaults; this table says what
each group is for and which upstream flag it replaces.

| Option | Effect | Upstream |
|---|---|---|
| `--pixel-format bc7\|bc1\|bc3\|bc4\|bc5` | which format to encode; BC7 is the default | `-1`/`-3`/`-4`/`-5` |
| `--bc7-encoder bc7e\|scalar` | which BC7 encoder; `--preset` has no effect on the scalar one | `-U`/`-C` |
| `--preset NAME`, `-u N` | bc7e effort, `ultrafast` through `slowest` | `-u` |
| `--perceptual`, `--linear` | metric; a positive RDO lambda forces linear | `-s` |
| `--scalar-uber N` | scalar effort 0..4; upstream derives it as `min(4, -u)` | `-u` |
| `--scalar-max-partitions N` | scalar mode 1 partition scan, 0 disables it | `-p` |
| `--scalar-filterbank on\|off` | scalar mode 1/7 partition filterbank | |
| `--scalar-mode6-only` | scalar encoder, mode 6 only | `-6` |
| `--reduced-entropy` | scalar encoder biased for a smaller deflate/zstd size | `-e` |
| `--reduced-weight-modes`, `--reduced-low-freq-partitions`, `--reduced-quant-mode6`, `--reduced-pbit1-weighting` | turn off one weight of that set | `-zw`/`-zp`/`-zq`/`-zo` |
| `--bc1-level N` | BC1 and BC3 quality level 0..18; 19 is the hidden exhaustive mode | `-L` |
| `--bc1-3color`, `--bc1-transparent-black` | permit those BC1 block kinds | `-b`/`-c` |
| `--bc1-approx NAME` | decode used by the encoder's tables and the RDO scoring | `-n`/`-m`/`-r` |
| `--bc4-channel N`, `--bc5-channels A,B` | which source channels BC4 and BC5 read | `-X`/`-Y` |
| `--bc45-hq on\|off`, `--bc45-modes all\|6\|8`, `--bc45-radius N` | BC4 endpoint search behind BC3's alpha, BC4 and BC5 | `-hl`/`-h6`/`-h8`/`-hr#` |

The two BC1 modes are off here while upstream's tool turns them on, so
`--pixel-format bc1 --bc1-3color --bc1-transparent-black` is what reproduces a
bare upstream `-1` run, byte for byte. BC1's three-colour flags reach BC1
only: BC3 clears them, as upstream does. A decode approximation reaches both
BC1 and BC3, whose colour half uses it.

### Source, output and threads

| Option | Effect | Upstream |
|---|---|---|
| `--format dds\|ktx2` | container; a `.ktx2` output name selects KTX2 too | |
| `--mips` | generate a full mip chain down to 1x1 | |
| `--srgb` | average mips in linear light and declare sRGB for formats with that variant | |
| `--flip-y` | reverse the rows before encoding, for bottom-up images | `-y` |
| `--alpha-from FILE` | take the source's alpha from FILE's green channel, pasted top-left over the shared area | `-a` |
| `--threads N` | workers; 0 means one per CPU, and parallel RDO can change the output when the count changes | |
| `--unpack FILE`, `--unpack-level N` | write a decoded level as an RGBA PNG | |
| `-o FILE` | output path; the default is beside the source | |

BC4 and BC5 use the mask when a selected source channel is 3 (alpha).
The tool warns if BC4 or BC5 reads only other channels, or if BC1 is used
without its punch-through flags.

An option named for one format or encoder is inert for the others rather
than an error, which is upstream's behaviour. `--bc4-channel` does not move
BC5's channels, and `--scalar-mode6-only` does not touch a bc7e encode.
`tools/cli-checks.sh` pins each of those pairs by comparing the bytes.

### RDO and measurement

| Option | Effect | Upstream |
|---|---|---|
| `--rdo-lambda X` | run the ERT pass, 0..500; 0 leaves it off | `-z` |
| `--rdo-lookback N`, `--rdo-smooth-scale F`, `--rdo-max-smooth-stddev F`, `--rdo-rms-ratio F` | the pass's search and quality limits | `-zc`/`-zb`/`-zv` |
| `--rdo-two-matches`, `--rdo-relative`, `--rdo-skip-zero`, `--rdo-ultrasmooth` | the four match and smooth-block toggles | `-zn`/`-zm`/`-zu` |
| `--rdo-sequential` | one pass, so the bytes are the sequential ones | `-zt` |
| `--rdo-debug` | print how many blocks the pass modified | `-zd` |
| `--report FILE`, `-` for stdout | per-channel error, PSNR, deflate size and the BC7 mode histogram | |
| `--csv FILE`, `-` for stdout | append one `lambda,rate,psnr` row per run | `-v` |
| `--sweep LIST` | every picture in LIST at the fifteen lambdas, in upstream's `graph5.csv` shape | `-G` |

At 4096 blocks or more, parallel RDO splits the level into ranges as upstream's
OpenMP loop does. The split can change the bytes. Pin `--threads` when comparing
two runs or pass `--rdo-sequential`. The measurements are this
tool's: the rate is its own zlib rather than miniz.
[docs/contracts/report.md](docs/contracts/report.md) says exactly what each
figure claims, and [docs/contracts/cli.md](docs/contracts/cli.md) covers the
exit codes, `--version`, and what counts as a breaking change.

## Development

Zig 0.17.1 builds the library, the tool and the tests. The byte comparison
reference also needs ISPC 1.32.0 and `g++` with OpenMP support. The separate
upstream CMake benchmark needs CMake too. See the
[benchmarking guide](docs/cookbook/benchmarking.md).

Build with optimisation, as a release does, then run the suite:

```bash
zig build -Doptimize=ReleaseSafe
zig build test
```

Check formatting and the docs tree the way CI does:

```bash
zig build fmt
zig build docs-check
```

Filter tests by name. The standalone decoder smoke test still runs:

```bash
zig build test -Dtest-filter=name
```

`docs-check` and the harness targets exist in a checkout: the published package
leaves out `tools/` and `docs/`, and `tools/package-check.sh` runs the two
commands such a tree can. The target matrix, the test layers and the fixtures
are in [docs/cookbook/building.md](docs/cookbook/building.md) and
[docs/cookbook/testing.md](docs/cookbook/testing.md).

## Exactness

The port is done in the order of [docs/roadmaps/port.md](docs/roadmaps/port.md);
each step ended tested and measured against the pinned upstream.

| Step | Work | State |
|---|---|---|
| 1 | BC7 through bc7e: all modes, presets, metrics, threads | done |
| 2 | Decoders for BC1, BC3, BC4, BC5 and BC7 | done |
| 3 | Command-line tool: PNG in, DDS/KTX2 out | done |
| 4 | BC1, BC3, BC4, BC5 through rgbcx | done |
| 5 | Scalar BC7 with reduced entropy | done |
| 6 | RDO for every format | done |

Step 1 is byte-identical to the scalar algorithm and to an ISPC SSE2 build for
all 56 preset and metric cases on the test corpus, and decodes to the same
quality as the reference. The AVX2 build differs on 25 of those cases because
`bc7e.ispc` uses `cif` on conditions that vary between blocks; the measured
quality difference is at most 0.62 dB RGB PSNR. On an 8192x8192 grainy picture
at the slowest preset the port's whole run takes 123 s on one thread where the
AVX2 build takes 124 s, and 8.0 s on 32 threads against 12.0 s. The method and
the work behind those numbers are in
[docs/reports/2026-11-17-bc7e-speed.md](docs/reports/2026-11-17-bc7e-speed.md).

Step 5's scalar encoder matches the original on every block of 54 committed
configurations (26,656 blocks), and its reduced-entropy set is 1.83% smaller
under zlib level 9 than its default, costing 3.26 dB RGB PSNR on the 128x64 test
image; `tools/measure-reduced-entropy.sh` prints both figures.

Step 6's RDO pass matches the original on every block of 17 committed fixtures
(8,704 blocks: eight base encodings of the test image, two settings each, plus a
BC5 lookback case). The tested sequential CLI runs also matched the upstream
`bc7enc -z1.0 -zt` payload across the supported formats. On a 70x46 photograph
at lambda 1.0 it makes BC1 4.25%, BC3 2.70%,
BC4 3.62%, BC5 5.43%, bc7e BC7 7.87% and scalar BC7 11.73% smaller under zlib.

The public checkout fetches upstream commit
`b9438627eef73a1157e84201b6fa6eb2ffd6d9f0` into `vendor/bc7enc_rdo/` with
`tools/fetch-upstream.sh`. The reference build compiles that source as-is.

## Provenance

**This is a port, not the original.** `bc7e.ispc` is Copyright (C) 2018-2021
Binomial LLC under Apache 2.0; the rest of `bc7enc_rdo` is Copyright (c)
2020-2021 Richard Geldreich, Jr. under MIT or public domain. Every ported file
keeps its upstream licence and names its source; new code is MIT. See
[NOTICE](NOTICE), [LICENSE](LICENSE) and [LICENSES/](LICENSES). lodepng and
miniz are not ported: the PNG reader and writer are Zig, and the RDO
measurement uses Zig's zlib.

## Documentation

The design, contracts and reasons live under [`docs/`](docs/INDEX.md), which is
the catalog. Start with:

| Page | Holds |
|---|---|
| [docs/contracts/cli.md](docs/contracts/cli.md) | exit codes, `--version`, stability and versioning |
| [docs/contracts/library.md](docs/contracts/library.md) | the Zig module's surface and guarantees |
| [docs/contracts/formats.md](docs/contracts/formats.md) | the block layouts |
| [docs/cookbook/benchmarking.md](docs/cookbook/benchmarking.md) | measuring against the original |
| [docs/cookbook/testing.md](docs/cookbook/testing.md) | every check, and how to run it |
| [docs/cookbook/releasing.md](docs/cookbook/releasing.md) | how a release is cut |

## Layout

| Path | Holds |
|---|---|
| `src/` | The port: `bc7e` the ISPC compressor, `bc7enc` the scalar one, `rgbcx` BC1-BC5, `decode` the decoders, `png`/`dds`/`ktx2` the tool's I/O |
| `src/*/fixtures/` | The committed exactness fixtures and their sources |
| `vendor/bc7enc_rdo/` | The pinned upstream tree, fetched by `tools/fetch-upstream.sh` for comparisons |
| `tools/` | Benchmark, fixture, release and check scripts |
| `docs/` | Design, contracts, decisions, handoffs, roadmap |

## Releases

Releases are tag-driven. The version is written once, in `build.zig.zon`;
pushing a `vX.Y.Z` tag that matches it runs
[.github/workflows/release.yml](.github/workflows/release.yml), which tests the
tagged tree, cross-compiles the five archives with Zig, and publishes them with
`checksums.txt` and an `sbom.json` only after each has been downloaded and run on
its own system.
The workflow also attaches a build provenance attestation. The binaries are
`ReleaseSafe`, with the BC7 encoder's loops
compiled without safety checks and, on x86-64, chosen for the CPU at run time.
The procedure is [docs/cookbook/releasing.md](docs/cookbook/releasing.md), and
what a version number promises is in
[docs/contracts/cli.md](docs/contracts/cli.md).
