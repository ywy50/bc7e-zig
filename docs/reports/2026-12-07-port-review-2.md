---
kind: report
---

# Port completeness review, second run on 7 December 2026

**Kind:** `report`

The BC7 reference harness works again. All 56 preset/metric/image comparisons matched the SSE2 oracle. This audit found three defects in release tooling. Two let malformed release notes pass validation. The third lets unrelated archives enter the release checksum manifest. The reported BC7 Debug abort remains open.

Reviewed revision: `f92fb8e10c290f13c746d0020abc702c40c2a650`. The host was Linux x86-64 with Zig 0.17.1. Comparisons used the existing local SSE2 reference for upstream pin `b9438627eef73a1157e84201b6fa6eb2ffd6d9f0`. The reference was not rebuilt during this run.

## Findings

| Priority | Finding | Consequence |
|---|---|---|
| Medium | Changelog validation accepts a trailing period in a release version | A green preflight can precede a tag workflow that cannot find its notes |
| Medium | The consolidated checksum file includes unrelated archives in the output directory | A reused packaging directory can produce a manifest that lists files outside the intended release |
| Low | Changelog validation accepts nonexistent calendar dates | A release can pass the guard with an impossible publication date |

**Version parsing.** An isolated changelog with a released section named `[0.1.0.]`, a valid date, a Fixed entry and matching link definitions passed against the project's `0.1.0` manifest. The executable printed zero problems. In `tools/changelog-check.zig`, `parseVersion` consumes the final delimiter and then sees an empty remainder, just as it would after a valid third component. The tag workflow looks for a closing bracket immediately after the version. Require exactly two separators and test the malformed heading against the tag's spelling.

**Checksum scope.** I placed an empty `old.zip` in a fresh output directory and ran `tools/dist.sh x86_64-linux` with that directory as its destination. Packaging succeeded. The manifest contained both the newly built Linux archive and the digest of the empty ZIP. The final directory scan in `tools/dist.sh` hashes every matching ZIP or tarball it finds. A clean directory avoids this trigger. Construct the manifest from the intended release inventory and test a reused directory containing an unrelated archive and an older target archive.

**Calendar validation.** With a correctly spelled `[0.1.0]` heading and date `2026-02-30`, the same checker again printed zero problems. Its `parseDate` checks month 1–12 and day 1–31 independently. Validate month length and leap years. February 28/29 across leap and ordinary years and April 30/31 are useful boundary cases.

## Disposition of the preceding audit

- **BC7 harness failure closed.** The thread check now derives block count from the packed output length. A one-block RGBA input requesting two workers exited 1 with the expected diagnostic. The normal test target also compiles the raw tools. The upstream matrix ran to completion.
- **16-bit PNG conversion is an intentional accuracy improvement.** Rounding gives a maximum error of 0.498 of an 8-bit step, versus 0.992 when taking the high byte. The previously measured 448 differing BC7 bytes on the 64×64 gradient are an expected consequence. The sample-error measurements and input rule are in the [PNG contract](../contracts/png-input.md).
- **Debug abort still lacks a reproducer.** Both Debug BC7 engines encoded the committed mixed-alpha 128×64 fixture with four requested workers, mipmaps, lambda 1 and unpacking. Both wrote eight levels and decoded level zero successfully. That fixture is below the parallel ERT threshold. A failing input or application stack frame is still needed to identify the reported crash.
- **Historical finding count corrected.** The November verification report now enumerates four findings consistently.

## Verification on this revision

| Operation | Outcome |
|---|---|
| Repository format, docs and changelog targets | Passed on the repository's own files |
| Debug and ReleaseFast unit targets | Both succeeded, 18/18 build steps each. Zig reused cached unit results |
| ReleaseSafe executable and Linux x86-64 archive | Built successfully |
| CLI and PSNR integration scripts | 106 CLI and 18 PSNR cases passed |
| Standard bc7e upstream check | Four fixtures × seven presets × two metrics, 56 exact matches |
| BC1/3/4/5 options, scalar BC7, RDO | 22, 5 and 24 comparisons respectively, zero failures |
| Raw decoder comparison | Seed 20261207, 16,384 blocks per format/variant, 11 comparisons passed |
| PNG reader comparison | 33 files matched ImageMagick |
| Random-image comparison | One round of the option sweep, zero failures |
| Khronos KTX 4.4.2 | Container validation and external-writer reader comparisons both passed |
| Package and external consumer | Whitelisted tree built and tested. An external consumer encoded the expected block |

The primary comparison commands were `tools/compare.sh`, `tools/compare-bc45.sh`, `tools/compare-scalar.sh`, `tools/compare-rdo.sh`, `tools/compare-decode.sh 16384 20261207`, `tools/compare-png.sh` and `tools/fuzz-compare.sh 1`. Passing the repository changelog check and accepting the two malformed examples are compatible observations. The first exercises today's valid file, while the examples exercise rejection behavior.

## Remaining surface and evidence

| Area | Current boundary |
|---|---|
| Encoder and decoder parity | The tested BC1/3/4/5/7 paths matched their named oracles. Custom field combinations, all possible blocks and other CPU dispatch paths exceed this sample. SSE2 supplies the bc7e byte target. |
| Library integration | Six strided BC4/5 entry points are implemented. Retaining pre-RDO blocks requires a caller-owned copy. There is no drop-in stateful C++ encoder object or installed C ABI facade. |
| CLI and formats | Original quiet behavior, option spellings and default side effects differ. DDS writing uses DX10. The PSNR reader also accepts supported legacy DDS formats. General container-to-PNG conversion, signed BC4/5, BC6H, array/cube/volume textures and KTX2 supercompression remain outside the shipped encoder surface. |
| Measurement | Reports, sweeps, CSV and quality metrics exist. Deflate sizes depend on the selected compressor. The 16-bit PNG conversion remains a deliberate difference. This run produced no new performance or peak-memory baseline. |
| Interoperability | No fresh independent hardware decode, native Windows/macOS/ARM64 execution or tagged release took place in this run. A configured workflow establishes intended coverage. Successful artifacts and execution logs establish delivery. |
| Robustness | Direct evidence for the reported crash, broad custom-parameter coverage and fault-injection coverage for allocation, worker creation and concurrent filesystem operations remain outstanding. |

The [preceding audit](2026-12-07-port-review.md) records the end-to-end payload measurements and platform boundaries. The [option-by-option inventory](2026-11-15-port-review-9.md) and [subsequent API fixes](2026-11-16-review-9-fixes.md) give the individual upstream mappings. The three release-tool findings above are the new actionable defects from this run.
