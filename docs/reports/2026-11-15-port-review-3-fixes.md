---
kind: report
---

# Third review fixes: dispositions and evidence

**Kind:** `report`

## Question

[`2026-11-15-port-review-3.md`](2026-11-15-port-review-3.md) reported two
findings: a scalar-BC7 parameter crash and an ERT parity/explanation error
introduced by the second review's fix. This page records what changed, and
what now fails if either comes back. The review itself is unchanged.

## Method

T01 was reproduced as described, fixed at every conversion site rather than
the one that was demonstrated, and covered by a test across all four
mode-error weights and both block paths. T02 was checked against
`vendor/bc7enc_rdo/ert.cpp` and answered by restoring upstream's arithmetic.

Verification, on the fixed tree:

```bash
zig fmt --check build.zig build.zig.zon src
zig build test
zig build test -Doptimize=ReleaseFast
tools/cli-checks.sh
tools/compare.sh
tools/compare-rdo.sh
```

## Result

| ID | Disposition |
|---|---|
| T01 | All six mode-error conversions — mode 1 and 7 trial and final errors, mode 5, and mode 6 in the opaque and alpha paths — now go through `scaledError(err, weight)`. It keeps upstream's `f32` multiply-and-round for every weight upstream defines (finite, at or above 0, product in range), maps a negative or non-finite weight to the neutral 1.0, and saturates at `u64`'s limit otherwise. `mode-error weights cannot trap the error scaling` runs every weight through the opaque (modes 1 and 6) and alpha (modes 5, 6 and 7) paths with `1.0`, `1e30`, `1e38`, `+inf`, `NaN`, `-2.0` and `0.0`. |
| T02 | `reduceEntropy` sums the colour weights with wrapping `u32` addition and rejects a wrapped zero, which is `ert.cpp`'s `uint32_t` sum and its nonzero check. The reciprocal is taken in `f32` from that total, so it is upstream's rounded value. `colour weights wrap like upstream's uint32 sum` requires `{max,1}` and `{1,max}` to wrap to zero and be rejected, and `{max,2}`, `{max,max}` and all four at the limit to be accepted. |

### T01, why every site changed

`bc7enc.cpp` scales each mode's estimate and casts to `uint64_t`. The four
weights are independent public fields, and the two block paths select
different modes, so a fix at the reported site alone would have left the same
crash reachable through mode 1, 5 or 7. The helper is the single place the
policy lives, and the contract states it next to the parameter list.

`pbit1_weight` cannot trap in a conversion — it multiplies `f32` errors in
place — but it is normalised the same way, so one undefined weight value
cannot poison those comparisons with NaN. The helper `neutralWeight` is the
single place that policy lives, and `scaledError` uses it too.

### T02, what the second review got wrong

The second review's fix widened the ERT weight sum to `u64` and justified it
by calling upstream undefined. Upstream's sum is `uint32_t`, and C++ unsigned
overflow is modular, so the widening changed results on inputs upstream
defines: `{max, 2, 0, 0}` normalises by 1 upstream and by 2^32+1 in the
widened version. The first and second fixes reports repeated that premise; the
second's F01 section is corrected in place, and this page supersedes its
conclusion.

The widened version also claimed the reciprocal was "exact" through 2^32-1.
It is not: the total is converted to `f32` and inverted there, exactly as
upstream does, so it is upstream's rounded value. The contract now says that.

Preserving the wrap is also what the standing order asks for: upstream's
defined behaviour wins, and a difference is documented rather than fixed. The
only thing the port adds is that the addition cannot trap, which `+%` gives
for free.

### Defects found past the review

The same boundary class produced three more sites, all in public parameter
handling and none reachable from the CLI's own values:

| Site | Effect | Fix and test |
|---|---|---|
| `pbit1_weight` and `low_frequency_partition_weight` | The bias weight multiplied `f32` errors, so a NaN or negative value poisoned the comparison instead of behaving neutrally; the partition weight's scaling cast an out-of-range product | Both use the same neutral-value rule as the mode-error weights (1.0 and 0.9999 respectively), and the partition product still clamps; the mode-error test varies both |
| bc7e's `alpha_settings.mode67_error_weight_mul` | Multiplying the weight vector with checked `u32` arithmetic trapped for a large multiplier | The multiply wraps, as upstream's unsigned multiply does; `large weights do not overflow the error accumulators` sets the multiplier to 2 with weights at the limit |
| bc7e's four `max_*_partitions_to_try` counts | Each was cast to a signed count unchecked, so a `u32`-sized request trapped | `partitionRequest` treats a request above the mode's partition count as that count, which is what the list builder does with any value at or above it; the same test sets all four to the limit |

## Reading

Both findings are answered by code that a test pins. T01's fix is a policy,
not a clamp: the contract now says what every `f32` weight means, including
the values upstream leaves undefined. T02's fix removes a parity deviation the
port had introduced and corrects the two explanations that hid it.

What the tests do not show:

- T01's test asserts a call completes and produces a block with a mode bit; it
  does not claim the block is good for an undefined weight. There is no
  meaningful quality to assert when the weight has no upstream definition.
- T02's test checks the accept/reject boundary and the wrapped total; it does
  not re-derive ERT's cost arithmetic for a wrapped weight, because the
  existing exactness fixtures already pin the cost path for the weights they
  use.
- Neither finding changes any block for the parameters the CLI exposes or for
  the committed fixtures; `tools/compare-rdo.sh` and the fixture tests were
  rerun to confirm that.
