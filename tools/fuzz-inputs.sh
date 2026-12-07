#!/bin/sh
# Mutate a valid picture and a valid container, then run the built binaries on
# the results.
#
#   tools/fuzz-inputs.sh [ROUNDS] [SEED]
#
# ROUNDS defaults to 120 and SEED to 41. Each round flips one to four random
# bytes in a copy of a committed fixture: a PNG for `bc7enc`, then a DDS and a
# KTX2 for `psnr`. The point is the tool's own file path — open, read, decode,
# identity checks, output creation — which the in-process mutation tests in
# `png.zig` and `ktx2.zig` cannot reach. A round passes when the binary exits
# with a documented code, 0 to 5, and prints no trap; a mutation that still decodes is fine, because the
# bytes it produces are then whatever the encoder does with a valid picture.
#
# Four built shapes follow the random rounds: dimensions at the reader's bound,
# no image data, a chunk longer than the file, and a file cut in half. A byte
# flip rarely produces them, and each is a claim the reader must refuse without
# allocating what it asks for.
#
# It needs `uv` for the Python that drives the rounds, and ImageMagick
# (`magick` or `convert`) for the raw copy `psnr` compares against. It is a
# harness, not part of `zig build test`.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
# shellcheck source=tools/im-compat.sh
. "$root/tools/im-compat.sh"
rounds=${1:-120}
seed=${2:-41}
command -v uv >/dev/null 2>&1 || { echo "fuzz-inputs: uv is required" >&2; exit 1; }
have_imagemagick || { echo "fuzz-inputs: ImageMagick (magick or convert) is required" >&2; exit 1; }
tool=zig-out/bin/bc7enc
psnr=zig-out/bin/psnr
[ -x "$tool" ] || { echo "fuzz-inputs: $tool is missing; run zig build" >&2; exit 1; }
[ -x "$psnr" ] || { echo "fuzz-inputs: $psnr is missing; run zig build psnr" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

png=src/bc7e/fixtures/mixed_128x64.png
magick "$png" -depth 8 "rgba:$work/src.rgba"
"$tool" "$png" -o "$work/one.dds" >/dev/null
"$tool" --format ktx2 "$png" -o "$work/one.ktx2" >/dev/null

uv run --no-project python3 - "$work" "$rounds" "$seed" <<'PYTHON'
import pathlib, random, subprocess, sys

work = pathlib.Path(sys.argv[1])
rounds = int(sys.argv[2])
random.seed(int(sys.argv[3]))

png_source = pathlib.Path("src/bc7e/fixtures/mixed_128x64.png")
raw = work / "src.rgba"
failures = 0


def mutate(source: bytes) -> bytes:
    out = bytearray(source)
    for _ in range(random.randint(1, 4)):
        out[random.randrange(len(out))] = random.randrange(256)
    return bytes(out)


def run(argv):
    result = subprocess.run(argv, capture_output=True)
    if result.returncode not in (0, 1, 2, 3, 4, 5):
        return f"exit {result.returncode}"
    stderr = result.stderr.decode(errors="replace")
    for trap in ("panic", "reached unreachable", "integer overflow"):
        if trap in stderr:
            return f"trap: {stderr.splitlines()[0] if stderr else trap}"
    return None


def check(label, source, argv_for):
    global failures
    for index in range(rounds):
        path = work / f"{label}-{index}.bin"
        path.write_bytes(mutate(source))
        problem = run(argv_for(path))
        if problem is not None:
            print(f"FAIL {label} {index}: {problem}")
            failures += 1


check(
    "png",
    png_source.read_bytes(),
    lambda path: ["./zig-out/bin/bc7enc", str(path), "-o", str(work / "out.dds")],
)
check(
    "dds",
    (work / "one.dds").read_bytes(),
    lambda path: ["./zig-out/bin/psnr", "--format", "bc7", str(raw), "128", "64", str(path)],
)
check(
    "ktx2",
    (work / "one.ktx2").read_bytes(),
    lambda path: ["./zig-out/bin/psnr", "--format", "bc7", str(raw), "128", "64", str(path)],
)

# Four shapes a byte flip rarely produces, each a claim the reader must refuse
# without allocating what it asks for: dimensions at the bound, an empty image,
# a chunk longer than the file and a file cut in half. They are built here so
# no fixture is added for them.
import struct
import zlib

png_bytes = png_source.read_bytes()


def png_chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


def build_png(width, height, raw):
    return (
        b"\x89PNG\r\n\x1a\n"
        + png_chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
        + png_chunk(b"IDAT", zlib.compress(raw))
        + png_chunk(b"IEND", b"")
    )


shapes = {
    "dims-at-the-bound": build_png(0x00FFFFFF, 0x00FFFFFF, b"\x00" * 64),
    "no-image-data": build_png(128, 64, b""),
    "chunk-longer-than-file": png_bytes[:33] + struct.pack(">I", 0x7FFFFFFF) + png_bytes[37:200],
    "file-cut-in-half": png_bytes[: len(png_bytes) // 2],
}
for label, data in shapes.items():
    path = work / f"shape-{label}.png"
    path.write_bytes(data)
    problem = run(["./zig-out/bin/bc7enc", str(path), "-o", str(work / "shape.dds")])
    if problem is not None:
        print(f"FAIL shape {label}: {problem}")
        failures += 1

print(f"rounds={rounds} per input bad={failures}")
sys.exit(1 if failures else 0)
PYTHON
