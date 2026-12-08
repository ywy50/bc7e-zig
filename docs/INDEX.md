---
kind: index
---

# bc7enc (Zig) docs

**Kind:** `index`

**Owns:** the reading map and the catalog of every doc in this tree.
**Not:** the standing orders ([`../AGENTS.md`](../AGENTS.md)) or the port order
([`roadmaps/port.md`](roadmaps/port.md)).
**Doc tiers:** [`AGENTS.md`](AGENTS.md): one home per fact.

## How to read

1. [`roadmaps/port.md`](roadmaps/port.md) (`roadmap`): the six steps, in
   order, with what ends each one.
2. [`architecture/architecture.md`](architecture/architecture.md)
   (`architecture`): what the library and tool are made of, and where new
   work goes.
3. [`contracts/library.md`](contracts/library.md) (`contract`): the public
   Zig API and its guarantees.
4. [`contracts/formats.md`](contracts/formats.md) (`contract`): the block
   layout each encoder emits and each decoder accepts.
5. [`contracts/png-input.md`](contracts/png-input.md) (`contract`): which PNG
   files the tool reads and rejects, and what the optional unpacked PNG holds.
6. [`contracts/containers.md`](contracts/containers.md) (`contract`): the DDS
   and KTX2 files the tool writes.
7. [`contracts/report.md`](contracts/report.md) (`contract`): what `--report`
   writes, how each number is computed, and what it does not claim.
8. [`handoffs/README.md`](handoffs/README.md) (`handoff`): where each
   workstream stands, newest first; step 1's numbers are on its own page.
9. [`cookbook/README.md`](cookbook/README.md) (`cookbook`): build, test,
   benchmark, release.
10. [`primers/ispc.md`](primers/ispc.md) (`primer`): how to read the ISPC
    source this port starts from.
11. [`guards/encoders.md`](guards/encoders.md) (`guard`): what must hold when
    an encoder's bytes, parameters or defaults change.
12. [`tuning/encoders.md`](tuning/encoders.md) (`tuning`): which knob to turn
    for smaller files, speed, quality, or to match a target GPU.
13. [`reviews/port-review.md`](reviews/port-review.md) (`review`): how to audit
    this port when it is time to look for its defects again.

## Tiers

Each fact has one home. Elsewhere, link there.

| Tier | Home |
|---|---|
| Standing orders | [`../AGENTS.md`](../AGENTS.md) |
| Docs subtree orders | [`AGENTS.md`](AGENTS.md) |
| Composition map | [`architecture/architecture.md`](architecture/architecture.md) |
| What the library or the blocks must meet (`contract`) | `contracts/`, catalog below |
| How-tos | [`cookbook/README.md`](cookbook/README.md) |
| Procedures that are not a pin | [`primers/README.md`](primers/README.md) |
| Toolchain and upstream pins | [`migrations/README.md`](migrations/README.md) |
| Terms | [`glossary.md`](glossary.md) |
| Ordered plans | [`roadmaps/README.md`](roadmaps/README.md) |
| Where a workstream stands (`handoff`) | [`handoffs/README.md`](handoffs/README.md) |
| Why a choice was made (`decision`) | [`decisions/README.md`](decisions/README.md) |
| Retained evidence and measurements (`report`) | [`reports/README.md`](reports/README.md) |

## Catalog

### Hubs

| Doc | Owns |
|---|---|
| [`../AGENTS.md`](../AGENTS.md) | Standing orders: port fidelity, licences, roadmap order, toolchain, releases |
| [`../README.md`](../README.md) | Quick start, status, layout |
| [`AGENTS.md`](AGENTS.md) | Docs tier model and writing rules |
| [`INDEX.md`](INDEX.md) | This catalog |

### Pages

| Doc | Kind | Owns |
|---|---|---|
| [`reports/2026-11-17-verification.md`](reports/2026-11-17-verification.md) | `report` | What was verified before the first release: 23 pictures against the original, outside decoders and a graphics card, the Khronos validator, what the fuzz checks cover, and what was not verified |
| [`reports/2026-11-17-bc7e-speed.md`](reports/2026-11-17-bc7e-speed.md) | `report` | bc7e speed on an 8192x8192 picture before and after the vector work: the lock, the lane widths, the kernels, the mip chain, and the remaining gap to the original |
| [`reports/2026-11-16-review-9-fixes.md`](reports/2026-11-16-review-9-fixes.md) | `report` | Disposition of the ninth audit: the fixes, the two rejected proposals, and the reader-interop harness |
| [`reports/2026-12-07-port-review-2.md`](reports/2026-12-07-port-review-2.md) | `report` | BC7 reference recovery, release validation and checksum scope |
| [`reports/2026-12-07-port-review.md`](reports/2026-12-07-port-review.md) | `report` | December completeness audit, broken reference harness and 16-bit input parity |
| [`reports/2026-11-15-port-review-9.md`](reports/2026-11-15-port-review-9.md) | `report` | Ninth audit: full API/CLI inventory, package and CSV defects, omissions and evidence limits |
| [`reports/2026-11-15-port-review-8.md`](reports/2026-11-15-port-review-8.md) | `report` | Eighth audit: measurement file collisions, sweep metric divergence and image validation overflow |
| [`reports/2026-11-15-port-review-8-fixes.md`](reports/2026-11-15-port-review-8-fixes.md) | `report` | Disposition of the eighth audit's findings, with the reproductions and their refusals |
| [`architecture/README.md`](architecture/README.md) | `index` | The architecture folder's pages |
| [`architecture/architecture.md`](architecture/architecture.md) | `architecture` | Library modules, tool modules, data flow, where new work goes |
| [`THREAT_MODEL.md`](THREAT_MODEL.md) | `architecture` | Attack surface, trust boundaries, and the controls the code implements |
| [`contracts/README.md`](contracts/README.md) | `index` | The contracts folder's pages |
| [`contracts/library.md`](contracts/library.md) | `contract` | Public Zig surface: parameters, presets, metrics, threads, errors, weight policy |
| [`contracts/formats.md`](contracts/formats.md) | `contract` | BC1-BC7 block layout, row order, decode rules, invalid blocks |
| [`contracts/png-input.md`](contracts/png-input.md) | `contract` | PNG: reader acceptance and rejected cases, the optional unpacked RGBA writer |
| [`contracts/containers.md`](contracts/containers.md) | `contract` | DDS and KTX2 file layout, level order, alignment, validation |
| [`contracts/report.md`](contracts/report.md) | `contract` | `--report`: metrics, deflate size, mode histogram, its stable shape, and what is not claimed |
| [`contracts/cli.md`](contracts/cli.md) | `contract` | Calling the tool from a program: streams, exit codes, `--version`, what is stable, what a breaking change is and how the version shows it |
| [`cookbook/README.md`](cookbook/README.md) | `index` | The procedures: build, test, benchmark, release |
| [`cookbook/building.md`](cookbook/building.md) | `cookbook` | Build, format and docs checks |
| [`cookbook/testing.md`](cookbook/testing.md) | `cookbook` | Test layers and how to add a case |
| [`cookbook/benchmarking.md`](cookbook/benchmarking.md) | `cookbook` | Build the upstream reference, encode, compare, measure |
| [`cookbook/releasing.md`](cookbook/releasing.md) | `cookbook` | Cut and check a release |
| [`decisions/README.md`](decisions/README.md) | `index` | The decision records, in numerical order |
| [`decisions/0001-packaging-confidence.md`](decisions/0001-packaging-confidence.md) | `decision` | Release packaging as binary archives |
| [`decisions/0002-scalar-port-first.md`](decisions/0002-scalar-port-first.md) | `decision` | Scalar-per-block port before SIMD lanes |
| [`decisions/0003-exactness-target.md`](decisions/0003-exactness-target.md) | `decision` | Exactness is measured against scalar/SSE2, not AVX2 |
| [`decisions/0004-tool-inputs-containers.md`](decisions/0004-tool-inputs-containers.md) | `decision` | PNG in; DDS (DX10) and KTX2 out; opt-in linear-light mips |
| [`decisions/0005-docs-structure.md`](decisions/0005-docs-structure.md) | `decision` | The tiered docs model and the check that enforces it |
| [`decisions/0006-scope-remainder.md`](decisions/0006-scope-remainder.md) | `decision` | What stays unported (AVX2 lane bytes, hand-written SIMD, signed BC4/BC5, standalone decode), and which items were later ported |
| [`decisions/0007-rdo-composition.md`](decisions/0007-rdo-composition.md) | `decision` | The RDO primitives plus a written composition, not a port of the C++ result object |
| [`decisions/0008-bc7e-kernels.md`](decisions/0008-bc7e-kernels.md) | `decision` | bc7e compiled for x86-64-v2 and v3 beside the build's target, chosen at run time |
| [`decisions/0009-release-targets.md`](decisions/0009-release-targets.md) | `decision` | Five release archives cross-compiled on one runner, each run on its own system before publishing |
| [`glossary.md`](glossary.md) | `glossary` | BC7 mode, subset, partition, endpoint, p-bit, selector, RDO, ERT, and the labels this port uses |
| [`handoffs/README.md`](handoffs/README.md) | `index` | The workstream handoffs, newest first |
| [`handoffs/2026-11-15-step-1-bc7e.md`](handoffs/2026-11-15-step-1-bc7e.md) | `handoff` | Step 1 state and evidence |
| [`handoffs/2026-11-15-step-2-decoders.md`](handoffs/2026-11-15-step-2-decoders.md) | `handoff` | Step 2 state and evidence |
| [`handoffs/2026-11-15-step-3-tool.md`](handoffs/2026-11-15-step-3-tool.md) | `handoff` | Step 3 state: PNG, mips, DDS and KTX2 done |
| [`handoffs/2026-11-15-step-4-rgbcx.md`](handoffs/2026-11-15-step-4-rgbcx.md) | `handoff` | Step 4 state: BC1/BC3/BC4/BC5 done and exact |
| [`handoffs/2026-11-15-step-5-scalar-bc7.md`](handoffs/2026-11-15-step-5-scalar-bc7.md) | `handoff` | Step 5 state: scalar BC7 exact, reduced entropy measured |
| [`handoffs/2026-11-15-step-6-rdo.md`](handoffs/2026-11-15-step-6-rdo.md) | `handoff` | Step 6 state: RDO exact, measurements recorded |
| [`handoffs/2026-11-15-review-fixes-decoders.md`](handoffs/2026-11-15-review-fixes-decoders.md) | `handoff` | Review fixes state; the second BC7 decoder and its differential fixtures |
| [`handoffs/2026-11-15-tool-parity-and-docs.md`](handoffs/2026-11-15-tool-parity-and-docs.md) | `handoff` | Tool options, parameter bounds, the docs gate and the evidence at that point |
| [`handoffs/2026-11-17-speed-releases-trust.md`](handoffs/2026-11-17-speed-releases-trust.md) | `handoff` | Newest handoff: bc7e three times faster with the same bytes, five-archive releases, the command-line contract, the 23-picture verification, and the decisions left to the owner |
| [`handoffs/2026-11-16-post-review-9-hardening.md`](handoffs/2026-11-16-post-review-9-hardening.md) | `handoff` | The ninth audit closed, container-reader hardening, package consumption, allocation-failure paths and what CI still owes |
| [`handoffs/2026-11-15-module-audits-and-ci.md`](handoffs/2026-11-15-module-audits-and-ci.md) | `handoff` | Five module audits, the docs audit, the missing options, the reliability fixes and the CI differential job |
| [`handoffs/2026-11-15-hardening-after-review-5.md`](handoffs/2026-11-15-hardening-after-review-5.md) | `handoff` | The post-audit defect fixes and the random sweeps |
| [`migrations/README.md`](migrations/README.md) | `index` | The pin pages |
| [`migrations/0001-upstream-pin.md`](migrations/0001-upstream-pin.md) | `migration` | The upstream commit and the toolchain |
| [`primers/README.md`](primers/README.md) | `index` | The primers |
| [`primers/ispc.md`](primers/ispc.md) | `primer` | Read ISPC: uniform/varying, foreach, programCount, masks |
| [`roadmaps/README.md`](roadmaps/README.md) | `index` | The roadmaps |
| [`roadmaps/port.md`](roadmaps/port.md) | `roadmap` | The six steps and their exit tests |
| [`tuning/README.md`](tuning/README.md) | `index` | The tuning pages |
| [`tuning/encoders.md`](tuning/encoders.md) | `tuning` | Every encoder and RDO knob by goal, with shipped values |
| [`guards/README.md`](guards/README.md) | `index` | The guards, each binding a named thing to the rules it must keep |
| [`guards/encoders.md`](guards/encoders.md) | `guard` | What must hold when an encoder changes, with each rule's owner |
| [`guards/tool-and-containers.md`](guards/tool-and-containers.md) | `guard` | What must hold when the tool's input, mips or container writers change |
| [`guards/decoders.md`](guards/decoders.md) | `guard` | What must hold when a block decoder changes |
| [`reviews/README.md`](reviews/README.md) | `index` | The reusable review prompts |
| [`reviews/port-review.md`](reviews/port-review.md) | `review` | How to audit this port: what to read, run, probe, and where the report goes |
| [`reports/README.md`](reports/README.md) | `index` | Where measurements are retained |
| [`reports/2026-11-15-port-review.md`](reports/2026-11-15-port-review.md) | `report` | Port completeness audit, defects, missing surface and verification limits |
| [`reports/2026-11-15-port-review-fixes.md`](reports/2026-11-15-port-review-fixes.md) | `report` | Disposition of the audit's findings, later defects, and the tests that hold them |
| [`reports/2026-11-15-port-review-2.md`](reports/2026-11-15-port-review-2.md) | `report` | Second audit: ERT colour-weight overflow, DDS level-size bound, PNG ordering and chunk names |
| [`reports/2026-11-15-port-review-2-fixes.md`](reports/2026-11-15-port-review-2-fixes.md) | `report` | Disposition of the second audit's three findings, plus the traps found while fixing them |
| [`reports/2026-11-15-port-review-3.md`](reports/2026-11-15-port-review-3.md) | `report` | Third audit: scalar mode-error scaling crash and the ERT weight-sum parity deviation |
| [`reports/2026-11-15-port-review-3-fixes.md`](reports/2026-11-15-port-review-3-fixes.md) | `report` | Disposition of the third audit's two findings |
| [`reports/2026-11-15-port-review-4.md`](reports/2026-11-15-port-review-4.md) | `report` | Fourth audit at e058a6c: no new confirmed findings and fresh verification |
| [`reports/2026-11-15-bc45-mode-flags.md`](reports/2026-11-15-bc45-mode-flags.md) | `report` | The BC4 mode flags carried each other's values, the fixtures now cover each order, and the tool exposes the search |
| [`reports/2026-11-15-rdo-perceptual-metric.md`](reports/2026-11-15-rdo-perceptual-metric.md) | `report` | RDO must clear BC7's perceptual metric, as upstream's encoder initialiser does |
| [`reports/2026-11-15-reduced-entropy-wiring.md`](reports/2026-11-15-reduced-entropy-wiring.md) | `report` | The tool's reduced-entropy path passed a live has-alpha flag and overrode the filterbank-off setting |
| [`reports/2026-11-15-port-review-5.md`](reports/2026-11-15-port-review-5.md) | `report` | Fifth audit: unoptimised library tests, PSNR format variants, 32-bit bounds, stale mip decision |
| [`reports/2026-11-15-port-review-5-fixes.md`](reports/2026-11-15-port-review-5-fixes.md) | `report` | Disposition of the fifth audit's four findings |
| [`reports/2026-11-15-bc7e-fidelity.md`](reports/2026-11-15-bc7e-fidelity.md) | `report` | Three bc7e divergences from the ISPC file — the mode 7 table's running minimum, the wrapped alpha term, the missing mode 6 fallback — and why the first could not be measured in output |
| [`reports/2026-11-15-contract-drift.md`](reports/2026-11-15-contract-drift.md) | `report` | Six contract and tuning claims that contradicted the code, all of them page errors, and the rule added so a claim names its check |
| [`reports/2026-11-15-coverage-audit.md`](reports/2026-11-15-coverage-audit.md) | `report` | Upstream's flag and library surface against this port: what it found missing, and what upstream does not ship |
| [`reports/2026-11-15-full-matrix-verification.md`](reports/2026-11-15-full-matrix-verification.md) | `report` | Every check command run in one pass on one tree, with the limits of what the matrix reaches |
| [`reports/2026-11-15-random-differential-sweep.md`](reports/2026-11-15-random-differential-sweep.md) | `report` | Seeded random images against the reference over the shipped option surface, no mismatch |
| [`reports/2026-11-15-psnr-level-header-overflow.md`](reports/2026-11-15-psnr-level-header-overflow.md) | `report` | A crafted DDS header overflowed the new psnr level walk; the parsers now bound dimensions |
| [`reports/2026-11-15-port-review-6.md`](reports/2026-11-15-port-review-6.md) | `report` | Sixth audit: file aliases, the ERT scale overflow, PNG chunk bounds, KTX2 parser scope |
| [`reports/2026-11-15-port-review-6-fixes.md`](reports/2026-11-15-port-review-6-fixes.md) | `report` | Disposition of the sixth audit's four findings |
| [`reports/2026-11-15-port-review-7.md`](reports/2026-11-15-port-review-7.md) | `report` | Seventh audit: long-path status failure, empty-image mip crash, a stale comment |
| [`reports/2026-11-15-port-review-7-fixes.md`](reports/2026-11-15-port-review-7-fixes.md) | `report` | Disposition of the seventh audit's findings |
| [`reports/2026-11-15-benchmark-recheck.md`](reports/2026-11-15-benchmark-recheck.md) | `report` | Current timing table against the ISPC builds, and the corrected speed claim |
| [`reports/2026-11-15-step-1-bc7e.md`](reports/2026-11-15-step-1-bc7e.md) | `report` | Step 1 exactness, quality and timing |
