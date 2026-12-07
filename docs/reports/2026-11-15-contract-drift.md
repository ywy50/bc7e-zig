---
kind: report
---

# Contract pages that drifted from the code

**Kind:** `report`

## What was audited

Every concrete claim in `docs/contracts/` (layouts, defaults, ranges, counts,
error names, exit codes), `docs/tuning/encoders.md`, `docs/guards/` and
`docs/architecture/architecture.md`, checked against the modules they describe
and against the vendored C++ where the claim is about upstream behaviour. This
was a follow-up to the BC3 layout error found by the `rgbcx.zig` review.

## Findings

Six claims were wrong, and all six were wrong on the page rather than in the
code:

| Page | Claim | What the code does |
|---|---|---|
| `contracts/formats.md` | BC1's interpolants are palette entries 1 and 2 | entries 2 and 3; entry 1 is `colour1` |
| `contracts/formats.md` | modes 4 and 5 both carry a 2-bit rotation and a 1-bit index selection | mode 5 has no index-selection bit |
| `contracts/formats.md` | a BC7 block is invalid if its mode has 15 leading zero bits, or its partition index is out of range | only a zero first byte is invalid; the partition field is always exactly as wide as the mode's count, so the second case cannot arise |
| `contracts/library.md` | the 1,024-block decoder fixture covers both index-selection values of modes 4 and 5 | the generator sets that bit for mode 4 only |
| `architecture/architecture.md` | RDO scores BC1 with the ideal decode | it scores with `Bc1Settings.approx`, which the tool fills from `--bc1-approx` |
| `tuning/encoders.md` | the perceptual flag's code home is "`--metric`" | there is no `--metric`; the flags are `--perceptual` and `--linear` |

The first three would each have produced a wrong implementation if followed:
an overwritten `colour1`, a mode-5 reader one bit out of step through the whole
block, and a validity check that never fires while the parenthetical would have
admitted a zero-first-byte block.

`contracts/containers.md`, `contracts/png-input.md` and the three `guards/`
pages held up, as did every other row of `tuning/encoders.md`.

## Why it happened

`zig build docs-check` verifies structure — kinds, links, catalog rows, code
spans that name real files — and cannot see a fact. The two contract pages also
carried a rule that made the drift look safe: "where this page and the code
disagree, the code is wrong". Every error found here was on the page, and that
rule would have had a reader change working code to match it.

Both rules are replaced with one that a disagreement is a defect in one of
them, decided by the tests, and [`AGENTS.md`](../AGENTS.md) now requires a
checked claim to name its check. That is the part that scales: a layout claim
next to the test that pins it is auditable, and a claim with no test is visible
as such.

## Limits

This audit read claims against source; it did not run the out-of-tree harnesses,
so numbers attributed to ImageMagick, `ktx validate` and PSNR sweeps were taken
as recorded. A future audit should re-run those rather than re-read them.
