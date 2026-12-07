#!/bin/sh
# Regenerate the scalar BC7 encoder fixtures from the upstream encoder.
#
#   tools/make-bc7enc-fixtures.sh
#
# The source is the committed 128x64 RGBA test image. Each configuration is a
# named parameter set in tools/bc7enc-encode-probe.cpp; the opaque-only mode
# masks and the opaque reduced-entropy set run on the same image with every
# texel's alpha forced to 255, and the alpha-only masks with alpha clamped to
# 254. A generated 16x16 near-white image covers the mode 1 p-bit bias.
# Requires g++.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
src=src/bc7e/fixtures/mixed_128x64.rgba
fixtures=src/bc7enc/fixtures
[ -f "$src" ] || { echo "make-bc7enc-fixtures: $src is missing" >&2; exit 1; }
mkdir -p "$fixtures"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
g++ -std=c++11 -O2 -I vendor/bc7enc_rdo tools/bc7enc-encode-probe.cpp vendor/bc7enc_rdo/bc7enc.cpp -o "$work/probe"

run() {
    config=$1
    shift
    suffix=
    for arg in "$@"; do
        suffix="${suffix}_${arg}"
    done
    "$work/probe" "$src" 128 64 "$fixtures/mixed_128x64_${config}${suffix}.bc7" "$config" "$@"
}

run linear
run perceptual
run partitions0
run partitions64
run modes1 opaque
run modes1_6 opaque
run modes6
run modes5 alpha
run modes7 alpha
run modes5_7 alpha
run modes6_7
run modes5_6_7
run modes1_uber1 opaque
run modes1_uber2 opaque
run modes1_uber4 opaque
run modes5_uber1 alpha
run modes7_uber1 alpha
run modes7_uber2 alpha
run modes7_uber4 alpha
run reduced-opaque opaque
run reduced-alpha
run reduced-perceptual
run force-alpha opaque
run force-selectors6 opaque
run bias-pbits opaque
run quant6
run nols
run nofilterbank
run weight-mode1 opaque
run weight-mode5 alpha
run weight-mode6
run weight-mode7 alpha
run pbit1-weight
run lowfreq-weight
run weights-rgba
run reduced-uber2
run reduced-filterbank-on
run force-selectors5 alpha
run bias-pbits-uber2 opaque
run quant6-weight-mode6
run modes1_6_nols opaque
run force-alpha-modes7 alpha

for level in 0 1 2 3 4; do
    run "uber$level"
    run "uber${level}p"
done

# A bright 16x16 source, generated here, makes the mode 1 p-bit bias cross its
# 253/255 threshold. Both runs use the mode-1-only mask on the opaque source.
"$work/probe" gen 16 16 "$fixtures/bright_16x16.rgba"
for config in modes1 bias-pbits; do
    "$work/probe" "$fixtures/bright_16x16.rgba" 16 16 "$fixtures/bright_16x16_${config}.bc7" "$config" opaque
done

echo "wrote scalar BC7 fixtures in $fixtures"
