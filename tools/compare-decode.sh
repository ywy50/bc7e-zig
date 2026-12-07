#!/bin/bash
# Compare this port's BC1-BC5 decoders with upstream rgbcx on random blocks.
#
#   tools/compare-decode.sh [COUNT] [SEED]
#
# COUNT defaults to 4096 blocks per format and SEED to 12345, so a mismatch is
# reproducible. BC1 and BC3 are compared through all four approximation modes;
# BC4 and BC5 have no variant. The upstream probe is compiled from the vendored
# rgbcx.cpp, so this needs g++.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
count=${1:-4096}
seed=${2:-12345}
case "$count" in
    ''|*[!0-9]*)
        echo "compare-decode: COUNT must be a positive integer" >&2
        exit 1
        ;;
esac
if [ "$count" -eq 0 ]; then
    echo "compare-decode: COUNT must be at least 1" >&2
    exit 1
fi
zig build raw-decode -Doptimize=ReleaseFast

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

uv run --no-project python - "$work" "$count" "$seed" <<'PY'
import random, sys
from pathlib import Path

out = Path(sys.argv[1])
count = int(sys.argv[2])
rng = random.Random(int(sys.argv[3]))
for name, size in (("bc1", 8), ("bc3", 16), ("bc4", 8), ("bc5", 16)):
    (out / f"{name}.bin").write_bytes(rng.randbytes(count * size))

# BC7 blocks whose first byte sets exactly one mode bit; the rest is random.
# The upstream probe filters out the patterns its reference decoder rejects.
blocks = bytearray()
for _ in range(count):
    blocks.append(1 << rng.randrange(8))
    blocks += rng.randbytes(15)
(out / "bc7_candidates.bin").write_bytes(blocks)
PY

g++ -std=c++11 -O2 -I vendor/bc7enc_rdo tools/decode-probe.cpp \
    vendor/bc7enc_rdo/rgbcx.cpp -o "$work/probe"
g++ -std=c++11 -O2 -I vendor/bc7enc_rdo tools/bc7dec-probe.cpp \
    vendor/bc7enc_rdo/bc7decomp.cpp vendor/bc7enc_rdo/bc7decomp_ref.cpp -o "$work/bc7probe"

fail=0
check() {
    format=$1
    variant=$2
    "$work/probe" "$format" "$variant" "$work/$format.bin" "$count" "$work/up.rgba"
    zig-out/bin/raw-decode "$format" "$variant" "$work/$format.bin" "$count" "$work/ours.rgba"
    if cmp -s "$work/up.rgba" "$work/ours.rgba"; then
        echo "OK   $format $variant"
    else
        echo "DIFF $format $variant"
        fail=$((fail + 1))
    fi
}

for variant in ideal ideal_round4 nvidia amd; do
    check bc1 "$variant"
    check bc3 "$variant"
done
check bc4 ideal
check bc5 ideal

# BC7: keep the patterns the reference accepts, then compare it with this
# port's reference decoder. Both decoders on the accepted set are also
# compared by the committed fixture test.
"$work/bc7probe" filter "$work/bc7_candidates.bin" "$work/bc7.bin"
bc7_count=$(( $(wc -c <"$work/bc7.bin") / 16 ))
if [ "$bc7_count" -eq 0 ]; then
    echo "compare-decode: the reference accepted no BC7 blocks out of $count" >&2
    exit 1
fi
"$work/bc7probe" ref "$work/bc7.bin" "$work/bc7_up.rgba"
zig-out/bin/raw-decode bc7 ideal "$work/bc7.bin" "$bc7_count" "$work/bc7_ours.rgba"
if cmp -s "$work/bc7_up.rgba" "$work/bc7_ours.rgba"; then
    echo "OK   bc7 ($bc7_count of $count accepted)"
else
    echo "DIFF bc7"
    fail=$((fail + 1))
fi

echo "failures=$fail"
[ "$fail" -eq 0 ]
