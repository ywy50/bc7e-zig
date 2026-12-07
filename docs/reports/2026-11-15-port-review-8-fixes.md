---
kind: report
---

# Port review 8: dispositions

**Kind:** `report`

Dispositions for [`2026-11-15-port-review-8.md`](2026-11-15-port-review-8.md),
which reviewed `b0f214d`. All three findings were confirmed and fixed in
`2a4581c`.

## D01 — measurement writers could destroy the run's own files. Fixed.

Confirmed exactly as reported, with three destructive successes:

| Case | Before | After |
|---|---|---|
| `--alpha-from mask.png --report mask.png` | the mask became the report text | `ReportIsAlpha`, mask byte-identical |
| `--unpack unpack.png --csv unpack.png` | a CSV row was appended after the PNG's `IEND` | `CsvIsUnpack`, the PNG byte-identical |
| `--sweep listing --report <listed picture>` | the picture became the CSV header | `SweepIsImage`, the picture byte-identical |

The fix is the centralization the review asked for. Every file the run opens is
recorded with its role and identity; every writer is created *without*
truncation, its identity compared against all of them through one helper, and
only then emptied. That covers the pairs the audit lists and the ones it found
by inspection: `ReportIsAlpha`, `CsvIsAlpha`, `ReportIsCsv`, `CsvIsUnpack`,
`SweepIsListing`, `SweepIsImage`, `SweepIsMask` join the existing
`InputIsOutput`, `UnpackIsOutput`, `AlphaIsUnpack` and the `Csv*`/`Report*`
names, so every documented message is unchanged. The sweep now reads its
listing through a handle and records each picture's and each mask's identity,
where before it wrote its CSV with `truncate = true` and no checks at all.

The review's second request — defined semantics for a refusal that used to
happen after other outputs were written — is met by opening and checking all
four writers before any content is written: a refused run leaves every existing
file byte-identical and writes nothing, and may leave an empty file where a
named output did not exist. That last sentence is on the contract page rather
than left implicit. `cli-checks.sh` gained six cases, each followed by `cmp`
against a copy of the file the collision would have destroyed.

## D02 — a perceptual sweep measured a different encode. Fixed.

Reproduced at the review's numbers: on the 128x64 picture at preset ultrafast,
perceptual, lambda 1, the single run reported `0.745117` bits per texel and
`50.963816` dB while the sweep's row reported `0.710938` and `50.064766`. The
cause was as diagnosed: `runSweep` built its encoder parameters once from
`options.metric`, while a single run — and upstream's `init_encoder_params` —
forces the BC7 base encoder to linear whenever the lambda is positive. The
parameters are now built per lambda with the effective metric, so the row reads
`0.745117` and `50.963816`, identical to the single run; the sweep also stores
`f64` rather than `f32` so the last printed digit matches instead of differing
by 2e-6. A `cli-checks` case compares the two rows and fails if they differ,
which is the check the review asked for and the one the CSV shape tests could
not provide.

## D03 — image validation multiplied before checking. Fixed.

Confirmed by direct construction: `generateMips` with width `maxInt(usize)`,
height 2 and an empty buffer aborted on the multiplication. `flipVertically` and
`applyAlphaFrom` had the same pattern. All three now go through a checked
`pixelCount` helper and return `LengthMismatch`; a test drives dimensions past
`usize`'s range at all three sites.

## Verification

| Command | Result |
|---|---|
| `zig build test` (Debug, `ReleaseFast`, `ReleaseSafe`) | 128 tests pass |
| `zig build docs-check` | 86 pages, 0 problems |
| `zig fmt --check build.zig build.zig.zon src tools` | pass |
| `tools/cli-checks.sh` | `failures=0`, including the six role cases, the sweep-versus-single comparison and every earlier case |
| `tools/compare-rdo.sh`, `tools/fuzz-compare.sh` | `failures=0` |
| The three D01 reproductions, the D02 comparison, the D03 descriptor | refuse or match as above |

## Limits

The review's open items are unchanged by this disposition: Windows and macOS
have never run the suite, and the container harness's sRGB cases for BC4/BC5
test option handling rather than a format that does not exist. The aliasing
checks compare identities of files the run opened; a file replaced on disk
between the check and the write is outside what handle identities can promise.
