#!/bin/bash
# Compare the scalar BC7 encoder's command-line options with the reference.
#
#   tools/compare-scalar.sh [REFERENCE]
#
# REFERENCE defaults to zig-out/reference/bc7enc. Each case runs the upstream
# option and this port's equivalent over the committed 128x64 image and
# compares the block payload; the DDS headers differ by design, so the payload
# is read from the end of each file.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
ref=${1:-zig-out/reference/bc7enc}
[ -x "$ref" ] || { echo "compare-scalar: $ref is missing; run tools/build-reference.sh" >&2; exit 1; }
zig build -Doptimize=ReleaseFast

image=src/bc7e/fixtures/mixed_128x64.png
tool=zig-out/bin/bc7enc
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# name:upstream-flags:our-flags
cases='default:-C:--bc7-encoder scalar
reduced-entropy:-C -e:--bc7-encoder scalar --reduced-entropy
mode-6:-C -6:--bc7-encoder scalar --scalar-mode6-only
uber-2:-C -u2:--bc7-encoder scalar --scalar-uber 2
partitions-0:-C -p0:--bc7-encoder scalar --scalar-max-partitions 0'

fail=0
while IFS=: read -r name up_flags our_flags; do
    [ -n "$name" ] || continue
    payload=$((32 * 16 * 16))
    # shellcheck disable=SC2086 # $up_flags is a space-separated flag list
    "$ref" -q -g $up_flags "$image" "$work/ref.dds" >/dev/null 2>&1
    tail -c "$payload" "$work/ref.dds" >"$work/ref.bin"
    # shellcheck disable=SC2086 # $our_flags is a space-separated flag list
    "$tool" $our_flags "$image" -o "$work/ours.dds" >/dev/null
    tail -c "$payload" "$work/ours.dds" >"$work/ours.bin"
    if cmp -s "$work/ref.bin" "$work/ours.bin"; then
        echo "OK   $name"
    else
        n=$(cmp -l "$work/ref.bin" "$work/ours.bin" | wc -l)
        echo "DIFF $name bytes=$n"
        fail=$((fail + 1))
    fi
done <<EOF
$cases
EOF

if [ "$fail" -ne 0 ]; then
    echo "failures=$fail"
    exit 1
fi
echo "failures=0"
