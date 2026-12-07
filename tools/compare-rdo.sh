#!/bin/bash
# Compare this port's RDO bytes with the upstream encoder's, every format.
#
#   tools/compare-rdo.sh [IMAGE...]
#
# Each IMAGE is a PNG. With no argument it runs the committed 128x64 fixture
# and, when ImageMagick is installed, its built-in 70x46 photographic image.
# Upstream is `zig-out/reference/bc7enc`, the SSE2 build, because that is the
# lane count the bc7e port matches; build it with tools/build-reference.sh.
#
# Both sides encode at lambda 1.0 with upstream's default lookback, smooth
# scale, match and ultrasmooth settings. Upstream runs with -zt so its RDO is
# one sequential pass, which is the shape this port implements. BC1 is compared
# with --bc1-3color --bc1-transparent-black because upstream's RDO defaults
# enable both and this tool's defaults do not.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
# shellcheck source=tools/im-compat.sh
. "$root/tools/im-compat.sh"
ref=zig-out/reference/bc7enc
[ -x "$ref" ] || { echo "compare-rdo: $ref is missing; run tools/build-reference.sh" >&2; exit 1; }
zig build -Doptimize=ReleaseSafe

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

images=("$@")
if [ ${#images[@]} -eq 0 ]; then
    images=(src/bc7e/fixtures/mixed_128x64.png)
    if have_imagemagick; then
        magick rose: -depth 8 "$work/rose.png"
        images+=("$work/rose.png")
    else
        echo "SKIP rose: ImageMagick is not installed, so the 70x46 photographic image is not compared"
    fi
fi

fail=0

# compare LABEL UPSTREAM_FLAGS -- OURS_FLAGS
compare() {
    label=$1
    shift
    upstream=()
    while [ "$1" != "--" ]; do
        upstream+=("$1")
        shift
    done
    shift
    ours=("$@")

    "$ref" "${upstream[@]}" -z1.0 -zt -f -g -q "$image" "$work/up.dds" >/dev/null 2>&1
    # -zt is upstream's one-thread pass, so ours runs with --rdo-sequential too.
    zig-out/bin/bc7enc "${ours[@]}" --rdo-lambda 1.0 --rdo-sequential "$image" -o "$work/ours.dds" >/dev/null

    # A single-level DX10 DDS has a 148-byte header.
    tail -c +149 "$work/up.dds" > "$work/up.bin"
    tail -c +149 "$work/ours.dds" > "$work/ours.bin"
    if cmp -s "$work/up.bin" "$work/ours.bin"; then
        echo "OK   $(basename "$image") $label"
    else
        n=$(cmp -l "$work/up.bin" "$work/ours.bin" | wc -l)
        echo "DIFF $(basename "$image") $label bytes=$n"
        fail=$((fail + 1))
    fi
}

for image in "${images[@]}"; do
    [ -f "$image" ] || { echo "compare-rdo: $image is missing" >&2; exit 1; }
    compare bc1 -1 -- --pixel-format bc1 --bc1-3color --bc1-transparent-black
    compare bc3 -3 -- --pixel-format bc3
    compare bc4 -4 -- --pixel-format bc4
    compare bc5 -5 -- --pixel-format bc5
    compare bc7 -- --pixel-format bc7
    # Upstream slams perceptual off for BC7 when RDO is on, so this case must
    # equal the linear one and must not follow -s.
    compare "bc7 perceptual" -s -- --pixel-format bc7 --perceptual
    # The scalar reduced-entropy path under RDO, where upstream's dead
    # has-alpha flag still selects the opaque weights.
    compare "bc7 reduced entropy" -C -e -- --bc7-encoder scalar --reduced-entropy
    # The option surfaces: upstream's -n selects the BC1 decode for both the
    # encoder and RDO, and -X/-Y pick the BC4/BC5 channels.
    compare "bc1 nvidia" -1 -n -- --pixel-format bc1 --bc1-approx nvidia --bc1-3color --bc1-transparent-black
    compare "bc1 ideal_round4" -1 -r -- --pixel-format bc1 --bc1-approx ideal_round4 --bc1-3color --bc1-transparent-black
    compare "bc1 amd" -1 -m -- --pixel-format bc1 --bc1-approx amd --bc1-3color --bc1-transparent-black
    compare "bc4 channel 2" -4 -X2 -- --pixel-format bc4 --bc4-channel 2
    compare "bc5 channels 2,3" -5 -X2 -Y3 -- --pixel-format bc5 --bc5-channels 2,3
done

echo "failures=$fail"
[ "$fail" -eq 0 ]
