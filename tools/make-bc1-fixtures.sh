#!/bin/sh
# Regenerate the BC1/BC3 encoder fixtures from the upstream rgbcx encoder.
#
#   tools/make-bc1-fixtures.sh
#
# The source is the committed 128x64 RGBA test image. Every level 0..18 is
# written with three-colour blocks and transparent-black texels off; levels
# 5..18 additionally with both on. BC3 comes from encode_bc3_hq at levels 0,
# 10 and 18. Requires g++.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
src=src/bc7e/fixtures/mixed_128x64.rgba
fixtures=src/rgbcx/fixtures
[ -f "$src" ] || { echo "make-bc1-fixtures: $src is missing" >&2; exit 1; }
mkdir -p "$fixtures"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
g++ -std=c++11 -O2 -I vendor/bc7enc_rdo tools/bc1-encode-probe.cpp vendor/bc7enc_rdo/rgbcx.cpp -o "$work/probe"

level=0
while [ "$level" -le 19 ]; do
    "$work/probe" bc1 "$src" 128 64 "$fixtures/mixed_128x64_bc1_level$level.bin" "$level" 0 0
    if [ "$level" -ge 5 ]; then
        "$work/probe" bc1 "$src" 128 64 "$fixtures/mixed_128x64_bc1_level${level}_3color.bin" "$level" 1 1
    fi
    level=$((level + 1))
done

for level in 0 10 18; do
    "$work/probe" bc3hq "$src" 128 64 "$fixtures/mixed_128x64_bc3_level$level.bin" "$level"
done

# BC3 with the fast BC4 alpha encoder.
for level in 0 18; do
    "$work/probe" bc3 "$src" 128 64 "$fixtures/mixed_128x64_bc3_basic_level$level.bin" "$level"
done

# BC3 at the tool's HQ alpha settings.
"$work/probe" bc3hq "$src" 128 64 "$fixtures/mixed_128x64_bc3_level18_r5.bin" 18 5 3

echo "wrote BC1/BC3 fixtures in $fixtures"
