#!/bin/sh
# Regenerate the BC4/BC5 encoder fixtures from the upstream rgbcx encoder.
#
#   tools/make-bc45-fixtures.sh
#
# The source is the committed 128x64 RGBA test image; the expected blocks are
# what rgbcx's HQ encoder (radius 5, both modes) writes, plus one file for each
# single endpoint order and one for a radius-9 search. Requires g++.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
src=src/bc7e/fixtures/mixed_128x64.rgba
fixtures=src/rgbcx/fixtures
[ -f "$src" ] || { echo "make-bc45-fixtures: $src is missing" >&2; exit 1; }
mkdir -p "$fixtures"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
g++ -std=c++11 -O2 -I vendor/bc7enc_rdo tools/bc45-encode-probe.cpp vendor/bc7enc_rdo/rgbcx.cpp -o "$work/probe"

"$work/probe" bc4 "$src" 128 64 "$fixtures/mixed_128x64_bc4.bin"
"$work/probe" bc5 "$src" 128 64 "$fixtures/mixed_128x64_bc5.bin"
# The endpoint modes upstream's -h6 and -h8 select, and a non-default search
# radius.
"$work/probe" bc4 "$src" 128 64 "$fixtures/mixed_128x64_bc4_mode6.bin" --mode=6
"$work/probe" bc4 "$src" 128 64 "$fixtures/mixed_128x64_bc4_mode8.bin" --mode=8
"$work/probe" bc5 "$src" 128 64 "$fixtures/mixed_128x64_bc5_mode6.bin" --mode=6
"$work/probe" bc5 "$src" 128 64 "$fixtures/mixed_128x64_bc5_mode8.bin" --mode=8
"$work/probe" bc4 "$src" 128 64 "$fixtures/mixed_128x64_bc4_radius9.bin" --radius=9
# The non-default channel selections the tool exposes: BC4 from green, BC5
# from blue and alpha.
"$work/probe" bc4 "$src" 128 64 "$fixtures/mixed_128x64_bc4_g.bin" 1
"$work/probe" bc5 "$src" 128 64 "$fixtures/mixed_128x64_bc5_ba.bin" 2 3
echo "wrote BC4/BC5 fixtures in $fixtures"
