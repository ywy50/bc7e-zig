#!/bin/bash
# Compare the DDS and KTX2 writers using the Khronos ktx tool.
#
#   KTX=/path/to/ktx tools/compare-containers.sh [IMAGE]
#
# IMAGE defaults to the committed 128x64 picture. A second, odd-size picture is
# generated from it so the padded block grid is covered, and every format runs
# twice: as linear data and with --srgb. For each configuration the script
# encodes the mip chain twice, checks the KTX2 with `ktx validate`, checks that
# both containers declare the format the flags imply, extracts each level raw
# with `ktx extract`, and compares it with the DDS level (DDS stores level 0
# first). A single-level encode is checked too, so a file without mips is
# covered. It needs the KTX-Software CLI; set KTX when it is not on PATH.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
# shellcheck source=tools/im-compat.sh
. "$root/tools/im-compat.sh"
ktx=${KTX:-ktx}
command -v "$ktx" >/dev/null 2>&1 || { echo "compare-containers: ktx is not on PATH; set KTX" >&2; exit 1; }
image=${1:-src/bc7e/fixtures/mixed_128x64.png}
zig build -Doptimize=ReleaseFast

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

read -r width height <<EOF
$(magick identify -format '%w %h' "$image")
EOF
# An odd size on both axes, which is where padding, the mip halving and the
# DDS linear-size field are easiest to get wrong, plus the two shapes where one
# axis stays 1 for every level of the chain.
odd_width=13
odd_height=9
magick "$image" -resize "${odd_width}x${odd_height}!" "$work/odd.png"
magick "$image" -resize "1x64!" "$work/thin.png"
magick "$image" -resize "64x1!" "$work/wide.png"
cp "$image" "$work/even.png"

fail=0

# name | pixel format | extra flags | block bytes | linear vkFormat | srgb vkFormat | linear DXGI | srgb DXGI
formats=(
    "bc7|bc7||16|VK_FORMAT_BC7_UNORM_BLOCK|VK_FORMAT_BC7_SRGB_BLOCK|98|99"
    "bc1|bc1||8|VK_FORMAT_BC1_RGB_UNORM_BLOCK|VK_FORMAT_BC1_RGB_SRGB_BLOCK|71|72"
    "bc1_rgba|bc1|--bc1-3color|8|VK_FORMAT_BC1_RGBA_UNORM_BLOCK|VK_FORMAT_BC1_RGBA_SRGB_BLOCK|71|72"
    "bc3|bc3||16|VK_FORMAT_BC3_UNORM_BLOCK|VK_FORMAT_BC3_SRGB_BLOCK|77|78"
    "bc4|bc4||8|VK_FORMAT_BC4_UNORM_BLOCK|VK_FORMAT_BC4_UNORM_BLOCK|80|80"
    "bc5|bc5||16|VK_FORMAT_BC5_UNORM_BLOCK|VK_FORMAT_BC5_UNORM_BLOCK|83|83"
)

# check_levels LABEL DDS KTX2 WIDTH HEIGHT BLOCK_BYTES LEVELS
check_levels() {
    local label=$1 dds=$2 container=$3 w=$4 h=$5 block_bytes=$6 levels=$7
    local offset=148 level=0 bad=0
    while true; do
        local lw=$((w >> level))
        local lh=$((h >> level))
        [ "$lw" -lt 1 ] && lw=1
        [ "$lh" -lt 1 ] && lh=1
        local bytes=$((((lw + 3) / 4) * ((lh + 3) / 4) * block_bytes))
        "$ktx" extract --raw --level "$level" "$container" "$work/level.raw" >/dev/null 2>&1
        if ! cmp -s -n "$bytes" -i "$offset":0 "$dds" "$work/level.raw"; then
            echo "DIFF $label level $level"
            fail=$((fail + 1))
            bad=1
        fi
        offset=$((offset + bytes))
        level=$((level + 1))
        if [ "$level" -ge "$levels" ]; then break; fi
    done
    [ "$bad" -eq 0 ] && echo "OK   $label levels 0..$((levels - 1))"
}

# The chain length a full mip chain from these dimensions has: the larger axis
# halved down to 1.
chain_levels() {
    local largest=$1 count=1
    while [ "$largest" -gt 1 ]; do
        largest=$((largest / 2))
        count=$((count + 1))
    done
    echo "$count"
}

for picture in "$work/even.png" "$work/odd.png" "$work/thin.png" "$work/wide.png"; do
    read -r w h <<EOF
$(magick identify -format '%w %h' "$picture")
EOF
    picture_name=$(basename "$picture" .png)
    for entry in "${formats[@]}"; do
        IFS='|' read -r name format extra block_bytes linear_vk srgb_vk linear_dxgi srgb_dxgi <<EOF
$entry
EOF
        for metric in linear srgb; do
            srgb_flag=""
            want_vk=$linear_vk
            want_dxgi=$linear_dxgi
            if [ "$metric" = srgb ]; then
                srgb_flag=--srgb
                want_vk=$srgb_vk
                want_dxgi=$srgb_dxgi
            fi
            label="$picture_name $name $metric"
            base="$work/$picture_name-$name-$metric"

            # shellcheck disable=SC2086 # $extra and $srgb_flag are empty or one flag word
            zig-out/bin/bc7enc --pixel-format "$format" $extra $srgb_flag --mips "$picture" -o "$base.dds" >/dev/null
            # shellcheck disable=SC2086 # $extra and $srgb_flag are empty or one flag word
            zig-out/bin/bc7enc --pixel-format "$format" $extra $srgb_flag --mips "$picture" -o "$base.ktx2" >/dev/null

            if ! "$ktx" validate "$base.ktx2" >/dev/null 2>&1; then
                echo "FAIL $label: ktx validate"
                fail=$((fail + 1))
                continue
            fi
            got_vk=$("$ktx" info "$base.ktx2" 2>/dev/null | awk '/vkFormat:/ {print $2}')
            if [ "$got_vk" != "$want_vk" ]; then
                echo "FAIL $label: vkFormat $got_vk, wanted $want_vk"
                fail=$((fail + 1))
            fi
            got_dxgi=$(od -An -tu4 -j128 -N4 "$base.dds" | tr -d ' ')
            if [ "$got_dxgi" != "$want_dxgi" ]; then
                echo "FAIL $label: DXGI $got_dxgi, wanted $want_dxgi"
                fail=$((fail + 1))
            fi

            check_levels "$label" "$base.dds" "$base.ktx2" "$w" "$h" "$block_bytes" "$(chain_levels $((w > h ? w : h)))"
        done
    done
done

# One file without mips, in each container, so a single-level encode is checked
# for its level count as well as its bytes.
for format in bc7 bc1; do
    zig-out/bin/bc7enc --pixel-format "$format" --srgb "$work/even.png" -o "$work/single-$format.dds" >/dev/null
    zig-out/bin/bc7enc --pixel-format "$format" --srgb "$work/even.png" -o "$work/single-$format.ktx2" >/dev/null
    if ! "$ktx" validate "$work/single-$format.ktx2" >/dev/null 2>&1; then
        echo "FAIL single $format: ktx validate"
        fail=$((fail + 1))
        continue
    fi
    levels_ktx=$("$ktx" info "$work/single-$format.ktx2" 2>/dev/null | awk '/levelCount:/ {print $2}')
    if [ "$levels_ktx" != "1" ]; then
        echo "FAIL single $format: KTX2 levelCount $levels_ktx"
        fail=$((fail + 1))
    fi
    levels_dds=$(od -An -tu4 -j28 -N4 "$work/single-$format.dds" | tr -d ' ')
    if [ "$levels_dds" != "1" ]; then
        echo "FAIL single $format: DDS mip count $levels_dds"
        fail=$((fail + 1))
    fi
    block_bytes=16
    [ "$format" = bc1 ] && block_bytes=8
    check_levels "single $format" "$work/single-$format.dds" "$work/single-$format.ktx2" "$width" "$height" "$block_bytes" 1
done

echo "failures=$fail"
[ "$fail" -eq 0 ]
