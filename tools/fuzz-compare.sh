#!/bin/bash
# Differential sweep: compare this port with the reference on random images.
#
#   tools/fuzz-compare.sh [ROUNDS] [REFERENCE]
#
# ROUNDS defaults to 4. Each round is a deterministic 64x64 RGBA image from a
# seeded generator plus a fixed set of odd sizes, so a mismatch names a seed
# rather than an unpredictable file. REFERENCE defaults to
# zig-out/reference/bc7enc (the SSE2 build).
#
# The matrix covers the shipped option surface: every bc7e preset and metric,
# the scalar encoder's five option sets, BC1 at four levels and three
# non-default approximations, BC3/BC4/BC5 with each endpoint order, the fast
# encoder and a radius search, and RDO for all five formats on the first image.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
rounds=${1:-4}
ref=${2:-zig-out/reference/bc7enc}
[ -x "$ref" ] || { echo "fuzz-compare: $ref is missing; run tools/build-reference.sh" >&2; exit 1; }
zig build -Doptimize=ReleaseFast

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

uv run --no-project python - "$work" "$rounds" <<'PY'
import random, struct, sys, zlib
from pathlib import Path

out = Path(sys.argv[1])
rounds = int(sys.argv[2])


def write(path, w, h, pixels):
    raw = b''.join(b'\x00' + bytes(pixels[y * w * 4:(y + 1) * w * 4]) for y in range(h))

    def chunk(tag, data):
        return (struct.pack('>I', len(data)) + tag + data +
                struct.pack('>I', zlib.crc32(tag + data) & 0xffffffff))

    ihdr = struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0)
    path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', ihdr) +
                     chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))


def image(w, h, seed):
    rng = random.Random(seed)
    pixels = bytearray()
    for _ in range(w * h):
        kind = rng.random()
        if kind < 0.2:
            pixels += bytes([rng.randrange(256)] * 4)
        elif kind < 0.4:
            pixels += bytes([rng.randrange(256)] * 3 + [rng.choice([0, 1, 127, 128, 254, 255])])
        else:
            pixels += bytes([rng.randrange(256) for _ in range(4)])
    return pixels


def alpha_mask(path, w, h, seed):
    """An RGB PNG whose green channel is the intended alpha.

    Red and blue differ from green so a port that took the wrong channel
    cannot match, and no fourth channel is written, so the mask carries its
    value only where the tool looks for it.
    """
    rng = random.Random(seed ^ 0xA5A5)
    rows = []
    for y in range(h):
        row = bytearray()
        for x in range(w):
            if (x + y) % 5 == 0:
                row += bytes([255, 0, 0])
            else:
                row += bytes([rng.randrange(256), (x * 7 + y * 11) % 256, rng.randrange(256)])
        rows.append(bytes(row))
    write_rgb(path, w, h, rows)


def write_rgb(path, w, h, rows):
    raw = b''.join(b'\x00' + row for row in rows)

    def chunk(tag, data):
        return (struct.pack('>I', len(data)) + tag + data +
                struct.pack('>I', zlib.crc32(tag + data) & 0xffffffff))

    ihdr = struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)
    path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', ihdr) +
                     chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))


def add_masks(name, w, h, seed):
    """A full-size mask and a smaller odd one, for the partial-cover rule."""
    alpha_mask(out / f'{name.name}.alpha.png', w, h, seed)
    alpha_mask(out / f'{name.name}.alpha_small.png', max(1, w // 2 + 1), max(1, h // 2), seed + 1)


manifest = []
for i in range(rounds):
    seed = 1000 + i
    w = h = 64
    name = out / f'random_{seed}_{w}x{h}.png'
    write(name, w, h, image(w, h, seed))
    add_masks(name, w, h, seed)
    manifest.append(f'{name} {w} {h}')
for w, h in ((5, 3), (7, 5), (13, 9), (1, 1), (3, 10), (1, 7), (7, 1)):
    seed = 5000 + w * 100 + h
    name = out / f'random_{seed}_{w}x{h}.png'
    write(name, w, h, image(w, h, seed))
    add_masks(name, w, h, seed)
    manifest.append(f'{name} {w} {h}')

# One 16x16 image whose 16 blocks are curated extremes: opaque black and
# white, single-colour blocks, a transparent one, a checker, grey and alpha
# ramps, the mode 1 p-bit boundary, near-black and near-white values.
patterns = [
    [(0, 0, 0, 255)] * 16,
    [(255, 255, 255, 255)] * 16,
    [(255, 0, 0, 255)] * 16,
    [(0, 255, 0, 0)] * 16,
    [(0, 0, 0, 0), (255, 255, 255, 255)] * 8,
    [(v, v, v, v) for v in range(0, 256, 16)],
    [(253, 253, 253, 255), (255, 255, 255, 255)] * 8,
    [(0, 0, 0, i * 17) for i in range(16)],
    [(i * 17, i * 17, i * 17, 255) for i in range(16)],
    [(0, 0, 0, 255), (1, 1, 1, 255)] * 8,
    [(255, 255, 255, 254)] * 16,
    [(128, 64, 32, 0)] * 16,
    [(0, 0, 0, 255)] * 8 + [(255, 255, 255, 0)] * 8,
    [(1, 2, 3, 4)] * 16,
    [(250, 251, 252, 253)] * 16,
    [(i * 16, (15 - i) * 16, i * 8, 255) for i in range(16)],
]
pixels = bytearray()
for by in range(4):
    for y in range(4):
        for bx in range(4):
            block = patterns[by * 4 + bx]
            for x in range(4):
                pixels += bytes(block[y * 4 + x])
name = out / 'extremes_16x16.png'
write(name, 16, 16, pixels)
add_masks(name, 16, 16, 7777)
manifest.append(f'{name} 16 16')
(out / 'manifest').write_text('\n'.join(manifest) + '\n')
PY

fail=0
check() {
    label=$1
    payload=$2
    shift 2
    upstream=()
    while [ "$1" != "--" ]; do
        upstream+=("$1")
        shift
    done
    shift

    "$ref" -q -g "${upstream[@]}" "$image" "$work/ref.dds" >/dev/null 2>&1
    zig-out/bin/bc7enc "$@" "$image" -o "$work/ours.dds" >/dev/null
    tail -c "$payload" "$work/ref.dds" >"$work/ref.bin"
    tail -c "$payload" "$work/ours.dds" >"$work/ours.bin"
    if cmp -s "$work/ref.bin" "$work/ours.bin"; then
        return
    fi
    n=$(cmp -l "$work/ref.bin" "$work/ours.bin" | wc -l)
    echo "DIFF $(basename "$image") $label bytes=$n"
    fail=$((fail + 1))
}

rdo_done=0
odd_rdo_done=0
while read -r image w h; do
    blocks_x=$(((w + 3) / 4))
    blocks_y=$(((h + 3) / 4))
    blocks=$((blocks_x * blocks_y))
    bytes8=$((blocks * 8))
    bytes16=$((blocks * 16))

    for preset in 0 1 2 3 4 5 6; do
        for metric in linear perceptual; do
            upstream_flags=()
            ours_flags=()
            if [ "$metric" = perceptual ]; then
                upstream_flags=(-s)
                ours_flags=(--perceptual)
            fi
            check "bc7 p=$preset $metric" "$bytes16" -u"$preset" "${upstream_flags[@]}" -- \
                -u "$preset" "${ours_flags[@]}" --pixel-format bc7
        done
    done

    check scalar-default "$bytes16" -C -- --bc7-encoder scalar
    check scalar-reduced-entropy "$bytes16" -C -e -- --bc7-encoder scalar --reduced-entropy
    check scalar-mode6 "$bytes16" -C -6 -- --bc7-encoder scalar --scalar-mode6-only
    check scalar-uber2 "$bytes16" -C -u2 -- --bc7-encoder scalar --scalar-uber 2
    check scalar-partitions0 "$bytes16" -C -p0 -- --bc7-encoder scalar --scalar-max-partitions 0

    for level in 0 5 10 18 19; do
        check "bc1 level $level" "$bytes8" -1 -L"$level" -- \
            --pixel-format bc1 --bc1-level "$level" --bc1-3color --bc1-transparent-black
    done
    # Upstream's -b disables the black-pixel rule, -c the three-colour rule.
    check bc1-3color-only "$bytes8" -1 -b -- --pixel-format bc1 --bc1-3color
    check bc1-black-only "$bytes8" -1 -c -- --pixel-format bc1 --bc1-transparent-black
    check bc1-flags-off "$bytes8" -1 -c -b -- --pixel-format bc1
    check scalar-reduced-mode6 "$bytes16" -C -e -6 -- \
        --bc7-encoder scalar --reduced-entropy --scalar-mode6-only
    # Upstream's -zw, -zp, -zq and -zo each turn one reduced-entropy weight off.
    check scalar-reduced-no-weight-modes "$bytes16" -C -e -zw -- \
        --bc7-encoder scalar --reduced-entropy --reduced-weight-modes off
    check scalar-reduced-no-low-freq "$bytes16" -C -e -zp -- \
        --bc7-encoder scalar --reduced-entropy --reduced-low-freq-partitions off
    check scalar-reduced-no-quant-mode6 "$bytes16" -C -e -zq -- \
        --bc7-encoder scalar --reduced-entropy --reduced-quant-mode6 off
    check scalar-reduced-no-pbit1 "$bytes16" -C -e -zo -- \
        --bc7-encoder scalar --reduced-entropy --reduced-pbit1-weighting off
    check bc1-nvidia "$bytes8" -1 -n -- \
        --pixel-format bc1 --bc1-approx nvidia --bc1-3color --bc1-transparent-black
    check bc1-amd "$bytes8" -1 -m -- \
        --pixel-format bc1 --bc1-approx amd --bc1-3color --bc1-transparent-black
    check bc1-round4 "$bytes8" -1 -r -- \
        --pixel-format bc1 --bc1-approx ideal_round4 --bc1-3color --bc1-transparent-black

    check bc3 "$bytes16" -3 -- --pixel-format bc3
    check bc3-mode6 "$bytes16" -3 -h6 -- --pixel-format bc3 --bc45-modes 6
    check bc3-mode8 "$bytes16" -3 -h8 -- --pixel-format bc3 --bc45-modes 8
    check bc3-fast "$bytes16" -3 -hl -- --pixel-format bc3 --bc45-hq off
    check bc3-radius9 "$bytes16" -3 -hr9 -- --pixel-format bc3 --bc45-radius 9

    # Upstream's -a takes its filename attached (-aFILE); the mask's green
    # channel becomes the source's alpha over the shared top-left area. The
    # second case adds -y, which upstream applies after the mask: the two must
    # move together.
    alpha_full="$image.alpha.png"
    alpha_small="$image.alpha_small.png"
    check "alpha full bc7" "$bytes16" -u2 -a"$alpha_full" -- \
        -u 2 --pixel-format bc7 --alpha-from "$alpha_full"
    check "alpha small bc3 flipped" "$bytes16" -3 -y -a"$alpha_small" -- \
        --pixel-format bc3 --alpha-from "$alpha_small" --flip-y

    check bc4 "$bytes8" -4 -- --pixel-format bc4
    check bc4-green "$bytes8" -4 -X1 -- --pixel-format bc4 --bc4-channel 1
    check bc4-mode6 "$bytes8" -4 -h6 -- --pixel-format bc4 --bc45-modes 6
    check bc4-fast "$bytes8" -4 -hl -- --pixel-format bc4 --bc45-hq off
    check bc4-radius0 "$bytes8" -4 -hr0 -- --pixel-format bc4 --bc45-radius 0

    check bc5 "$bytes16" -5 -- --pixel-format bc5
    check bc5-blue-alpha "$bytes16" -5 -X2 -Y3 -- --pixel-format bc5 --bc5-channels 2,3
    check bc5-mode8 "$bytes16" -5 -h8 -- --pixel-format bc5 --bc45-modes 8
    check bc5-radius32 "$bytes16" -5 -hr32 -- --pixel-format bc5 --bc45-radius 32

    if [ "$rdo_done" -eq 0 ]; then        rdo_done=1
        check "rdo bc1" "$bytes8" -1 -z1.0 -zt -f -- \
            --pixel-format bc1 --bc1-3color --bc1-transparent-black --rdo-lambda 1.0 --rdo-sequential
        check "rdo bc3" "$bytes16" -3 -z1.0 -zt -f -- --pixel-format bc3 --rdo-lambda 1.0 --rdo-sequential
        check "rdo bc4" "$bytes8" -4 -z1.0 -zt -f -- --pixel-format bc4 --rdo-lambda 1.0 --rdo-sequential
        check "rdo bc5" "$bytes16" -5 -z1.0 -zt -f -- --pixel-format bc5 --rdo-lambda 1.0 --rdo-sequential
        check "rdo bc7" "$bytes16" -z1.0 -zt -f -- --pixel-format bc7 --rdo-lambda 1.0 --rdo-sequential
        check "rdo bc7 reduced entropy" "$bytes16" -C -e -z1.0 -zt -f -- \
            --bc7-encoder scalar --reduced-entropy --rdo-lambda 1.0 --rdo-sequential
    fi

    # RDO again on an odd size: the padded block grid is where the post-process
    # can diverge from upstream.
    if [ "$odd_rdo_done" -eq 0 ] && { [ $((w % 4)) -ne 0 ] || [ $((h % 4)) -ne 0 ]; }; then
        odd_rdo_done=1
        check "rdo odd bc1" "$bytes8" -1 -z1.0 -zt -f -- \
            --pixel-format bc1 --bc1-3color --bc1-transparent-black --rdo-lambda 1.0 --rdo-sequential
        check "rdo odd bc3" "$bytes16" -3 -z1.0 -zt -f -- --pixel-format bc3 --rdo-lambda 1.0 --rdo-sequential
        check "rdo odd bc4" "$bytes8" -4 -z1.0 -zt -f -- --pixel-format bc4 --rdo-lambda 1.0 --rdo-sequential
        check "rdo odd bc5" "$bytes16" -5 -z1.0 -zt -f -- --pixel-format bc5 --rdo-lambda 1.0 --rdo-sequential
        check "rdo odd bc7" "$bytes16" -z1.0 -zt -f -- --pixel-format bc7 --rdo-lambda 1.0 --rdo-sequential
    fi
done <"$work/manifest"

echo "failures=$fail"
[ "$fail" -eq 0 ]
