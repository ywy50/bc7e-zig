#!/bin/bash
# Compare the BC3/BC4/BC5 endpoint-search options with the reference encoder.
#
#   tools/compare-bc45.sh [REFERENCE]
#
# REFERENCE defaults to zig-out/reference/bc7enc. Each case runs the upstream
# option and this port's equivalent over the committed 128x64 image and
# compares the block payload; the DDS headers differ by design, so the payload
# is read from the end of each file.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
# shellcheck source=tools/im-compat.sh
. "$root/tools/im-compat.sh"
ref=${1:-zig-out/reference/bc7enc}
[ -x "$ref" ] || { echo "compare-bc45: $ref is missing; run tools/build-reference.sh" >&2; exit 1; }
zig build -Doptimize=ReleaseFast

image=src/bc7e/fixtures/mixed_128x64.png
tool=zig-out/bin/bc7enc
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# name:upstream-format:upstream-flag:our-format:our-flag:block-bytes
cases='bc1-default:-1::bc1:--bc1-3color --bc1-transparent-black:8
bc1-nvidia:-1:-n:bc1:--bc1-3color --bc1-transparent-black --bc1-approx nvidia:8
bc1-amd:-1:-m:bc1:--bc1-3color --bc1-transparent-black --bc1-approx amd:8
bc1-round4:-1:-r:bc1:--bc1-3color --bc1-transparent-black --bc1-approx ideal_round4:8
bc3-nvidia:-3:-n:bc3:--bc1-approx nvidia:16
bc3-default:-3::bc3::16
bc4-default:-4::bc4::8
bc5-default:-5::bc5::16
bc3-mode6:-3:-h6:bc3:--bc45-modes 6:16
bc3-mode8:-3:-h8:bc3:--bc45-modes 8:16
bc3-fast:-3:-hl:bc3:--bc45-hq off:16
bc4-mode6:-4:-h6:bc4:--bc45-modes 6:8
bc4-mode8:-4:-h8:bc4:--bc45-modes 8:8
bc4-fast:-4:-hl:bc4:--bc45-hq off:8
bc4-radius9:-4:-hr9:bc4:--bc45-radius 9:8
bc5-mode6:-5:-h6:bc5:--bc45-modes 6:16
bc5-mode8:-5:-h8:bc5:--bc45-modes 8:16
bc5-fast:-5:-hl:bc5:--bc45-hq off:16'

fail=0
while IFS=: read -r name up_format up_flag our_format our_flag block_bytes; do
    [ -n "$name" ] || continue
    payload=$((32 * 16 * block_bytes))
    "$ref" -q -g "$up_format" "$up_flag" "$image" "$work/ref.dds" >/dev/null 2>&1
    tail -c "$payload" "$work/ref.dds" >"$work/ref.bin"
    # shellcheck disable=SC2086 # $our_flag is empty or a space-separated flag list
    "$tool" --pixel-format "$our_format" $our_flag "$image" -o "$work/ours.dds" >/dev/null 2>&1
    tail -c "$payload" "$work/ours.dds" >"$work/ours.bin"
    if cmp -s "$work/ref.bin" "$work/ours.bin"; then
        echo "OK   $name"
    else
        n=$(cmp -l "$work/ref.bin" "$work/ours.bin" | wc -l)
        echo "DIFF $name bytes=$n"
        fail=$((fail + 1))
    fi
done <<EOF
$cases
EOF

# Two options act on the source image rather than on the encoder: `-y` reverses
# the rows before the encode, and `-aFILE` pastes a mask's green channel into
# alpha. Both change the payload upstream emits, so both are compared the same
# way. The mask is generated here, and upstream reads a copy because its
# argument handling can treat the name as an output and overwrite it.
if have_imagemagick; then
    magick -size 128x64 gradient: -depth 8 "$work/mask.png"
    cp "$work/mask.png" "$work/mask-upstream.png"
    source_case() {
        name=$1 up_flags=$2 our_flags=$3 block_bytes=$4
        payload=$((32 * 16 * block_bytes))
        # shellcheck disable=SC2086 # $up_flags is a space-separated flag list
        "$ref" -q -g $up_flags "$image" "$work/ref.dds" >/dev/null 2>&1
        tail -c "$payload" "$work/ref.dds" >"$work/ref.bin"
        # shellcheck disable=SC2086 # $our_flags is a space-separated flag list
        "$tool" $our_flags "$image" -o "$work/ours.dds" >/dev/null 2>&1
        tail -c "$payload" "$work/ours.dds" >"$work/ours.bin"
        if cmp -s "$work/ref.bin" "$work/ours.bin"; then
            echo "OK   $name"
        else
            n=$(cmp -l "$work/ref.bin" "$work/ours.bin" | wc -l)
            echo "DIFF $name bytes=$n"
            fail=$((fail + 1))
        fi
    }
    source_case "bc1-flip-y" "-y -1" "--pixel-format bc1 --bc1-3color --bc1-transparent-black --flip-y" 8
    source_case "bc3-flip-y" "-y -3" "--pixel-format bc3 --flip-y" 16
    source_case "bc7-flip-y" "-y" "--flip-y" 16
    source_case "bc3-alpha-from" "-3 -a$work/mask-upstream.png" "--pixel-format bc3 --alpha-from $work/mask.png" 16
else
    echo "SKIP the source-option cases: ImageMagick is not installed"
fi

if [ "$fail" -ne 0 ]; then
    echo "failures=$fail"
    exit 1
fi
echo "failures=0"
