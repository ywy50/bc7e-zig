#!/bin/sh
# Regenerate the byte-exactness fixtures from the reference encoder.
#
#   tools/make-fixtures.sh
#
# It expects tools/build-reference.sh to have run. The input image and its raw
# pixels are committed; only the .bc7 files are rewritten.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
ref="$root/zig-out/reference/bc7enc"
fixtures="$root/src/bc7e/fixtures"
[ -x "$ref" ] || { echo "make-fixtures: build the reference first: tools/build-reference.sh" >&2; exit 1; }
[ -f "$fixtures/mixed_128x64.png" ] || { echo "make-fixtures: $fixtures/mixed_128x64.png is missing" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

for preset in 0 1 2 3 4 5 6; do
    for metric in linear perceptual; do
        flag=
        [ "$metric" = perceptual ] && flag=-s
        "$ref" -q -g -u"$preset" $flag "$fixtures/mixed_128x64.png" "$work/out.dds" >/dev/null
        tail -c +149 "$work/out.dds" > "$fixtures/mixed_128x64_p${preset}_${metric}.bc7"
    done
done

echo "wrote 14 fixtures in $fixtures"
