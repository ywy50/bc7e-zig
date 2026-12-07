#!/bin/bash
# Compare this port's BC7 bytes with the reference encoder, every preset and
# metric, on the committed test images.
#
#   tools/compare.sh [REFERENCE]
#
# REFERENCE defaults to zig-out/reference/bc7enc (the SSE2 oracle). Pass
# zig-out/reference/bc7enc_avx2 to see how the AVX2 build differs.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
# shellcheck source=tools/im-compat.sh
. "$root/tools/im-compat.sh"
ref=${1:-zig-out/reference/bc7enc}
[ -x "$ref" ] || { echo "compare: $ref is missing; run tools/build-reference.sh" >&2; exit 1; }
zig build raw-bc7 -Doptimize=ReleaseFast

fixtures=zig-out/fixtures
if [ ! -f "$fixtures/mixed_128x64.rgba" ]; then
    uv run --no-project tools/make_test_images.py "$fixtures" >/dev/null
    for rgba in "$fixtures"/*.rgba; do
        size=$(basename "$rgba" | sed -n 's/.*_\([0-9]*x[0-9]*\)\.rgba/\1/p')
        magick -size "$size" -depth 8 "rgba:$rgba" "${rgba%.rgba}.png"
    done
fi

# A fixed name in /tmp is a symlink another user can plant, and createFile
# follows it. Two concurrent runs would also share one pair of files.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail=0
for spec in gradient_alpha_64x64:64:64 noise_64x64:64:64 mixed_128x64:128:64 opaque_64x64:64:64; do
    name=${spec%%:*}
    rest=${spec#*:}
    w=${rest%%:*}
    h=${rest#*:}
    for p in 0 1 2 3 4 5 6; do
        for m in linear perceptual; do
            flag=
            [ "$m" = perceptual ] && flag=-s
            zig-out/bin/raw-bc7 "$fixtures/$name.rgba" "$w" "$h" "$p" "$m" 1 "$work/ours.bin" >/dev/null 2>&1
            "$ref" -q -g -u"$p" $flag "$fixtures/$name.png" "$work/ref.dds" >/dev/null 2>&1
            tail -c +149 "$work/ref.dds" > "$work/ref.bin"
            if cmp -s "$work/ours.bin" "$work/ref.bin"; then
                echo "OK   $name p=$p $m"
            else
                n=$(cmp -l "$work/ours.bin" "$work/ref.bin" | wc -l)
                echo "DIFF $name p=$p $m bytes=$n"
                fail=$((fail + 1))
            fi
        done
    done
done
echo "failures=$fail"
[ "$fail" -eq 0 ]
