---
kind: report
---

# Disposition of the ninth audit

**Kind:** `report`

The ninth audit ([`2026-11-15-port-review-9.md`](2026-11-15-port-review-9.md))
froze `ddbb81c` and listed two defects, two API gaps and one documentation
finding. This page records what changed for each, the evidence, and the two
proposed changes that evidence rejected — so a later audit does not re-open
them.

## Findings

| Finding | Disposition | Where |
|---|---|---|
| F01 package tree cannot run `zig build test` | Tools-rooted targets are registered only when `tools/` exists; a package tree runs 124 tests, a checkout 133 | `build.zig`, `tools/package-check.sh` |
| F02 concurrent CSV appends lose a row | The size read and the row write are one critical section under an exclusive lock, with a warning where the filesystem cannot lock | `src/tool.zig` (`appendCsvRow`), `tools/cli-checks.sh` |
| G01 no arbitrary-stride BC4/BC5 | All six upstream stride entry points implemented; channels are byte offsets below the stride | `src/rgbcx.zig`, `src/decode.zig` |
| G02 no stateful RDO object | Decided as an API commitment, not a missing algorithm; the composition is written in the library contract | [`../decisions/0007-rdo-composition.md`](../decisions/0007-rdo-composition.md), [`../contracts/library.md`](../contracts/library.md) |
| F03 stale or incomplete claims | Each corrected on its owning page | decision 0006, `../reviews/port-review.md`, the coverage inventory, `src/root.zig` |

The package check is the part worth repeating: it copies exactly
`build.zig.zon`'s `.paths` into an empty directory and runs `zig build` and
`zig build test` there. A full checkout cannot see that failure, which is why
the audit found it and every local run before it did not.

## Rejected by evidence

Two plausible fixes failed when measured, and both are recorded because the
reasons are not obvious from the code.

**BC1_RGBA's sRGB DFD and the linear qualifier.** The KDF rule that a
non-linear transfer marks an alpha sample `KHR_DF_SAMPLE_DATATYPE_LINEAR` reads
as if BC1A's punch-through alpha should carry bit 0x10 under `--srgb`, exactly
as BC3's does. Setting it makes `ktx validate` reject the file:

```
error-6028: Invalid sample in basic DFD block. The samples must match the
expected samples of the VkFormat.
    DFD block #1 sample #1 qualifierLinear in basic DFD block is 1 but the
    expected value is 0 for VK_FORMAT_BC1_RGBA_SRGB_BLOCK.
```

libktx is the oracle here: the qualifier stays 0, BC3's alpha keeps the bit,
and the container contract says which sample gets it and why.

**Refusing encoder- and format-specific options that cannot apply.**
`--scalar-uber` without `--bc7-encoder scalar`, or `--bc4-channel` with
`--pixel-format bc5`, look like silent no-ops worth rejecting. `cli-checks.sh`
pins the opposite: four cases compare bytes and require those options to be
inert across formats, which is upstream's behaviour, because its `-u` and `-X`
are independent knobs a script sets once. The refusal was withdrawn and the
rule is now stated in the README next to the exit codes.

## Defects found while fixing these

- `--sweep` over an empty listing printed a bare error name with no path.
- The library contract repeated its RDO thread-fixture paragraph verbatim, and
  `encodeBlocks`' doc comment had merged into `workerCount`'s.
- The report contract still described the CSV row as a bare positional write
  after the lock replaced it, and did not mention the carriage returns the
  listing reader trims.
- The README advertised `zig build docs-check` in trees that have no `tools/`.
- The strided BC5 encoders capped channels at four, but upstream's channels are
  byte offsets below the stride: a sixteen-byte texel may carry the pair at 6
  and 13, and the strided decoder already allowed it.

## Evidence

Run on the tree that carries the fixes:

| Check | Result |
|---|---|
| `zig build test` | 133/133 in Debug, `ReleaseFast`, `ReleaseSafe` |
| `zig build test -Dtarget=x86_64-windows` | 133/133 under Wine, `ReleaseSafe` |
| `zig build docs-check` | 90 pages, no problems |
| `tools/package-check.sh` | the whitelisted tree builds and tests |
| `tools/cli-checks.sh` | `failures=0`, including four concurrent CSV writers, an empty listing and a CRLF listing |
| `tools/fuzz-compare.sh 6` | 623 comparisons, `failures=0` |
| `tools/compare-readers.sh` | six formats read from KTX2 files libktx wrote, `failures=0` |
| `tools/compare.sh`, `compare-bc45.sh`, `compare-scalar.sh`, `compare-rdo.sh`, `compare-decode.sh`, `compare-containers.sh` | `failures=0` |

`compare-readers.sh` is new and covers a gap the reader hardening created:
every earlier container test read what this tool wrote, so a parser that
rejected a key/value block would have passed. It wraps the port's payload with
`ktx create --raw`, which writes a header, DFD and key/value block libktx
chose, and requires `psnr` to measure the same bytes as the DDS holding them.

## What this does not settle

The audit's remaining verification list stands: API-level differential
coverage of the parameter space, allocation and thread-creation failure paths,
native Windows and macOS execution, and a wider corpus. The two platform jobs
in CI have never started — the account's payments failed, not the workflow —
so Windows has only the Wine run and macOS has no execution evidence at all.
