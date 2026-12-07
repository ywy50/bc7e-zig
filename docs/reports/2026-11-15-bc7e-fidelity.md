---
kind: report
---

# bc7e fidelity: three divergences, one unmeasurable

**Kind:** `report`

## What was reviewed

`src/bc7e.zig` against `vendor/bc7enc_rdo/bc7e.ispc`, line by line, with the
presets compared against `bc7e_compress_block_params_init_*` and the ISPC
semantics read through [the primer](../primers/ispc.md). The review looked for
computation differences, ISPC semantics the port could have flattened (masks,
`foreach` reductions, `programCount`), parameter fields, alpha handling, and
traps that ISPC does not have.

Most of the file is a faithful transcription. Three things differed.

## 1. The mode 7 endpoint table was reset per p-bit pair

`g_bc7_mode_7_optimal_endpoints[c][hp][lp]` is filled by a search that ends
over `l` and `h` and writes one entry per `(hp, lp)`. Upstream declares
`uniform endpoint_err best` once per component, outside both p-bit loops, so
the four entries are **running minima**: an entry can carry an earlier pair's
endpoints and error. The port declared `best` inside the loops, making each
entry that pair's own minimum.

For most components the two tables agree, but not for all — for example a
5-bit component at `c = 254` has per-pair errors 9, 0, 4, 1, so the second
entry's endpoints come from pair 1 under upstream's rule and pair 3 under the
port's. Mode 7 packing sums the four channels' stored errors to choose the
p-bit pair, so the tables can choose differently.

The port now hoists `best` out of the loops, reproducing upstream. A test pins
both consequences: at least one stored entry's endpoints do not achieve the
error stored beside them, and the stored errors never rise across the pair
order.

`bc7enc.cpp` resets `best` per pair, so the previous code matched the scalar
encoder; it did not match the ISPC file it claims to port.

## 2. The alpha error term was widened

Modes 4 and 5 accumulate `trial_alpha_err += (be * be) * weights[3]` four
times per call. Upstream multiplies an `int32_t` by a `uint32_t`, so the
product is `uint32_t` arithmetic and wraps before the `uint64_t` accumulator
sees it. The port widened to `u64` and multiplied exactly.

The presets' weights (1 to 256) are nowhere near the wrap point, so no preset
or CLI run was affected; a library caller's weight of 2^31 or more was. The
term now goes through a helper that multiplies in `u32` with `*%`, and a test
pins the wrapped values, including a case that lands on exactly zero.

## 3. A promised fallback was not implemented

The bc7e errors table promised "a mode the parameter set disables for every
block: never an error, the encoder falls back to mode 6". No such fallback
existed: with every mode disabled the port encoded a zeroed mode 0 block, a
black block. Upstream is worse rather than better here — its `opt_results` is
never filled, so the block is simply undefined.

Both block handlers now report whether any mode ran, and `compressBlock`
re-encodes with mode 6 alone when none did, for opaque and alpha-bearing blocks
alike. Two tests compare the fallback's bytes with an explicit mode-6 encode.

## The unmeasurable part

Whether the mode 7 table difference ever changes encoded bytes was tested
directly: the pre-fix tree was built in a worktree at the previous commit, and
448 encode runs were compared against the fixed build — eight 64x64
alpha-heavy images and 200 small images of extreme values at presets 4, 5 and 6
with both metrics, 400 of them for the small set. **Every run produced
identical bytes.** Mode 7 does appear in the output histogram, so the table is
live; on this corpus the stale entries never changed the chosen p-bit pair.

The fix is therefore a fidelity fix whose effect on real content could not be
demonstrated, not a quality improvement. It is kept because the table is part
of the algorithm the port claims to reproduce, and because the divergence is
exactly the kind that a future corpus could expose. Post-fix output still
matches the ISPC reference on the committed fixtures and the 623-case
differential sweep.

## What was checked and found equal

Presets and defaults, including the asymmetric perceptual branches of
`fast`, `veryfast` and `basic`; `mode67_error_weight_mul`'s reach; the opaque
mode 4/5 gating on the metric; alpha mode 4/5 rotation counts and masks; mode
5's equal-alpha branch; mode 4's least-squares weight swap; the selector search
resolving to the highest minimising index; and the narrowed casts the port
adds, all of which are bounded by their callers.
