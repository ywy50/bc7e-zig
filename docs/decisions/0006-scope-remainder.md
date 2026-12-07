---
kind: decision
status: Decided
---

# 0006: What of the original stays unported

**Kind:** `decision`

## Question

A set of things the original has or could do are still not in this port: SIMD
lanes that match the AVX2 build, hand-written SIMD for the scalar paths,
signed BC4/BC5 decoding, and a standalone container-to-PNG decode mode.
Parallel ERT, the parallel BC1-BC5 base encode, the original's quality and
size reporting, and `-apng_filename` (now `--alpha-from`) were on this list
and are implemented; each row records that. Each item has been mentioned in a
handoff or is visible in the original's source. Should any of the rest be
implemented?

## Options

1. **Implement them all** to be as complete as the original.
2. **Leave them out, with the reason and a reopen trigger recorded per item.**
3. **Implement only when a measurement or a user need asks for one.**

## Decision

Option 3, recorded as Option 2 for each item until something asks for it:

| Item | Why not now | Reopens if |
|---|---|---|
| Matching AVX2 lane for lane | The exactness target is the scalar/SSE2 build on purpose ([decision 0003](0003-exactness-target.md)): `cif` on varying values makes the bytes an artefact of lane packing, and reproducing them would copy a bug. The pre-kernel all-core gap was roughly 1.5-2.2x the AVX2 build ([benchmark re-check](../reports/2026-11-15-benchmark-recheck.md)). After the kernels in [decision 0008](0008-bc7e-kernels.md), the slowest preset on the 8192 picture is level with that build on one thread and faster on 32 ([speed report](../reports/2026-11-17-bc7e-speed.md): 8.00 s whole run against 11.96 s). | A caller needs the AVX2 lane-packing bytes. That is a lane-parallel encoder, not a change to the scalar oracle. |
| Hand-written SIMD for the scalar paths | The encode-time gap was measured and closed by compiling the 16-lane source per x86-64 level ([decision 0008](0008-bc7e-kernels.md)), which keeps one algorithm and the same bytes. There is no hand-written SIMD in the tree. | A profile shows a hot loop the compiler still does not vectorise, and a hand-written version can keep the golden digests. |
| Signed BC4/BC5 decoding | rgbcx neither encodes nor decodes it in the pinned source; a decoder would have no upstream oracle and no encoder to test against. | A caller needs `BC4_SNORM`/`BC5_SNORM`; then the oracle is the Khronos reference decode, not rgbcx. |
| Parallel ERT | **Reopened and implemented.** The reason it was closed — bytes depending on the thread count — is upstream's own behaviour, and a port that claims upstream's output has to reproduce it. `Settings.multithreading` (on by default, upstream's `m_rdo_multithreading`) splits a level at 4096 blocks into `Settings.threads` ranges, capped at 128 as [the library contract](../contracts/library.md) states, with upstream's exact boundaries, and `--rdo-sequential` is upstream's `-zt`. Committed 256×256 payloads at 1 and 4 threads pin BC7, BC1, BC3, BC4 and BC5 against the reference. | Nothing; it is upstream's behaviour, and `--rdo-sequential` keeps the reproducible pass available. |
| Parallel BC1-BC5 base encoding | **Reopened and implemented.** The base encode did dominate once measured: on a 512×512 image at level 18 in a `ReleaseSafe` build, one thread took 436 ms for BC1, 425 ms BC3, 126 ms BC4 and 223 ms BC5, while BC7 took 1106 ms and BC7 with RDO 22 s. The tool now splits BC1-BC5 blocks over `--threads` with the same worker pattern as BC7. That split does not change the block bytes, so a DDS written without RDO is identical at every thread count; with RDO the file can still change, as the parallel ERT row records. | Nothing; a block split changes no bytes. |
| `-o` (write beside the source) | Already the default output location. | Never: the behaviour exists. |
| `-g` (skip the unpacked PNG) | There is no unpacked PNG by default to suppress; `--unpack FILE` writes one only when asked. | A caller wants the unpacked PNG beside the container by default, which would also need a way to turn it off. |
| The original's quality and size reporting: PSNR, max error and RMSE per channel, deflate size and bits per texel, the BC7 mode histogram, the lambda-sweep `graph5.csv` mode, and the per-run `-v` row | **Reopened and implemented** as `--report FILE`, `--sweep LIST` and `--csv FILE`. The report writes the per-channel and pooled figures, the deflate size and the histogram; the sweep writes the CSV shape with the same fifteen lambdas; the row appends `lambda,rate,psnr` per run. Both rates divide by the block-padded texel count and both use this port's zlib rather than miniz, so the PSNR matches the original's exactly and the rate differs by the compressor. SSIM is not ported because the original's `test.cpp` ships with `#define COMPUTE_SSIM (0)`, so its tool never computes one. | SSIM if a reference build turns that macro on; nothing else, the behaviour exists. |
| A standalone decode mode (container to PNG) | `--unpack`/`--unpack-level` write a decoded level during an encode, which covers inspecting this tool's output. Decoding an arbitrary container would add a second input mode and a reader API; no request has asked for one. | A caller needs to decode a container the tool did not just produce. |
| `-apng_filename` (alpha from a second PNG) | **Reopened and implemented** as `--alpha-from FILE` (upstream's `-a`): the mask's green channel becomes the source's alpha over the shared top-left area, applied before the flip, with outputs that name the mask refused. The pinned `test.cpp` reads `-aFILE` (attached), which the tool's separate argument does not imitate. | Nothing; the behaviour exists, and [`../contracts/png-input.md`](../contracts/png-input.md) owns its rules. |

## Reasons

- Every item above is either an artefact the exactness decision deliberately
  rejects, a feature with no oracle, or something this tool already does.
  Implementing them "for completeness" would add surface without evidence.
- Recording them in one decision stops each handoff from carrying its own
  fragment, and gives a reviewer one place to challenge.

## Cost

- The port cannot claim to be a drop-in replacement for the original's command
  line; the README says the tool is designed from the original's behaviour.
- A user who wants AVX2-exact output must use the original. Who wants parallel
  RDO does not: the pass is implemented, including upstream's thread-count
  division (`--rdo-sequential` keeps the single-threaded order).

## What reopens it

Any row's own trigger, or a request from the user. Rows this record already
marks implemented were updated here. A later reopen gets its own decision,
because the reason it was closed will have changed.
