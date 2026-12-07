#!/bin/sh
# Regenerate the ERT post-processor fixtures from the upstream ert.cpp.
#
#   tools/make-ert-fixtures.sh
#
# Each format starts from a committed base encoding of the 128x64 test image
# (BC1 level 18 and BC3 level 18 from rgbcx, BC4 and BC5 from rgbcx, scalar
# BC7 from bc7enc, BC7 from bc7e at the slowest preset, linear) and runs the
# upstream ERT post-processor over it at two settings:
#
#   a: lambda 0.5, lookback 128, two matches on, relative movement off
#   b: lambda 2.0, lookback 1024, two matches on, relative movement on
#
# Both use the CLI defaults for the smooth-block scale (15), the maximum
# smooth-block standard deviation (18), the RMS-increase ratio (10) and
# ultrasmooth scale passing. BC1 three-colour and transparent-black
# allowance is off, matching its base fixture. Two further cases vary those
# settings (one match, skip-zero, smooth scale 5, std dev 30, RMS ratio 5) for
# bc7e BC7 and BC1. Requires g++.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
src=src/bc7e/fixtures/mixed_128x64.rgba
fixtures=src/ert/fixtures
[ -f "$src" ] || { echo "make-ert-fixtures: $src is missing" >&2; exit 1; }
mkdir -p "$fixtures"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
g++ -std=c++11 -O2 -include cstdint -include cstring -I vendor/bc7enc_rdo \
    tools/ert-probe.cpp vendor/bc7enc_rdo/ert.cpp vendor/bc7enc_rdo/rgbcx.cpp \
    vendor/bc7enc_rdo/bc7decomp.cpp vendor/bc7enc_rdo/utils.cpp \
    vendor/bc7enc_rdo/lodepng.cpp -o "$work/probe"

run() {
    format=$1
    base=$2
    name=$3
    allow3=${4:-0}
    transparent=${5:-0}
    "$work/probe" "$format" "$src" 128 64 "$base" \
        "$fixtures/mixed_128x64_${name}_rdo_a.bin" 0.5 128 1 0 0 15 18 10 1 "$allow3" "$transparent" \
        >/dev/null
    "$work/probe" "$format" "$src" 128 64 "$base" \
        "$fixtures/mixed_128x64_${name}_rdo_b.bin" 2.0 1024 1 1 0 15 18 10 1 "$allow3" "$transparent" \
        >/dev/null
}

run bc1 src/rgbcx/fixtures/mixed_128x64_bc1_level18.bin bc1
run bc1 src/rgbcx/fixtures/mixed_128x64_bc1_level18_3color.bin bc1_3color 1 1
run bc3 src/rgbcx/fixtures/mixed_128x64_bc3_level18.bin bc3
run bc3 src/rgbcx/fixtures/mixed_128x64_bc3_level18_r5.bin bc3_r5
run bc4 src/rgbcx/fixtures/mixed_128x64_bc4.bin bc4
run bc5 src/rgbcx/fixtures/mixed_128x64_bc5.bin bc5

# BC5 with a lookback below 16: upstream raises it to 16, so this fixture is
# the floor case (BC1 and BC4 have no floor).
"$work/probe" bc5 "$src" 128 64 src/rgbcx/fixtures/mixed_128x64_bc5.bin \
    "$fixtures/mixed_128x64_bc5_lb8_rdo_a.bin" 0.5 8 1 0 0 15 18 10 1 0 0 \
    >/dev/null
# Two cases with the NVIDIA BC1 approximation, which changes what ERT scores:
# the BC1 colour block and the BC3 colour half.
"$work/probe" bc1 "$src" 128 64 src/rgbcx/fixtures/mixed_128x64_bc1_level18.bin \
    "$fixtures/mixed_128x64_bc1_nvidia_rdo_a.bin" 0.5 128 1 0 0 15 18 10 1 0 0 2 \
    >/dev/null
"$work/probe" bc3 "$src" 128 64 src/rgbcx/fixtures/mixed_128x64_bc3_level18.bin \
    "$fixtures/mixed_128x64_bc3_nvidia_rdo_a.bin" 0.5 128 1 0 0 15 18 10 1 0 0 2 \
    >/dev/null

run bc7 src/bc7enc/fixtures/mixed_128x64_linear.bc7 scalar_bc7
run bc7 src/bc7e/fixtures/mixed_128x64_p6_linear.bc7 bc7e_bc7

# The settings the CLI exposes but the two standard sets do not vary: one
# match per block, skip-zero-MSE blocks, a custom smooth scale, a wider smooth
# threshold and a stricter RMS ratio.
"$work/probe" bc7 "$src" 128 64 src/bc7e/fixtures/mixed_128x64_p6_linear.bc7 \
    "$fixtures/mixed_128x64_bc7e_bc7_params.bin" 1.0 128 0 0 1 5 30 5 1 0 0 \
    >/dev/null
"$work/probe" bc1 "$src" 128 64 src/rgbcx/fixtures/mixed_128x64_bc1_level18.bin \
    "$fixtures/mixed_128x64_bc1_params.bin" 1.0 128 0 0 1 5 30 5 1 1 1 \
    >/dev/null

echo "wrote ERT fixtures in $fixtures"
