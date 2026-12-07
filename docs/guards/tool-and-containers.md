---
kind: guard
---

# Changing the tool or a container

**Kind:** `guard`

The files: `src/png.zig`, `src/image.zig`, `src/dds.zig`, `src/ktx2.zig`,
`src/tool.zig` and `tools/psnr.zig`. Read this before changing what the tool
reads, how it fills a container, the order in which it does either, or what it
prints when it fails.

## Rules, and where each is written

| Rule | Owner |
|---|---|
| PNG acceptance, chunk ordering and names, and every rejection with its error | [`../contracts/png-input.md`](../contracts/png-input.md) |
| Mips are opt-in, a full chain to 1x1, and sRGB RGB averages in linear light while alpha does not | [decision 0004](../decisions/0004-tool-inputs-containers.md) |
| A mip averages the whole source area, so an odd trailing row or column contributes by area | [`../reports/2026-11-15-port-review-fixes.md`](../reports/2026-11-15-port-review-fixes.md), R06 |
| DDS levels run largest first, unpadded, and a level must fit `dwPitchOrLinearSize`'s 32 bits | [`../contracts/containers.md`](../contracts/containers.md) |
| Both writers validate dimensions, payload sizes and the halving chain before writing a byte | [`../contracts/containers.md`](../contracts/containers.md) |
| KTX2 stores levels smallest first, indexes them by level, aligns each to `lcm(blockBytes, 4)`, and declares SRGB transfer only for a format that has an sRGB variant | [`../contracts/containers.md`](../contracts/containers.md) |
| The header parsers reject a format, dimension, level count, face count, compression scheme or DFD placement a reader cannot use | [`../contracts/containers.md`](../contracts/containers.md) |
| Targets are 64-bit: the library refuses a 32-bit `usize` rather than let a large level's block count overflow | [`../cookbook/building.md`](../cookbook/building.md) |
| Input and usage errors go to stderr, and a rejected run creates no output file | [`../reports/2026-11-15-port-review-fixes.md`](../reports/2026-11-15-port-review-fixes.md) |
| `--flip-y` reverses rows before mips, not after; `.ktx2` is the only extension that selects a container | the option list in [`../../README.md`](../../README.md) and `bc7enc --help` |
| `--threads` splits BC7 and BC1-BC5 blocks, and splits the RDO pass at 4096 blocks with upstream's chunk count capped at 128, because its chunk count decides the bytes | the option list in [`../../README.md`](../../README.md) and `bc7enc --help` |
| An option named for one format must not change another format's bytes; the BC4 and BC5 channel settings are separate for that reason, and the `--bc45-*` group reaches BC3's alpha, BC4 and BC5 only, never BC3's colour or BC1 | `tools/cli-checks.sh`, its scope checks |
| An output path that names the same file as the input — including a symlink, hard link or aliased parent directory — is refused before the file is replaced | the exit codes in [`../contracts/cli.md`](../contracts/cli.md) and `tool.run`'s contract in [`../contracts/library.md`](../contracts/library.md) |
| Every failure names the file it is about and prints one `bc7enc: …` or `psnr: …` line: `cannot read <path>`, `cannot decode <path>`, `cannot write <path>`, and for a length the path plus both lengths. That includes a picture in a `--sweep` listing, the `--alpha-from` mask, and `--version`/`--help` failing to write to stdout | `tools/cli-checks.sh` and `tools/psnr-checks.sh`, their message cases; the rule is stated in [`../contracts/library.md`](../contracts/library.md) |
| A regular container is renamed into place only after the header parser accepts the staged bytes; a device or FIFO is written after that check, so `-o /dev/null` still receives the bytes | [`../contracts/containers.md`](../contracts/containers.md), Writing a file |
| `--report` measures level 0 against the level the encoder was given, after the flip and the alpha mask; its deflate figure is this port's zlib and its rate divides by the block-padded texel count, as the original's does; it has no SSIM because the original compiles SSIM out | [`../contracts/report.md`](../contracts/report.md) |
| Every output — container, unpacked PNG, report, CSV, sweep CSV — is checked by filesystem identity against every file the run reads or writes, and the measurement writers are opened before anything is written, so no writer can clobber the input, the mask or another output | [`../contracts/report.md`](../contracts/report.md), Guarantees |
| A sweep builds its encoder parameters per lambda with the effective metric, so its row equals a single run's at the same lambda, including the linear override a positive lambda forces | `tools/cli-checks.sh`, its `sweep-matches-single` case |

## Before you say done

```bash
zig build test
tools/cli-checks.sh
tools/psnr-checks.sh
```

The suite checks the headers, the chain rules, the parsers, the PNG fixtures
and the mip arithmetic; `cli-checks` drives the binary through every argument
error and the output paths, and asserts that a rejected run leaves no file.

Two external checks say the containers are readable by something other than
this tree: the Khronos `ktx` validator on a written KTX2, and ImageMagick's DDS
decode compared with `psnr`'s. They are not part of `zig build test`; run them
when a container layout changes. The commands, their expected output and the
tool versions they were last run with are in
[`../contracts/containers.md`](../contracts/containers.md#validation), so this
page does not repeat them.
