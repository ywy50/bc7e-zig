#!/bin/sh
# Regenerate the fixtures for bc7e's non-preset parameters from the upstream
# ISPC object.
#
#   tools/make-bc7e-param-fixtures.sh
#
# Needs zig-out/reference/bc7e_bc7enc.o and its generated header, from
# tools/build-reference.sh, plus g++. Each fixture is the 128x64 RGBA test image
# at the slowest preset with one field changed, so a failure names the field.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
src=src/bc7e/fixtures/mixed_128x64.rgba
obj=zig-out/reference/bc7e_bc7enc.o
inc=zig-out/reference
fixtures=src/bc7e/fixtures
[ -f "$src" ] || { echo "make-bc7e-param-fixtures: $src is missing" >&2; exit 1; }
[ -f "$obj" ] || { echo "make-bc7e-param-fixtures: $obj is missing; run tools/build-reference.sh" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
g++ -std=c++11 -O2 -I "$inc" -include cstdint tools/bc7e-params-probe.cpp "$obj" \
    -fno-pie -no-pie -o "$work/probe"

# The plumbing check: the unchanged slowest preset must be the committed preset
# fixture, or the probe is feeding the wrong pixels.
"$work/probe" "$src" 128 64 "$work/baseline.bc7" baseline
cmp "$work/baseline.bc7" "$fixtures/mixed_128x64_p6_linear.bc7" >/dev/null || {
    echo "make-bc7e-param-fixtures: baseline does not match p6 linear; probe is wrong" >&2
    exit 1
}

# Only fields the reference honours on this content. At the slowest preset it
# ignores max_partitions_mode, refinement_passes, uber1_mask, pbit_search, the
# opaque use_mode flags and the _to_try counts: changing any leaves its output
# bit-identical, which the handoff records.
for config in rotation-masks index-mask1 alpha-no-mode4 alpha-mul2; do
    "$work/probe" "$src" 128 64 "$fixtures/param_$config.bc7" "$config"
done

echo "wrote parameter fixtures in $fixtures"
