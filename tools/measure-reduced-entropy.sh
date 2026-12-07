#!/bin/sh
# Measure the deflate size and quality cost of the scalar BC7 encoder's
# reduced-entropy parameter set.
#
#   tools/measure-reduced-entropy.sh
#
# Encodes the committed 128x64 test image twice with the tool, first with the
# default scalar parameters and then with --reduced-entropy, keeps each DDS
# block payload, compresses both with zlib level 9, and prints the byte sizes,
# the saving and the decoded PSNR that tools/psnr.zig reports. The image has
# alpha regions. The tool still uses the opaque reduced-entropy weights:
# upstream never stores `m_has_alpha`, so that branch is the one this measures.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"

image=src/bc7e/fixtures/mixed_128x64.png
raw=src/bc7e/fixtures/mixed_128x64.rgba
width=128
height=64

# The saving is quoted as this picture. IHDR is the first chunk: 8-byte
# signature, 4-byte length, "IHDR", then big-endian width and height. Another
# size would be a different encode under the same name.
png_hdr=$(od -An -t x1 -N 24 "$image" | tr -d ' \n')
case "$png_hdr" in
    89504e470d0a1a0a0000000d494844520000008000000040) ;;
    *)
        echo "measure-reduced-entropy: $image is not a 128x64 PNG; not recording" >&2
        exit 1
        ;;
esac
rgba_bytes=$(wc -c <"$raw" | tr -d '[:space:]')
if [ "$rgba_bytes" -ne 32768 ]; then
    echo "measure-reduced-entropy: $raw is $rgba_bytes bytes, 128x64 RGBA is 32768; not recording" >&2
    exit 1
fi

zig build -Doptimize=ReleaseSafe
zig build psnr -Doptimize=ReleaseSafe

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

zig-out/bin/bc7enc --bc7-encoder scalar "$image" -o "$work/default.dds" >/dev/null
zig-out/bin/bc7enc --bc7-encoder scalar --reduced-entropy "$image" -o "$work/reduced.dds" >/dev/null

# A single-level DDS has a 148-byte DX10 header; the rest is the block payload.
tail -c +149 "$work/default.dds" >"$work/default.bin"
tail -c +149 "$work/reduced.dds" >"$work/reduced.bin"

# 128x64 BC7 is 512 blocks, 8192 bytes. Zero blocks is a multiple of 16, so
# the size script would still print a saving for a payload that is not this
# picture.
for name in default reduced; do
    bytes=$(wc -c <"$work/$name.bin" | tr -d '[:space:]')
    if [ "$bytes" -ne 8192 ]; then
        echo "measure-reduced-entropy: $name payload is $bytes bytes, 128x64 BC7 is 8192; this run decides nothing" >&2
        exit 1
    fi
done

default_psnr=$(zig-out/bin/psnr --format bc7 "$raw" "$width" "$height" "$work/default.bin") || {
    echo "measure-reduced-entropy: default produced no PSNR; this run decides nothing" >&2
    exit 1
}
reduced_psnr=$(zig-out/bin/psnr --format bc7 "$raw" "$width" "$height" "$work/reduced.bin") || {
    echo "measure-reduced-entropy: reduced produced no PSNR; this run decides nothing" >&2
    exit 1
}
for reading in "$default_psnr" "$reduced_psnr"; do
    case "$reading" in
        '')
            echo "measure-reduced-entropy: a PSNR reading was empty; this run decides nothing" >&2
            exit 1
            ;;
    esac
done

uv run --no-project python - "$work/default.bin" "$work/reduced.bin" <<'PY'
import sys
import zlib

names = ["default", "reduced"]
sizes = {}
# 128x64 BC7 is 512 blocks, 16 bytes each. A shorter tail is a header with
# no picture, and its zlib size would be printed as the encoder's cost.
expect = 128 * 64 // 16 * 16
for name, path in zip(names, sys.argv[1:3]):
    with open(path, "rb") as handle:
        blocks = handle.read()
    if len(blocks) != expect:
        raise SystemExit(f"{name} payload is {len(blocks)} bytes, 128x64 BC7 is {expect}")
    sizes[name] = zlib.compress(blocks, 9)

print(f"blocks={len(blocks) // 16}")
for name in names:
    print(f"{name} zlib-9 bytes={len(sizes[name])}")
saving = 100.0 * (1.0 - len(sizes["reduced"]) / len(sizes["default"]))
print(f"saving={saving:.2f}%")
PY

# An assignment is what `set -e` watches. `echo "psnr: $(psnr ...)"` stays
# exit 0 when psnr fails, so a run with no quality figure would be recorded.
default_psnr=$(zig-out/bin/psnr --format bc7 "$raw" "$width" "$height" "$work/default.bin")
reduced_psnr=$(zig-out/bin/psnr --format bc7 "$raw" "$width" "$height" "$work/reduced.bin")
echo "default PSNR: $default_psnr"
echo "reduced PSNR: $reduced_psnr"
