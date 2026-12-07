#!/bin/sh
# Regenerate the fixtures for the rgbcx wrappers that had only composition
# tests, using the upstream entry points they wrap.
#
#   tools/make-wrapper-fixtures.sh
#
# Requires g++. Writes six files under src/rgbcx/fixtures/, all from the
# committed 128x64 RGBA image: BC1 with forced selectors, BC1 solid blocks, BC3
# with explicit flags, BC4 with forced selectors, and basic BC5.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
src=src/bc7e/fixtures/mixed_128x64.rgba
fixtures=src/rgbcx/fixtures
[ -f "$src" ] || { echo "make-wrapper-fixtures: $src is missing" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
g++ -std=c++11 -O2 -I vendor/bc7enc_rdo tools/wrapper-probe.cpp \
    vendor/bc7enc_rdo/rgbcx.cpp -o "$work/probe"

run() {
    mode=$1
    name=$2
    "$work/probe" "$mode" "$src" 128 64 "$fixtures/mixed_128x64_$name.bin"
}

run bc1force bc1_force
run bc1solid bc1_solid
run bc3flags bc3_flags
run bc4force bc4_force
run bc5basic bc5_basic

echo "wrote wrapper fixtures in $fixtures"
