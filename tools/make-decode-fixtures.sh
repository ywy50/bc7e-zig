#!/bin/sh
# Regenerate the BC1-BC5 decoder fixtures from the upstream rgbcx decoder.
#
#   tools/make-decode-fixtures.sh
#
# The blocks are hand-made (tools/make_decode_blocks.py); the expected pixels
# are what vendor/bc7enc_rdo/rgbcx.cpp decodes them to. Requires g++.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
fixtures=src/decode/fixtures
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$fixtures"

uv run --no-project tools/make_decode_blocks.py "$work" >/dev/null

g++ -std=c++11 -O2 -I vendor/bc7enc_rdo tools/decode-probe.cpp vendor/bc7enc_rdo/rgbcx.cpp -o "$work/decode-probe"

count() {
    size=$(wc -c < "$1")
    echo $((size / $2))
}

bc1_count=$(count "$work/bc1_blocks.bin" 8)
bc3_count=$(count "$work/bc3_blocks.bin" 16)
bc4_count=$(count "$work/bc4_blocks.bin" 8)
bc5_count=$(count "$work/bc5_blocks.bin" 16)

cp "$work/bc1_blocks.bin" "$work/bc3_blocks.bin" "$work/bc4_blocks.bin" "$work/bc5_blocks.bin" "$fixtures/"

for variant in ideal ideal_round4 nvidia amd; do
    "$work/decode-probe" bc1 "$variant" "$work/bc1_blocks.bin" "$bc1_count" "$fixtures/bc1_${variant}_decoded.bin"
    "$work/decode-probe" bc3 "$variant" "$work/bc3_blocks.bin" "$bc3_count" "$fixtures/bc3_${variant}_decoded.bin"
done
"$work/decode-probe" bc4 ideal "$work/bc4_blocks.bin" "$bc4_count" "$fixtures/bc4_decoded.bin"
"$work/decode-probe" bc5 ideal "$work/bc5_blocks.bin" "$bc5_count" "$fixtures/bc5_decoded.bin"

echo "wrote decoder fixtures in $fixtures"
