#!/bin/bash
# Measure the rate and quality effect of the ERT post-processor.
#
#   tools/measure-rdo.sh [IMAGE] [LAMBDA]
#
# IMAGE defaults to ImageMagick's built-in `rose:` (70x46, photographic), and
# LAMBDA to 1.0. For BC1, BC3, BC4, BC5, bc7e BC7 and scalar BC7 it encodes
# the image with the tool, once with RDO off and once with --rdo-lambda
# LAMBDA, keeps each DDS block payload, compresses both with Python zlib level
# 9 and, when present, zstd -19, and prints the sizes, the saving and the PSNR
# tools/psnr.zig reports. The lookback and match settings are the command-line
# defaults (128 bytes, two matches, no relative movement, ultrasmooth scales
# on). ImageMagick is needed to decode the input to RGBA and read its size.
# Ubuntu's package is ImageMagick 6: `convert` and `identify`, no `magick`.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
# shellcheck source=tools/im-compat.sh
. "$root/tools/im-compat.sh"

if ! command -v magick >/dev/null 2>&1; then
    command -v convert >/dev/null 2>&1 || {
        echo "measure-rdo: ImageMagick (magick or convert) is required" >&2
        exit 1
    }
    magick() { convert "$@"; }
fi

lambda=${2:-1.0}

zig build -Doptimize=ReleaseSafe
zig build psnr -Doptimize=ReleaseSafe

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [ -n "${1:-}" ]; then
    image=$1
else
    image=zig-out/fixtures/rose.png
    [ -f "$image" ] || magick rose: -depth 8 "$image"
fi
raw=$work/input.rgba
magick "$image" -depth 8 "rgba:$raw"
size=$(identify -format '%w %h' "$image")
width=${size%% *}
height=${size##* }
# A non-numeric size makes the payload check below wrap or accept another
# picture. psnr refuses sides outside 1..65536, and so does this.
case "$width" in
    ''|*[!0-9]*|0)
        echo "measure-rdo: width is not a picture size; not recording" >&2
        exit 1
        ;;
esac
case "$height" in
    ''|*[!0-9]*|0)
        echo "measure-rdo: height is not a picture size; not recording" >&2
        exit 1
        ;;
esac
if [ "$width" -gt 65536 ] || [ "$height" -gt 65536 ]; then
    echo "measure-rdo: ${width}x${height} is outside 1..65536; not recording" >&2
    exit 1
fi
rgba_bytes=$(wc -c <"$raw" | tr -d '[:space:]')
expect_rgba=$((width * height * 4))
if [ "$rgba_bytes" -ne "$expect_rgba" ]; then
    echo "measure-rdo: $raw is $rgba_bytes bytes, ${width}x${height} RGBA is $expect_rgba; not recording" >&2
    exit 1
fi

have_zstd=no
if command -v zstd >/dev/null 2>&1; then
    have_zstd=yes
fi

encode() {
    format=$1
    encoder=$2
    extra=$3
    suffix=$4
    base="$work/${format}_${encoder}_${suffix}"
    if [ "$encoder" = scalar ]; then
        # shellcheck disable=SC2086 # $extra is empty or a space-separated flag list
        zig-out/bin/bc7enc --pixel-format "$format" --bc7-encoder scalar $extra \
            "$image" -o "$base.dds" >/dev/null
    else
        # shellcheck disable=SC2086 # $extra is empty or a space-separated flag list
        zig-out/bin/bc7enc --pixel-format "$format" $extra "$image" \
            -o "$base.dds" >/dev/null
    fi
    # A single-level DDS has a 148-byte DX10 header.
    tail -c +149 "$base.dds" > "$base.bin"
}

saving_pct() {
    uv run --no-project python - "$1" "$2" <<'PY'
import sys
a, b = int(sys.argv[1]), int(sys.argv[2])
print(f"{100.0 * (a - b) / a:.2f}" if a else "0.00")
PY
}

measure() {
    format=$1
    label=$2
    encoder=$3
    channel=$4

    encode "$format" "$encoder" "" plain
    encode "$format" "$encoder" "--rdo-lambda $lambda --rdo-lookback 128" rdo

    # The payload is one level, padded to whole blocks. An empty file is a
    # multiple of the block size, and the size script would print a 0% saving
    # for it before psnr could refuse the length.
    case "$format" in
        bc1|bc4) block_bytes=8 ;;
        *) block_bytes=16 ;;
    esac
    expect=$((((width + 3) / 4) * ((height + 3) / 4) * block_bytes))
    for suffix in plain rdo; do
        got=$(wc -c <"$work/${format}_${encoder}_${suffix}.bin" | tr -d '[:space:]')
        if [ "$got" -ne "$expect" ]; then
            echo "measure-rdo: $label $suffix is $got bytes, ${width}x${height} $format is $expect; this run decides nothing" >&2
            exit 1
        fi
    done

    uv run --no-project python - \
        "$work/${format}_${encoder}_plain.bin" "$work/${format}_${encoder}_rdo.bin" \
        > "$work/sizes.txt" <<'PY'
import sys
import zlib

plain = open(sys.argv[1], "rb").read()
rdo = open(sys.argv[2], "rb").read()
a = len(zlib.compress(plain, 9))
b = len(zlib.compress(rdo, 9))
saving = 100.0 * (a - b) / a if a else 0.0
print(a, b, f"{saving:.2f}")
PY
    read -r base_bytes rdo_bytes zlib_saving < "$work/sizes.txt"

    printf '%-10s %10s %10s %7s%%' "$label" "$base_bytes" "$rdo_bytes" "$zlib_saving"

    if [ "$have_zstd" = yes ]; then
        # A pipeline's status is the last command's, and this script is
        # /bin/sh: a failing zstd would be reported as an empty size. Write
        # the compressed bytes first so set -e sees zstd's status.
        zstd -19 -c "$work/${format}_${encoder}_plain.bin" >"$work/zplain.zst" 2>/dev/null
        zstd -19 -c "$work/${format}_${encoder}_rdo.bin" >"$work/zrdo.zst" 2>/dev/null
        zbase=$(wc -c <"$work/zplain.zst" | tr -d '[:space:]')
        zrdo=$(wc -c <"$work/zrdo.zst" | tr -d '[:space:]')
        zsaving=$(saving_pct "$zbase" "$zrdo")
        printf ' %10s %10s %7s%%' "$zbase" "$zrdo" "$zsaving"
    fi
    printf '\n'

    base_psnr=$(zig-out/bin/psnr --format "$format" --channel "$channel" "$raw" "$width" "$height" "$work/${format}_${encoder}_plain.bin")
    rdo_psnr=$(zig-out/bin/psnr --format "$format" --channel "$channel" "$raw" "$width" "$height" "$work/${format}_${encoder}_rdo.bin")
    printf '  %-10s plain psnr: %s' "$label" "$base_psnr"
    printf '  %-10s rdo   psnr: %s\n' "$label" "$rdo_psnr"
}

# Publish only after all six cases have their sizes and PSNR. A failed
# encode or PSNR command exits under set -e and leaves no partial table.
{
    measure bc1 bc1 bc7e rgb
    measure bc3 bc3 bc7e rgba
    measure bc4 bc4 bc7e r
    measure bc5 bc5 bc7e rg
    measure bc7 bc7e bc7e rgba
    measure bc7 scalar-bc7 scalar rgba
} >"$work/rows"

printf 'lambda %s, %sx%s, %s\n' "$lambda" "$width" "$height" "$image"
printf '%-10s %10s %10s %8s' "format" "zlib-9" "rdo" "saving"
if [ "$have_zstd" = yes ]; then
    printf ' %10s %10s %8s' "zstd-19" "rdo" "saving"
fi
printf '\n'
cat "$work/rows"
