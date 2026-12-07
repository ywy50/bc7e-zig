#!/bin/sh
# Regenerate the second BC7 decoder's fixtures from both upstream decoders.
#
#   tools/make-bc7dec-fixtures.sh
#
# tools/make_bc7dec_blocks.py writes deterministic candidate blocks with every
# mode, partition, rotation and index-selection field covered. The reference
# decoder then filters them (a block it rejects never becomes a fixture), and
# both upstream decoders decode the survivors: `ref` is bc7decomp_ref.cpp and
# `fast` is bc7decomp.cpp, compiled with its SSE2 path on x86-64. Requires g++
# and uv. Two runs must produce identical files.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
fixtures=src/decode_fast/fixtures
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$fixtures"

uv run --no-project tools/make_bc7dec_blocks.py "$work"

g++ -std=c++11 -O2 -I vendor/bc7enc_rdo tools/bc7dec-probe.cpp \
    vendor/bc7enc_rdo/bc7decomp.cpp vendor/bc7enc_rdo/bc7decomp_ref.cpp -o "$work/bc7dec-probe"

"$work/bc7dec-probe" filter "$work/candidates.bin" "$fixtures/blocks.bin"
count=$(( $(wc -c < "$fixtures/blocks.bin") / 16 ))

"$work/bc7dec-probe" ref "$fixtures/blocks.bin" "$fixtures/ref_decoded.bin"
"$work/bc7dec-probe" fast "$fixtures/blocks.bin" "$fixtures/fast_decoded.bin"

echo "wrote $count BC7 blocks and both decoders' pixels in $fixtures"
