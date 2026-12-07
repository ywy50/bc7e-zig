---
kind: report
---

# Disposition of the fifth audit's findings

**Kind:** `report`

[The fifth audit](2026-11-15-port-review-5.md) listed four findings against
commit `3a20364` plus an in-flight working tree. All four are addressed here.
That report's "observed and resolved" note about the rose reduced-entropy
mismatch is accurate: the concurrent fix is recorded in
[the reduced-entropy wiring report](2026-11-15-reduced-entropy-wiring.md).

## A01 — the library tests ignored `-Doptimize`

Confirmed. `build.zig` created the library module with a target but no
`optimize`, and `mod_tests` uses that module directly, so the branch holding
most tests always compiled Debug.

Fixed by passing `optimize` to `b.addModule`. Evidence: with a fresh cache,
`zig build test -Doptimize=ReleaseFast --summary all` reports `81 pass` for the
library branch and `compile test fast native` for all three test binaries; in
Debug the same branch reports the same count with `debug native`.

## A02 — `psnr` rejected container variants the tool writes

Confirmed for sRGB DDS, and by the same dispatch for the other variants. The
reader compared one identifier per format; the writer emits another for
`--srgb` (DXGI 72/78/99, Vulkan 132/134/138/146) and BC1_RGBA KTX2 (Vulkan
133/134).

Fixed with per-family predicates: DDS accepts the sRGB twin where one exists,
KTX2 additionally accepts both BC1 forms. A different block family is still
rejected. Three `psnr` tests cover an sRGB BC7 DDS, an sRGB BC1_RGBA KTX2 and
two mismatches.

The module doc now states what is compared: decoded 8-bit codes against the
source bytes, with no transfer function. An sRGB source is scored in its
stored encoding, the values the encoder read.

Reproduction after the fix, both exiting 0:

```bash
zig-out/bin/bc7enc --srgb src/bc7e/fixtures/mixed_128x64.png -o audit-srgb.dds
zig-out/bin/psnr --format bc7 src/bc7e/fixtures/mixed_128x64.rgba 128 64 audit-srgb.dds
zig-out/bin/bc7enc --pixel-format bc1 --bc1-3color --srgb src/bc7e/fixtures/mixed_128x64.png -o audit-bc1.ktx2
zig-out/bin/psnr --format bc1 --channel rgba src/bc7e/fixtures/mixed_128x64.rgba 128 64 audit-bc1.ktx2
```

## A03 — 32-bit size arithmetic

Decided as a supported-target boundary rather than wide arithmetic everywhere:
the library is 64-bit only. `src/root.zig` fails to compile when
`@bitSizeOf(usize) < 64`, and
[the building page](../cookbook/building.md) states it. The release binaries
were already x86_64 and aarch64 Linux, so nothing shipped changes.

This makes the audit's scenario unreachable on any build that compiles: a
large level's block count cannot overflow `usize` when `usize` is 64 bits, and
the existing bounds checks then reject a level past the DDS field. A 32-bit
target is not silently wrong; it is refused with the reason:

```bash
zig build -Dtarget=x86-linux
```

fails at `src/root.zig` with `bc7enc requires a 64-bit target: block and
container sizes are computed in usize`. The same command with
`-Dtarget=aarch64-linux` builds a statically linked binary.

## A04 — the mip decision described the old rule

Corrected in [decision 0004](../decisions/0004-tool-inputs-containers.md). The
implementation partitions the source into integer regions
`[x*W/nw, (x+1)*W/nw)` and `[y*H/nh, (y+1)*H/nh)`, with `nw = max(1, W/2)`.
An odd trailing row or column joins the last bin, so the filter is a box
average over the whole source, not edge-clamped 2x2 averaging. The decision
now says that and names the tradeoff.

## Verification

| Command | Result |
|---|---|
| `zig fmt --check build.zig build.zig.zon src tools` | Passed |
| `zig build docs-check` | Passed |
| `zig build test --summary all` | 84/84: 81 library and 3 psnr tests |
| `zig build test -Doptimize=ReleaseFast --summary all` | 84/84, library branch compiled `fast` |
| `zig build -Doptimize=ReleaseSafe` | Passed |
| `tools/cli-checks.sh` | failures=0 |
| `tools/compare.sh`, `compare-bc45.sh`, `compare-scalar.sh`, `compare-rdo.sh` | failures=0 |
