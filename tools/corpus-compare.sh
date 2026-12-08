#!/bin/bash
# Compare the tool with the original over a set of pictures, and check what it
# writes with decoders and a validator that are not its own.
#
#   tools/corpus-compare.sh [PHOTO.png ...]
#
# The set is built here with ImageMagick: its built-in photograph plus any
# PHOTO given, a flat colour, two gradients, noise, cut-out and smooth alpha,
# sizes that are not a multiple of four, pictures that are not square, and
# every square from 1 to 8 texels a side. For each picture it prints:
#
#   closeness  RGBA PSNR at each bc7e preset, and in brackets the difference
#              from the original's AVX2 build — the binary upstream's CMake
#              project produces — measured with the same decoder;
#   bytes      whether the blocks equal the original's SSE2 build, the
#              exactness oracle, at every preset and both metrics;
#   RDO        the payload's zstd -19 size without and with --rdo-lambda 1.0,
#              the PSNR it costs, and whether the RDO blocks equal the
#              original's;
#   outside    the DDS decoded by texture2ddecoder and by the graphics card
#              (tools/decode-outside.py), and by ImageMagick where the picture
#              has no clipped edge block, against the tool's own decode — BC7
#              and, at one quick setting, BC1, BC3, BC4 and BC5; and `ktx validate` on a KTX2 with a full mip
#              chain, when KTX names the Khronos tool or `ktx` is on PATH.
#
# It needs the reference builds (tools/build-reference.sh), ImageMagick, zstd
# and uv. A check whose tool is missing prints "not checked", never a pass.
set -eu
set -o pipefail

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
# shellcheck source=tools/im-compat.sh
. "$root/tools/im-compat.sh"
tool=zig-out/bin/bc7enc
psnr=zig-out/bin/psnr
sse2=zig-out/reference/bc7enc
avx2=zig-out/reference/bc7enc_avx2
for need in "$tool" "$psnr" "$sse2" "$avx2"; do
    [ -x "$need" ] || { echo "corpus-compare: $need is missing; run zig build, zig build psnr and tools/build-reference.sh" >&2; exit 1; }
done
ktx=${KTX:-ktx}
command -v "$ktx" >/dev/null 2>&1 || ktx=

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
set=$work/set
mkdir -p "$set"

# The pictures, all 8 bits a channel: the two PNG readers reduce a 16-bit sample
# differently (docs/contracts/png-input.md), which would compare the readers
# and not the encoders. Names sort in the order they are listed.
magick rose: -depth 8 "$set/10-photo-rose.png"
n=11
for photo in "$@"; do
    magick "$photo" -strip -depth 8 "$set/$n-photo-$(basename "${photo%.*}").png"
    n=$((n + 1))
done
magick -size 64x64 xc:'rgb(200,30,60)' -depth 8 "$set/30-flat.png"
magick -size 128x128 gradient:red-blue -depth 8 "$set/31-gradient.png"
magick -size 128x128 -define gradient:angle=45 gradient:'rgb(10,200,40)-rgb(250,240,20)' -depth 8 "$set/32-gradient-diagonal.png"
magick -size 96x96 xc: -seed 7 +noise Random -depth 8 "$set/33-noise.png"
magick rose: \( -size 70x46 radial-gradient:white-black -threshold 45% \) -alpha off -compose CopyOpacity -composite -depth 8 "$set/40-alpha-cutout.png"
magick rose: \( -size 70x46 radial-gradient:white-black \) -alpha off -compose CopyOpacity -composite -depth 8 "$set/41-alpha-smooth.png"
magick rose: -resize '13x9!' -depth 8 "$set/50-odd-13x9.png"
magick rose: -resize '127x65!' -depth 8 "$set/51-odd-127x65.png"
magick rose: -resize '256x16!' -depth 8 "$set/52-wide-256x16.png"
magick rose: -resize '8x200!' -depth 8 "$set/53-tall-8x200.png"
for side in 1 2 3 4 5 6 7 8; do
    magick rose: -resize "${side}x${side}!" -depth 8 "$set/6$side-tiny-${side}x${side}.png"
done

payload() { tail -c +149 "$1"; }
# The measurement reads the blocks, not the container: the original's DDS for
# a picture under four texels a side declares no mip level, which psnr refuses.
rgba_psnr() {
    payload "$4" >"$work/measure.bin" || return
    local value status
    value=$("$psnr" --format bc7 "$1" "$2" "$3" "$work/measure.bin" | sed -n 's/.*rgba=\([^ ]*\) dB.*/\1/p') || {
        status=$?
        printf 'corpus-compare: PSNR measurement failed for %s (status %s)\n' "$4" "$status" >&2
        return "$status"
    }
    case "$value" in
        ''|*[[:space:]]*)
            printf 'corpus-compare: PSNR measurement produced no rgba figure for %s\n' "$4" >&2
            return 1
            ;;
    esac
    printf '%s\n' "$value"
}

cases=0
identical=0
outside_pictures=0
outside_bad=0
magick_bad=0
ktx_checked=0
ktx_bad=0
gpu_seen=
mip_levels=0
mip_bad=0
mip_no_gpu=0
other_bad=0
other_lines=
magick_checked=0
magick_names=
rdo_rows=

printf '## Closeness per preset\n\n'
printf 'RGBA PSNR in dB at each preset, linear metric; in brackets the difference from the original AVX2 build.\n\n'
printf '| Picture | Size | ultrafast | veryfast | fast | basic | slow | veryslow | slowest |\n|---|---|---|---|---|---|---|---|---|\n'
for png in "$set"/*.png; do
    name=$(basename "${png%.png}")
    name=${name#*-}
    read -r w h <<SIZE
$(magick identify -format '%w %h' "$png")
SIZE
    magick "$png" -depth 8 "rgba:$work/src.rgba"
    row="| $name | ${w}x${h} |"
    for p in 0 1 2 3 4 5 6; do
        for metric in linear perceptual; do
            flag=--linear
            ref_flag=
            if [ "$metric" = perceptual ]; then flag=--perceptual ref_flag=-s; fi
            "$tool" -u "$p" $flag "$png" -o "$work/ours.dds" >/dev/null
            "$sse2" -q -g -u"$p" $ref_flag "$png" "$work/sse2.dds" >/dev/null
            cases=$((cases + 1))
            if payload "$work/ours.dds" | cmp -s - <(payload "$work/sse2.dds"); then identical=$((identical + 1)); fi
            if [ "$metric" = linear ]; then
                "$avx2" -q -g -u"$p" "$png" "$work/avx2.dds" >/dev/null
                ours=$(rgba_psnr "$work/src.rgba" "$w" "$h" "$work/ours.dds")
                theirs=$(rgba_psnr "$work/src.rgba" "$w" "$h" "$work/avx2.dds")
                row="$row $(awk -v a="$ours" -v b="$theirs" 'BEGIN { if (a == "inf" || b == "inf") printf "%s (%s)", a, (a == b ? "=" : b); else printf "%.2f (%+.2f)", a, a - b }') |"
            fi
        done
    done
    printf '%s\n' "$row"

    # RDO at the default preset, one sequential pass on both sides.
    "$tool" "$png" -o "$work/plain.dds" --unpack "$work/unpacked.png" >/dev/null
    "$tool" --rdo-lambda 1.0 --rdo-sequential "$png" -o "$work/rdo.dds" >/dev/null
    "$sse2" -q -g -z1.0 -zt "$png" "$work/rdo-ref.dds" >/dev/null
    plain_size=$(payload "$work/plain.dds" | zstd -19 -c | wc -c)
    rdo_size=$(payload "$work/rdo.dds" | zstd -19 -c | wc -c)
    same=no
    if payload "$work/rdo.dds" | cmp -s - <(payload "$work/rdo-ref.dds"); then same=yes; fi
    # A combined assignment only returns the last substitution's status.
    payload_bytes=$(payload "$work/plain.dds" | wc -c)
    saved=$(awk -v a="$plain_size" -v b="$rdo_size" 'BEGIN { printf "%.1f%%", (a - b) * 100 / a }')
    plain_psnr=$(rgba_psnr "$work/src.rgba" "$w" "$h" "$work/plain.dds")
    rdo_psnr=$(rgba_psnr "$work/src.rgba" "$w" "$h" "$work/rdo.dds")
    rdo_rows="$rdo_rows| $name | $payload_bytes | $plain_size | $rdo_size | $saved | $plain_psnr | $rdo_psnr | $same |
"

    # Decoders that are not the tool's own.
    outside_pictures=$((outside_pictures + 1))
    line=$(uv run --quiet tools/decode-outside.py "$work/plain.dds" "$work/unpacked.png") || outside_bad=$((outside_bad + 1))
    case "$line" in *"gpu max="*) gpu_seen=${line#*\(} ;; esac
    case "$line" in *unavailable* | *skipped* | *gpu=failed*) gpu_missing=1 ;; esac
    # Every level of a mip chain, not only the top one.
    level=0
    lw=$w
    lh=$h
    while :; do
        "$tool" --preset fast --mips "$png" -o "$work/chain.dds" --unpack "$work/level.png" --unpack-level "$level" >/dev/null
        mip_levels=$((mip_levels + 1))
        line=$(uv run --quiet tools/decode-outside.py --level "$level" "$work/chain.dds" "$work/level.png") || mip_bad=$((mip_bad + 1))
        case "$line" in *"gpu max="*) ;; *) mip_no_gpu=$((mip_no_gpu + 1)) ;; esac
        [ "$lw" -le 1 ] && [ "$lh" -le 1 ] && break
        lw=$(((lw > 1) ? lw / 2 : 1))
        lh=$(((lh > 1) ? lh / 2 : 1))
        level=$((level + 1))
    done

    # The other four formats, through the same two outside decoders. BC1 and
    # BC3 are encoded for the ideal decode, which the software decoder
    # implements; a card rounds differently, by at most one.
    for format in bc1 bc3 bc4 bc5; do
        "$tool" --pixel-format "$format" --bc1-level 5 "$png" -o "$work/other.dds" --unpack "$work/other.png" >/dev/null
        line=$(uv run --quiet tools/decode-outside.py "$work/other.dds" "$work/other.png") || other_bad=$((other_bad + 1))
        other_lines="$other_lines$line
"
    done

    # ImageMagick's DDS reader misplaces texels in an edge block that the
    # picture clips: on a 70x46 picture it differs from the tool only in
    # columns 68 and 69, where the card and texture2ddecoder agree with the
    # tool. So it is a witness only where both sides are a multiple of four.
    if [ $((w % 4)) -eq 0 ] && [ $((h % 4)) -eq 0 ]; then
        magick_checked=$((magick_checked + 1))
        magick "$work/plain.dds" -depth 8 "rgba:$work/magick.rgba"
        magick "$work/unpacked.png" -depth 8 "rgba:$work/own.rgba"
        cmp -s "$work/magick.rgba" "$work/own.rgba" || { magick_bad=$((magick_bad + 1)); magick_names="$magick_names $name"; }
    fi

    if [ -n "$ktx" ]; then
        for space in "" --srgb; do
            "$tool" --preset fast --mips $space "$png" -o "$work/chain.ktx2" >/dev/null
            ktx_checked=$((ktx_checked + 1))
            "$ktx" validate "$work/chain.ktx2" >/dev/null 2>&1 || ktx_bad=$((ktx_bad + 1))
        done
    fi
done

printf '\n## Bytes\n\n%d of %d encodes (every picture, seven presets, two metrics) equal the original SSE2 build byte for byte.\n' "$identical" "$cases"

printf '\n## RDO\n\nSlowest preset, lambda 1.0, one sequential pass. Sizes in bytes; packed is zstd -19 of the blocks.\n\n'
printf '| Picture | BC7 payload bytes | Packed | Packed with RDO | Saved | PSNR | PSNR with RDO | RDO blocks equal the original |\n|---|---|---|---|---|---|---|---|\n%s' "$rdo_rows"

printf '\n## Outside decoders and validator\n\n'
printf -- '- texture2ddecoder, Pillow reading the DDS itself, and the graphics card against the tool'"'"'s own decode: %d of %d pictures differ.\n' "$outside_bad" "$outside_pictures"
if [ -n "$gpu_seen" ] && [ -z "${gpu_missing:-}" ]; then
    printf -- '- Graphics card: %s\n' "${gpu_seen%)}"
else
    printf -- '- Graphics card: GPU checks did not complete for every picture.\n'
fi
printf -- '- Every level of each picture'"'"'s BC7 mip chain through texture2ddecoder and the graphics card: %d of %d levels differ; the card decoded %d of them.\n' "$mip_bad" "$mip_levels" "$((mip_levels - mip_no_gpu))"
printf -- '- BC1, BC3, BC4 and BC5, largest difference over the pictures each decoder checked:\n'
printf '%s' "$other_lines" | awk -v pictures="$outside_pictures" '
    { for (i = 1; i <= NF; i++) { if ($i == "software") { split($(i + 1), a, "="); if (a[2] > soft[$1]) soft[$1] = a[2] + 0; seen[$1] = 1 }
                                  if ($i == "pillow") { split($(i + 1), c, "="); if (c[2] > pil[$1]) pil[$1] = c[2] + 0 }
                                  if ($i == "gpu" && $(i + 1) ~ /^max=[0-9]+$/) {
                                      split($(i + 1), b, "="); if (b[2] > card[$1]) card[$1] = b[2] + 0
                                      card_checked[$1]++
                                  } } }
    END {
        for (f in seen) {
            printf "  - %s: software %d, Pillow reading the DDS %d, ", f, soft[f], pil[f]
            if (card_checked[f])
                printf "graphics card %d (%d of %d pictures checked)\n", card[f], card_checked[f], pictures
            else
                print "graphics card not checked"
        }
    }' | sort
printf -- '- ImageMagick'"'"'s DDS reader against the tool'"'"'s own decode, on the %d pictures whose sides are multiples of four: %d differ:%s\n' "$magick_checked" "$magick_bad" "${magick_names:- none}"
if [ -n "$ktx" ]; then
    # shellcheck disable=SC2016 # backticks are markdown in the report, not command substitution
    printf -- '- `ktx validate` on a KTX2 with a full mip chain, linear and sRGB: %d of %d rejected.\n' "$ktx_bad" "$ktx_checked"
else
    # shellcheck disable=SC2016 # backticks are markdown in the report, not command substitution
    printf -- '- `ktx validate`: not checked; the Khronos tool is not installed.\n'
fi

failures=$(((cases - identical) + outside_bad + mip_bad + other_bad + magick_bad + ktx_bad))
printf '\nfailures=%d\n' "$failures"
[ "$failures" -eq 0 ]
