#!/bin/bash
# Compare the PNG reader with ImageMagick's decode.
#
#   tools/compare-png.sh
#
# ImageMagick writes variants (palette with transparency, grey, interlaced,
# 8- and 16-bit, 1- and 4-bit, odd size) from the committed 128x64 image, and
# every decodable committed fixture is compared as well. Both decoders produce
# RGBA8 and the bytes must match. It needs ImageMagick and is not part of
# `zig build test`.
set -euo pipefail

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
# shellcheck source=tools/im-compat.sh
. "$root/tools/im-compat.sh"
zig build raw-png -Doptimize=ReleaseFast

base=src/bc7e/fixtures/mixed_128x64.png
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

magick "$base" -depth 8 "$work/rgba8.png"
magick "$base" -depth 16 "$work/rgba16.png"
magick "$base" -alpha off -type TrueColor "$work/rgb8.png"
magick "$base" -colorspace Gray -alpha off "$work/gray8.png"
magick "$base" -colorspace Gray -alpha off -depth 16 "$work/gray16.png"
magick "$base" -colorspace Gray -alpha on "$work/grayalpha8.png"
magick "$base" -colors 64 "$work/palette8.png"
magick "$base" -colors 32 -interlace PNG "$work/palette_interlaced.png"
magick "$base" -interlace PNG "$work/interlaced.png"
magick "$base" -monochrome "$work/mono1.png"
magick "$base" -colorspace Gray -depth 4 "$work/gray4.png"
magick "$base" -resize 7x5! "$work/odd.png"

fail=0
check_file() {
    file=$1
    name=$(basename "$file")
    magick "$file" -depth 16 -endian MSB rgba:"$work/imagemagick.rgba16" 2>/dev/null
    # Read the oracle's full samples so its 8-bit export rounding cannot
    # make the comparison depend on the ImageMagick version.
    od -An -v -tu1 "$work/imagemagick.rgba16" |
        LC_ALL=C awk '{ for (i = 1; i <= NF; i += 2) printf "%c", int(($i * 256 + $(i + 1) + 128) / 257) }' \
        >"$work/imagemagick.rgba"
    zig-out/bin/raw-png "$file" "$work/ours.rgba" 2>/dev/null
    if cmp -s "$work/imagemagick.rgba" "$work/ours.rgba"; then
        echo "OK   $name"
    else
        echo "DIFF $name"
        fail=$((fail + 1))
    fi
}

for file in "$work"/*.png; do
    check_file "$file"
done

# The committed fixtures cover lower bit depths, transparency keys and Adam7,
# including malformed files that are not decodable.
for file in src/png/fixtures/*.png; do
    case "$(basename "$file")" in
        bad_*)
            echo "SKIP $(basename "$file"): malformed fixture, not compared with ImageMagick"
            continue
            ;;
    esac
    check_file "$file"
done

echo "failures=$fail"
[ "$fail" -eq 0 ]
