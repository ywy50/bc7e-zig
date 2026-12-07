---
kind: contract
---

# Command-line contract

**Kind:** `contract`

**Owns:** how another program calls `bc7enc`: its streams, its exit codes,
`--version`, which parts are stable, what counts as a breaking change, and how
the version number shows one.
**Not:** what each option does (`bc7enc --help` and
[`../tuning/encoders.md`](../tuning/encoders.md)), the report's fields
([`report.md`](report.md)) or the files written
([`containers.md`](containers.md)).

## Calling it

```bash
bc7enc --preset basic --mips --srgb texture.png -o texture.ktx2
```

- **stdout** carries what the run was asked to print: the `wrote` line,
  `--help`, and `--version`. A report or a CSV row sent to `-` is the whole
  of stdout. Asking for both `--report -` and `--csv -` writes the row and
  then the report, and nothing else, on that stream.
- **stderr** carries every error, as `bc7enc: ...`, and every warning, as
  `bc7enc: warning: ...`. When stdout is a report or a CSV row, the `wrote`
  line and the alpha status line go to stderr as well, so they are not part
  of that document. A usage error also prints the usage on stdout.
- **Decide on the exit code, not on the text.** The wording of a message is
  not part of this contract; the code is.

## Exit codes

| Code | Kind of failure | What happened |
|---|---|---|
| 0 | none | The run finished: a container or a sweep CSV was written, or `--help` or `--version` printed and stopped |
| 1 | other | A failure with no code of its own: out of memory, an internal error |
| 2 | usage | An argument was wrong, a value was missing, or an output aliases an input or another output. The tool prints usage. An [alias refusal](report.md#guarantees) can leave an empty output file |
| 3 | cannot read | An input file could not be opened or read: missing, a directory, no permission |
| 4 | cannot decode | An input was read but cannot be used: not a PNG the reader accepts ([`png-input.md`](png-input.md)), or a sweep listing with no picture in it |
| 5 | cannot write | An output file could not be created or written, or writing a report, CSV row or sweep CSV to stdout failed |

The codes are `tool.Exit` in `src/tool.zig`. `tools/cli-checks.sh` pins one
case or more for each of 0, 2, 3, 4 and 5, and requires every hostile argument
vector to end with a code from this table and no trap. A caller treats any
other non-zero code as it treats 1.

PNG inputs and alpha masks have a 1 GiB read limit. Sweep listings have a
16 MiB limit. For regular files, the tool checks the size before allocating
memory for the read. It also enforces the limit during the read. The test
`bounded input reads reject oversized regular files before allocating` checks
early refusal and acceptance of a file exactly at the limit.
On Windows, a sweep reports a listed picture path that exceeds the Windows
UTF-16 path limit as a read error (exit 3).

On Windows, an ordinary output path whose filename ends in a dot or space
is refused before that file is opened (exit 5).

## `--version`

`bc7enc --version` prints the version and a newline, and nothing else:

```
0.1.0
```

It is the version `build.zig.zon` declares, which is the release tag without
its `v`. `tools/cli-checks.sh` compares the two, and `tools/dist.sh` refuses to
package a binary that reports another.

## What is stable

Within one major version — and within one minor version while the major
version is 0 — a caller can rely on:

- every option's name, its accepted values, and what it does;
- the defaults that decide the output: BC7 through bc7e at the slowest preset
  with the linear metric, a DX10 DDS beside the input unless `-o` or `--format`
  says otherwise;
- the exit codes above and the `--version` output;
- the report's keys and the order of each line's fields
  ([`report.md`](report.md), Stable shape), the `--csv` row, and the sweep's
  CSV columns;
- **the bytes.** For one version, one picture and one set of options, the file
  written is the same on every machine, operating system and thread count.
  The one exception is upstream's and is documented where it lives: when
  `--rdo-lambda` is above 0, a level of at least 4096 blocks is split by
  thread count unless `--rdo-sequential` is given
  ([`library.md`](library.md), ERT).

Not stable, and free to change in any release: the wording of messages on
stdout and stderr, including the `wrote` line and the text after a path; the
help text's layout; any time printed; and the report's numbers when the bytes
they measure change.

`--rdo-debug` counts rewrites per block component for BC3 and BC5. BC3
contributes one colour and one alpha component per block, and BC5 contributes
one red and one green component. Other formats count whole blocks.

## Breaking changes, and how the version shows them

The version is `MAJOR.MINOR.PATCH` and has one home, `build.zig.zon`.

A **breaking change** is one after which a correct caller of the previous
version can fail or get something else:

- removing or renaming an option or one of its values;
- changing what an option does, or a default listed above;
- changing what an exit code means, or giving a failure that had its own code
  another one;
- changing what `--version` prints;
- removing, renaming or reordering a report line's fields, a CSV column, or the
  sweep's columns;
- changing the bytes written for the same picture and options;
- a release binary that no longer runs where the previous one did.

These are **not** breaking: a new option; a new accepted value; a new exit
code for a failure that was 1 before; a new line in the report; a faster
encoder that writes the same bytes; a different message.

| While the version is | A breaking change raises | A compatible addition raises | A fix raises |
|---|---|---|---|
| `0.MINOR.PATCH` | MINOR | MINOR | PATCH |
| `1.0.0` and later | MAJOR | MINOR | PATCH |

So while the version is 0, a caller pins `0.MINOR` and may take any PATCH; from
1.0.0 it pins MAJOR. Every breaking change is listed under **Changed** or
**Removed** in [`../../CHANGELOG.md`](../../CHANGELOG.md), which is also the
release's notes. The procedure is
[`../cookbook/releasing.md`](../cookbook/releasing.md).
