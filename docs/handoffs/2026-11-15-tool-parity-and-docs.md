---
kind: handoff
---

# 2026-11-15: tool parity, parameter bounds and the docs gate

**Kind:** `handoff`

## State

The port is complete for the six roadmap steps, and this stream closed the
gaps between the ported library and what upstream's tool actually exposes,
plus the boundary behaviour of the public parameters. It is the newest
handoff; the six step pages and the review-fixes page remain the evidence for
their own work.

## What the tool gained

| Option | Does | Matches |
|---|---|---|
| `--bc1-approx ideal\|ideal_round4\|nvidia\|amd` | selects the BC1 decode for rgbcx's tables **and** for RDO's trial scoring | upstream `-n`, `-m`, `-r` and `m_bc1_mode` |
| `--flip-y` | reverses the source rows before encoding | upstream `-y` |
| `--bc4-channel N` | BC4 reads channel 0..3 | upstream `-X` |
| `--bc5-channels A,B` | BC5 reads two channels | upstream `-X`/`-Y` |
| `.ktx2` inference only | a `.ktx` name means KTX1 and is left to DDS | — |

`psnr` now reads level 0 from the tool's DX10 DDS and KTX2 output instead of a
`tail -c +149` payload, checks the declared format and dimensions, and refuses
a level index that points past the file without adding its offset.

## What the library gained

- `ert.Bc1Settings.approx`: the BC1 decode RDO scores with; BC3's colour half
  uses it too, as upstream's `m_bc1_mode` does.
- Totality where upstream is undefined: the mode-error weights and
  `pbit1_weight` go through `scaledError`/`neutralWeight`, `low_frequency_partition_weight`
  has a neutral fallback, the uber window is capped, `encodeBc4Hq`'s radius is
  clamped, and bc7e's partition requests and alpha weight multiply cannot
  trap. The rationale and the traps are in
  [`../reports/2026-11-15-port-review-3-fixes.md`](../reports/2026-11-15-port-review-3-fixes.md).
- Where upstream is *defined*, it is still matched: ERT's colour-weight sum
  wraps in `u32`, the BC4/BC5 encoders read the channels asked for while RDO
  keeps scoring red and red/green, and the KTX2 transfer field follows the
  declared format.
- Every field of `bc7e_compress_block_params` and
  `bc7enc_compress_block_params` has a counterpart in the Zig structs; the
  audit compared them one by one and found no missing knob. The behaviour of
  the ones that trap or wrap is in the review-3 fixes report.
- `dds.parseHeader` and `ktx2.parseHeader` reject a header whose format,
  dimensions, level count, face count, compression or DFD placement a reader
  cannot use.

## Docs

`zig build docs-check` now enforces the tree's structure in CI: a metadata
block per page, a `TEMPLATE.md` with a `declares:` key per kind folder, an
index per folder, registration in the catalog, resolving links, and no prose
pointer at a local-only path. It caught a catalog that had lost twenty rows.
The `reviews/` tier exists with [`../reviews/port-review.md`](../reviews/port-review.md),
and [`../guards/encoders.md`](../guards/encoders.md) gathers every encoder rule
with a link to its owner, so a change to those files starts from the rules
rather than rediscovering them.
[decision 0005](../decisions/0005-docs-structure.md) records the model.

## Evidence

- 75 tests; `zig build test` in Debug, ReleaseSafe, ReleaseFast and
  ReleaseSmall.
- `tools/compare.sh` 56 of 56 against the SSE2 reference; `tools/compare-rdo.sh`
  ten of ten per image, including all three non-default BC1 approximations
  and the BC4/BC5 channel options against upstream's `-n`/`-r`/`-m` and
  `-X`/`-Y`; `tools/cli-checks.sh`
  twenty-one cases.
- ERT: 19 fixtures, 9,216 blocks, including two NVIDIA-approximation cases.
- bc7e: the seven presets and both metrics on four images, plus four non-preset
  fields pinned against the ISPC object and five it ignores held to the preset's
  bytes.
- rgbcx: banked-channel fixtures for BC4 from green and BC5 from blue/alpha,
  both byte-identical to the CLI's output.
- PNG: fourteen decodable fixtures including Adam7 at 1, 4, 8 and 16 bits, every
  one of them confirmed against ImageMagick's decode.
- KTX2: `ktx validate` passes for BC1/3/4/5/7, plain and mips with sRGB, and for
  the channel-selected BC4/BC5 files.
- The fourth audit ([report](../reports/2026-11-15-port-review-4.md)) found no
  defect and verified both third-review findings resolved. Its table was
  re-run here and passed, and the one limit it recorded — no Khronos `ktx`
  tool in that session — is closed: all fifteen KTX2 files (five formats, plain
  / mips with sRGB / RDO) validate with KTX-Software 4.4.2, and ImageMagick's
  DDS decode still matches `psnr` at `max=0` on BC1, BC3, BC5 and BC7.
- The whole gate was run end to end after the last change: the formatter, the
  docs check and its own self-test, 76 tests, `tools/compare.sh` (56 of 56),
  `tools/compare-rdo.sh` (eight per image), 22 CLI checks, the KTX validation
  matrix (five formats, plain, mips with sRGB and RDO), ImageMagick's DDS
  decode agreeing with `psnr` on BC1/BC3/BC5/BC7 (`max=0`), and the release
  tarball.
- The docs checker's own rules are tested by `tools/docs-check-test.sh` against
  a temporary tree, nine cases including a catalog row with the wrong kind, a
  page linked but not catalogued, and a command writing under `/tmp` where
  prose pointing there is not.
- Every fixture script regenerates its files byte-identically; the measured
  reduced-entropy and RDO numbers reproduce.

## Open

- The unported surface is settled in [decision 0006](../decisions/0006-scope-remainder.md),
  one row per item with the reason and the trigger that would reopen it. The
  three upstream tool options remain recorded here for the reading order:
  `-o` (write beside the source) is already the default, so there is nothing to
  switch. `-g` (skip the unpacked PNG) suppresses an output this tool never
  writes. `-apng_filename` (alpha from a second PNG) is advertised in the
  pinned `test.cpp` usage text but has no implementation there, so there is
  nothing to port; it would need a design of its own if it is wanted.
- The non-preset fields of `bc7e.Params` — the rotation and index masks, the
  uber-1 mask, `pbit_search`, `refinement_passes`, `max_partitions_mode` and the
  opaque/alpha settings — have no upstream oracle yet: only the seven presets
  are compared.
- The non-preset parameter oracle exists: `tools/bc7e-params-probe.cpp` links
  the ISPC object, `tools/make-bc7e-param-fixtures.sh` writes four fixtures, and
  a test requires the port to match them. The four are the fields the reference
  honours at the slowest preset on this content — the mode 4/5 rotation masks,
  the mode 4 index mask, `alpha_settings.use_mode4` and
  `mode67_error_weight_mul`.
- Two lessons from getting there are worth keeping. `bc7e_compress_blocks`
  wants each block's 16 texels gathered; feeding the image's linear pixel
  stream encodes the wrong pixels after the first row segment, and the same
  mistake in the test looked like a port divergence. The script therefore
  checks the unchanged preset against the committed p6 fixture before writing
  anything.
- Several fields are inert at the slowest preset on this content, in **both**
  implementations: setting `max_partitions_mode` (to 8, or to 1 for every mode),
  `refinement_passes`, `uber1_mask`, `pbit_search`, an opaque `use_mode` flag or
  a `_to_try` count leaves the reference's and the port's output bit-identical
  to the preset's. The test asserts that equality rather than writing a
  duplicate fixture: upstream wins, so a change that makes the port honour one
  of them on this content is a failure, not an improvement.
- An earlier revision of this note claimed the port diverged on four fields.
  That was wrong: the comparison used fixtures written by the probe while it
  still had the pixel-gather bug. With the gather fixed, the reference and the
  port agree byte for byte on all four honoured fields and on the unchanged
  preset.
- BC4/BC5 signed decoding, SIMD lanes, concurrent rgbcx re-initialisation and
  parallel ERT remain the recorded scope choices.
- The CMake build of upstream differs from the pinned AVX2 build in a
  different set of blocks (34 of 56 against 25); the benchmarking cookbook says
  which build a number may come from.

## Next

Run [`../reviews/port-review.md`](../reviews/port-review.md) when the next
audit is due; it names the commands, the defect classes and the report shape.
