---
kind: contract
---

# Report contract

**Kind:** `contract`

**Owns:** what `--report FILE` writes, how each number is computed, and what it
does not claim.
**Not:** the container ([`containers.md`](containers.md)) or the encoder APIs
([`library.md`](library.md)).

The report is `src/report.zig`, new code under the MIT licence. `FILE` may be
`-`, which writes this text to stdout. The `wrote` line and the alpha status
line go to stderr. `--csv -` in the same run also writes its row to stdout,
before the report. Anything else is a file the tool creates, refuses to alias
with its other inputs and outputs, and truncates only if it is a regular file.
For regular files, the report, sweep CSV, and unpacked PNG hold an exclusive
file lock from truncation through the write and any short-write rollback.
With the lock held, concurrent runs that open the same file write one
complete output at a time.
The tool warns and proceeds if the filesystem reports `FileLocksUnsupported`.

## What it holds

```
bc7enc report
  input      texture.png
  picture    128x64
  format     bc7, 1 level(s), 32 thread(s)
  payload    699 bytes (0.683 bits per texel)
  block data 8192 bytes, level 0

  channel      max      rmse      psnr
  r          1.000     0.312    58.214
  g          1.000     0.234    60.752
  b          1.000     0.500    54.151
  a          1.000     0.331    57.742
  rgb            -         -    58.063
  rgba           -         -    57.981

  psnr per bit   rgb  850600.8   rgba  849388.9

  bc7 modes 0:0 1:0 2:0 3:0 4:136 5:256 6:120 7:0
```

- **level 0 only.** The comparison is the encoded top level against the level
  the encoder was given, after `--flip-y` and `--alpha-from` have been applied,
  decoded through the same decoders `--unpack` uses. Lower mip levels are not
  reported.
- **`thread(s)`** is `--threads` after resolving 0. That value is the CPU
  count; any other value is printed as given, which can be above the cap the
  encoders apply (four times the CPU count, and the block count).
- **`payload`** is the deflate size of level 0's block bytes and the rate in
  bits per padded texel — the original counts every block as 16 texels, so a
  picture whose edge blocks are partial counts that padding too, and this does
  the same. The bytes come from this port's `std.compress.flate` at its default
  level, not from miniz, so this is this tool's number and not a byte-for-byte
  reproduction of the original's figure. It is the number to quote when
  comparing two of this tool's runs; compare across tools only with the same
  compressor.
- **`block data`** is level 0's raw block bytes: `ceil(w/4) * ceil(h/4)` times
  the format's block size.
- **The metrics** are `image_metrics`' error terms over RGBA8: per channel the
  largest absolute difference, the root mean squared error, and
  `10*log10(255^2 / mse)`, where a zero MSE prints `inf`. `rgb` pools the three
  colour channels' squared error into one MSE, and `rgba` pools all four, which
  is how the original's RGB and RGBA lines differ. When measured, an exact
  alpha channel reads `inf`.
- **A channel the format does not carry prints `-`**, as does any pooled row
  that includes a missing channel. BC1 RGB shows dashes for `a` and `rgba`.
  BC1 with punch-through alpha reports all four channels. BC4 reports `r`
  and BC5 reports `r` and `g`. Both show dashes for `b`, `a`, `rgb` and
  `rgba`. BC4 also shows a dash for `g`. These labels name the decoded
  channels. The report compares them with the source channels selected by
  `--bc4-channel` or `--bc5-channels`, in order. The original compares
  missing BC4 and BC5 channels against decoded zeros, which can produce
  single-digit PSNR even on a fine encode.
  The `psnr` tool rejects comparisons for missing BC4 and BC5 channels,
  including `--format bc4 --channel g`.
- **`psnr per bit`** is the original's derived figure, `psnr / bits_per_texel *
  10000`, quoted for the pooled RGB and RGBA figures against the rate above. It
  is quality against rate rather than either alone, which is why a picture that
  compresses very well reports a large number. A format with a channel subset
  gets one pooled figure labelled with the channels it covers. The labels are
  `rgb` for BC1 RGB, `r` for BC4 and `rg` for BC5.
- **The histogram** is BC7 only, and counts the mode of every block by the
  lowest set bit of its first byte. Other formats omit the line, because they
  have no mode field.

## Stable shape

The report is text a person reads and a program can parse, and its shape is
part of the command-line contract ([`cli.md`](cli.md)):

- It is lines. A blank line separates groups and carries nothing.
- Each other line is fields separated by runs of spaces, after leading spaces.
  The first field or fields are the line's key, from the table below; a parser
  matches the key and ignores a line whose key it does not know, because a
  release may add lines.
- A number is decimal with a `.`; a PSNR may be `inf`; a field that measures
  nothing is `-`.

| Key | Fields after the key |
|---|---|
| `bc7enc report` | none; always the first line |
| `input` | the input path, to the end of the line. ASCII control bytes are written as U+FFFD |
| `picture` | `WIDTHxHEIGHT` |
| `format` | the format name and a comma, the level count and `level(s),`, the worker count and `thread(s)` |
| `payload` | the deflate size, `bytes`, then `(RATE bits per texel)` |
| `block data` | the size, `bytes,`, `level 0` |
| `channel` | the column names `max rmse psnr`; a heading |
| `r`, `g`, `b`, `a` | max, RMSE, PSNR |
| `rgb`, `rgba` | `-`, `-`, PSNR |
| `psnr per bit` | pairs of a channel-set name and its figure |
| `bc7 modes` | eight `MODE:COUNT` fields, BC7 only |

`tools/cli-checks.sh` requires a BC7 report's keys to be exactly these, in this
order. Removing or renaming a key, or reordering a line's fields, is a breaking
change; the numbers are measurements and change when the bytes do.

## What it does not claim

- **No SSIM.** The original's `compute_ssim` sits behind `#define COMPUTE_SSIM
  (0)` in its `test.cpp`, so the shipped tool never prints an SSIM at all: there
  is no released behaviour to reproduce, and porting it would be porting dead
  code. If a build of the original with the macro at 1 becomes the reference,
  that is the trigger to port it, with its gaussian filter as the thing to
  match.
- **No verdict.** The numbers are measurements; the report says nothing about
  whether they are good.

## The lambda sweep

`--sweep LIST` is the original's `graph_mode` (`-GFILE`): it takes a listing
file of PNG paths, one per line with leading and trailing spaces, tabs and
carriage returns trimmed and blank lines skipped, so a CRLF listing reads the
same as an LF one. A leading UTF-8 or UTF-16 BOM is the file's encoding, not
part of the first path; anything else is taken as path bytes, with no Unicode
normalization. It base-encodes each picture once and runs RDO on a fresh copy
of those blocks for each of the fifteen lambdas the original sweeps — 0.01,
0.1, 0.25, 0.4, 0.5, 0.6, 0.75, 0.9, 1.0, 1.5, 2.0, 3.0, 4.0, 5.0, 6.0.
All sweep lambdas are positive, so BC7 uses the linear metric throughout,
as a single encode does at each of those lambdas. It writes the original's
`graph5.csv` shape:

```
lambda, avg_rate, avg_psnr,one.png Rate, one.png PSNR,...
0.010000,16.533333,18.950722,16.400000,20.057709,...
```

A picture name with a comma, quote, or line break is quoted. Quotes inside
the name are doubled, and ASCII control bytes are written as `\xNN` escapes.
Both column headers for a basename that starts with `=`, `+`, `-`, or `@`
get a leading backslash so spreadsheets treat them as text. The same rule
covers fullwidth forms and names with spaces before the marker.

`avg_rate` and `avg_psnr` are the means across the listing; each picture then
has its own rate and PSNR. The rate is the deflate bits per padded texel of
the payload, as in the report. The PSNR pools RGB or the channels the format
carries if it has fewer than three, using the report's source-channel
selection. A sweep is comparable with this tool's reports and with another
sweep. The original uses miniz for its rate. The CSV goes to `--report FILE`,
or to stdout when that is absent or `-`.

A sweep writes no container and takes no positional input: `--sweep` with an
input is `SweepTakesNoInput`, with `--unpack` or `-o` is
`SweepWritesNoContainer`, and with `--mips` or `--csv` is `SweepTakesNoMips` or
`SweepTakesNoCsv` — the last because the sweep's own CSV would compete with a
per-run row file. A listing with no picture in it names itself and exits 4
rather than reporting a bare error, because the usual cause is a wrong path or
a file of blank lines. Each picture is encoded at level 0 only; `--flip-y`,
`--alpha-from`, the preset, the encoder choice and `--threads` all apply as they
do to a single run.

## The per-run row

`--csv FILE` is the original's `-vFILE`: it appends one `lambda,rate,psnr`
line with six decimals, using the same rate and pooled figure
the sweep quotes — the colour channels when the format carries them, its own
channels otherwise. `--csv -` sends the row to stdout, where it is the whole
output unless `--report -` follows it with the report. The
[CLI contract](cli.md#calling-it) defines the order when a report also goes
to stdout. For a file, the tool reads the size and appends the row at that
offset under an exclusive lock. Concurrent runs that both observed size N
would otherwise write at N and lose one row.
A filesystem that reports `FileLocksUnsupported` still gets the row, with a
warning that concurrent runs sharing it may lose one. Rows from many runs
accumulate into one log. The row is written after the container and any
unpacked PNG, and before the report. It remains in the log if the report write
fails. A CSV path that aliases the input, alpha mask, container or unpacked PNG
is refused. The input and container
collisions are reported as `CsvIsInput` and `CsvIsOutput`, respectively.
When `--csv` and `--report` name the same file, the run exits 2 with
`ReportIsCsv`.

On a 5x4 BC1-or-BC7 picture the original's row and this tool's agree on the
lambda and the PSNR and differ only in the rate, by the ratio of miniz's deflate
to this port's: `1.000000,9.250000,21.576538` against
`1.000000,10.250000,21.576538` for the same 64-byte payload.

## Guarantees

- **No writer may name a file the run reads or writes.** Every output — the
  container, the unpacked PNG, the report, the CSV row file — is opened without
  truncation, its filesystem identity compared against every file the run has
  opened (input, alpha mask, and the earlier outputs), and refused by name:
  `ReportIsAlpha`, `CsvIsUnpack`, `ReportIsCsv`, `SweepIsListing`,
  `SweepIsImage`, `SweepIsMask`. The open handles identify symbolic links,
  hard links and aliased parent directories when the filesystem provides
  usable inodes. For an inode of 0, see the resolved-path fallback in the
  [library contract](library.md#support-modules). The tool checks all output
  files before writing to any of them. An alias refusal preserves existing
  file contents and may leave an empty file at a new output path.
- The sweep takes the same care: its listing and every picture and mask it reads
  are compared against the CSV it writes, which is created without truncation
  and emptied only after the check passes.
- Where locks are supported, regular unpack, report and sweep files are locked
  from truncation through writing and any short-write cleanup. Concurrent runs
  opening the same file, including through different links, write one complete
  replacement at a time. `FileLocksUnsupported` produces a warning and the
  write proceeds unlocked. Other lock failures leave the previous contents
  intact and exit 5.
- The report is written after the container (and the unpacked PNG, if asked
  for), so a report that fails to write never leaves a container that was not
  written; the run exits 5 naming the report path.
- `zig build test` covers the arithmetic against worked values — a known error
  and its PSNR, identical images measuring `inf`, the pooled RGB figure — the
  histogram's counts, and the deflate figure being smaller than its input.
  `tools/cli-checks.sh` covers the role collisions with a byte-identical copy of
  each file that a collision would have destroyed, `--report -` and a report
  file, and a sweep-versus-single-run check.
