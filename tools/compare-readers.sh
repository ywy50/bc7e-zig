#!/bin/bash
# Read containers this tool did not write.
#
#   KTX=/path/to/ktx tools/compare-readers.sh [IMAGE]
#
# The writer's own checks (`tools/compare-containers.sh`) ask the Khronos tool
# whether the files are valid. This one asks the opposite question: does this
# tool's reader take a KTX2 that libktx wrote? For every format it wraps the
# port's own payload with `ktx create --raw` — which puts a key/value block
# between the DFD and the level data, and its own DFD — and measures the result
# with `psnr`, which parses the header and reads level 0 through
# `ktx2.parseHeader`. The measurement must equal the one from the DDS holding
# the same payload, so a reader that accepted the file but read the wrong
# bytes would still fail.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
# shellcheck source=tools/im-compat.sh
. "$root/tools/im-compat.sh"
ktx=${KTX:-ktx}
command -v "$ktx" >/dev/null 2>&1 || { echo "compare-readers: ktx is not on PATH; set KTX" >&2; exit 1; }
have_imagemagick || { echo "compare-readers: ImageMagick (magick or convert) is required" >&2; exit 1; }
image=${1:-src/bc7e/fixtures/mixed_128x64.png}

zig build -Doptimize=ReleaseFast
zig build psnr

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

read -r width height <<EOF
$(magick identify -format '%w %h' "$image")
EOF
magick "$image" -depth 8 rgba:"$work/src.rgba"

fail=0
while IFS='|' read -r name psfmt vkfmt extra; do
    # shellcheck disable=SC2086 # $extra is empty or one flag, and must vanish when empty
    zig-out/bin/bc7enc --pixel-format "$psfmt" $extra "$image" -o "$work/$name.dds" >/dev/null
    # The DX10 header is 148 bytes; the rest is level 0's payload.
    tail -c "+149" "$work/$name.dds" >"$work/$name.blocks"
    if ! "$ktx" create --format "$vkfmt" --raw --width "$width" --height "$height" \
        "$work/$name.blocks" "$work/$name.ktx2" >/dev/null 2>&1; then
        echo "SKIP $name: ktx create refused $vkfmt"
        continue
    fi
    ours=$(zig-out/bin/psnr --format "$psfmt" "$work/src.rgba" "$width" "$height" "$work/$name.dds" 2>&1) || {
        echo "FAIL $name: psnr could not read the DDS it wrote"
        fail=$((fail + 1))
        continue
    }
    theirs=$(zig-out/bin/psnr --format "$psfmt" "$work/src.rgba" "$width" "$height" "$work/$name.ktx2" 2>&1) || {
        echo "FAIL $name: this reader refused a KTX2 that ktx wrote"
        fail=$((fail + 1))
        continue
    }
    if [ "$ours" != "$theirs" ]; then
        echo "FAIL $name: the two reads disagree"
        echo "  ours:   $ours"
        echo "  theirs: $theirs"
        fail=$((fail + 1))
        continue
    fi
    echo "OK   $name: $theirs"
done <<'EOF'
bc1|bc1|BC1_RGB_UNORM_BLOCK|
bc1_rgba|bc1|BC1_RGBA_UNORM_BLOCK|--bc1-3color
bc3|bc3|BC3_UNORM_BLOCK|
bc4|bc4|BC4_UNORM_BLOCK|
bc5|bc5|BC5_UNORM_BLOCK|
bc7|bc7|BC7_UNORM_BLOCK|
EOF

echo "failures=$fail"
[ "$fail" -eq 0 ]
