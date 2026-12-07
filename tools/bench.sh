#!/bin/bash
# Time the port against the reference encoder.
#
#   tools/bench.sh
#
# Three runs per row; the fastest is printed. The port and both references
# run at 1 thread and at 32 threads. The image is
# 512x512, linear metric. The table is printed only after all three presets
# have six times: a failed encode leaves no partial table.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
# shellcheck source=tools/im-compat.sh
. "$root/tools/im-compat.sh"
# shellcheck source=tools/monotonic-ns.sh
. "$root/tools/monotonic-ns.sh"
# The sample is nanoseconds. The monotonic reader is preferred: the wall
# clock steps forward under NTP or `date -s`, and the fastest-of-three rule
# then keeps a slower run. GNU date is the fallback where it prints
# nanoseconds; BSD date prints "%N" literally, so that run uses perl.
# A backwards step on the fallback is rejected below.
clock_dir=$(mktemp -d)
trap 'rm -rf "$clock_dir"' EXIT
clock_bin=
if clock_bin=$(build_monotonic_ns "$clock_dir"); then
    now_ns() { "$clock_bin"; }
elif date +%s%N | grep -Eq '^[0-9]+$'; then
    clock_bin=
    now_ns() { date +%s%N; }
else
    clock_bin=
    command -v perl >/dev/null 2>&1 || {
        echo "bench: need a C compiler, GNU date, or perl for a nanosecond clock" >&2
        exit 1
    }
    now_ns() { perl -MTime::HiRes=time -e 'printf "%.0f\n", time()*1e9'; }
fi
clock_sample=$(now_ns) || clock_sample=
case "$clock_sample" in
    ''|*[!0-9]*)
        echo "bench: need a C compiler, GNU date, or perl for a nanosecond clock" >&2
        exit 1
        ;;
esac
zig build raw-bc7 -Doptimize=ReleaseFast
[ -x zig-out/reference/bc7enc ] || tools/build-reference.sh >/dev/null

img=zig-out/fixtures/bench_512x512.rgba
png=zig-out/fixtures/bench_512x512.png
# make_test_images.py writes the RGBA and not the PNG. The reference encodes
# the PNG and the port encodes the RGBA, so a PNG whose pixels are not that
# RGBA would time two different pictures under one row. A missing RGBA is a
# new picture: drop a PNG already there. Rebuild the PNG when it is absent
# or does not match, and leave a pair that already matches alone.
if [ ! -f "$img" ]; then
    uv run --no-project tools/make_test_images.py zig-out/fixtures >/dev/null
    rm -f "$png"
fi
rgba_bytes=$(wc -c <"$img")
rgba_bytes=${rgba_bytes// /}
if [ "$rgba_bytes" -ne 1048576 ]; then
    echo "bench: $img is $rgba_bytes bytes, 512x512 RGBA is 1048576; not a 16384-block run" >&2
    exit 1
fi
if [ ! -f "$png" ] || ! magick "$png" -depth 8 rgba:- | cmp -s - "$img"; then
    magick -size 512x512 -depth 8 "rgba:$img" "$png"
fi
# The rewrite above is the repair. If the PNG still does not decode to the
# RGBA, the reference would be timed on a different picture.
if ! magick "$png" -depth 8 rgba:- | cmp -s - "$img"; then
    echo "bench: $png pixels are not $img; not recording times" >&2
    exit 1
fi
# IHDR is the first chunk: 8-byte signature, 4-byte length, "IHDR", then
# big-endian width and height. The footer calls every column 512x512; a PNG
# of another size would be a different picture on the reference side only.
png_hdr=$(od -An -t x1 -N 24 "$png" | tr -d ' \n')
case "$png_hdr" in
    89504e470d0a1a0a0000000d494844520000020000000200) ;;
    *)
        echo "bench: $png is not a 512x512 PNG, so it is not the reference for $img; not recording times" >&2
        exit 1
        ;;
esac

ms() {
    # Called only from a command substitution, where set -e does not apply, so
    # a failing encode would otherwise be kept as the fastest sample. An empty
    # clock read is arithmetic zero, and that zero would be kept as the fastest.
    local expect="$1"
    shift
    local best=999999999 start end elapsed produced bytes
    for _ in 1 2 3; do
        start=$(now_ns)
        "$@" >/dev/null 2>&1 || {
            echo "bench: command failed; not recording a time" >&2
            return 1
        }
        end=$(now_ns)
        case "$start" in
            ''|*[!0-9]*)
                echo "bench: clock read failed; this time decides nothing" >&2
                return 1
                ;;
        esac
        case "$end" in
            ''|*[!0-9]*)
                echo "bench: clock read failed; this time decides nothing" >&2
                return 1
                ;;
        esac
        # The output path is the last argument. A short file from a run that
        # still exited 0 must not be the fastest sample.
        produced=
        for produced in "$@"; do :; done
        bytes=$(wc -c <"$produced")
        bytes=${bytes// /}
        if [ "$bytes" -ne "$expect" ]; then
            echo "bench: $produced is $bytes bytes, wanted $expect; this time decides nothing" >&2
            return 1
        fi
        elapsed=$(( (end - start) / 1000000 ))
        # The wall-clock fallback can step backwards. A negative sample is
        # less than every real one, so it would be kept as the fastest. The
        # monotonic reader does not step; this rejects the fallback.
        if [ "$elapsed" -lt 0 ]; then
            echo "bench: clock went backwards; not recording a time" >&2
            return 1
        fi
        # Zero means the clock did not move across a 16384-block encode, which
        # is also what an empty clock read becomes if it ever passes the
        # numeric check. It must not be kept as the fastest.
        if [ "$elapsed" -eq 0 ]; then
            echo "bench: clock did not advance; this time decides nothing" >&2
            return 1
        fi
        [ "$elapsed" -lt "$best" ] && best=$elapsed
    done
    echo "$best"
}

# The port caps workers at four times the CPUs it can run on, and at the
# block count. The reference runs OMP_NUM_THREADS up to 128. Below eight
# CPUs the "32 thread" columns are different thread counts.
cpus=
if command -v nproc >/dev/null 2>&1; then
    cpus=$(nproc)
else
    cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)
fi
case "$cpus" in
    ''|*[!0-9]*|0)
        echo "bench: cannot read the CPU count; a 32-thread column would decide nothing" >&2
        exit 1
        ;;
esac
if [ $((cpus * 4)) -lt 32 ]; then
    echo "bench: the port runs at most $((cpus * 4)) workers here, the reference runs 32; not recording times" >&2
    exit 1
fi

# A fixed name in /tmp is a symlink another user can plant, and the encoders
# follow it. Two concurrent runs would also share one output.
work=$(mktemp -d)
trap 'rm -rf "$work" "$clock_dir"' EXIT

rows=()
for p in 0 3 6; do
    # 16384 blocks: the port writes 16 bytes each, the reference a 148-byte
    # DX10 header (4-byte signature, 124-byte DDSURFACEDESC2, 20-byte DX10)
    # plus that payload. The sum has to be that file: a larger expect rejects
    # every finished reference encode and the table is never recorded.
    port_bytes=$((16384 * 16))
    ref_bytes=$((port_bytes + 148))
    a=$(ms "$port_bytes" zig-out/bin/raw-bc7 "$img" 512 512 "$p" linear 1 "$work/bench.bin")
    b=$(ms "$port_bytes" zig-out/bin/raw-bc7 "$img" 512 512 "$p" linear 32 "$work/bench.bin")
    c=$(OMP_NUM_THREADS=1 ms "$ref_bytes" zig-out/reference/bc7enc -q -g -u"$p" "$png" "$work/bench.dds")
    d=$(OMP_NUM_THREADS=32 ms "$ref_bytes" zig-out/reference/bc7enc -q -g -u"$p" "$png" "$work/bench.dds")
    e=$(OMP_NUM_THREADS=1 ms "$ref_bytes" zig-out/reference/bc7enc_avx2 -q -g -u"$p" "$png" "$work/bench.dds")
    f=$(OMP_NUM_THREADS=32 ms "$ref_bytes" zig-out/reference/bc7enc_avx2 -q -g -u"$p" "$png" "$work/bench.dds")
    rows+=("$(printf '%-8s %-10s %-10s %-10s %-10s %-10s %-10s' "$p" "$a" "$b" "$c" "$d" "$e" "$f")")
done
if [ "${#rows[@]}" -ne 3 ]; then
    echo "bench: 3 presets but ${#rows[@]} results; not recording a table" >&2
    exit 1
fi
printf '%-8s %-10s %-10s %-10s %-10s %-10s %-10s\n' preset ours-1t ours-32t ref-sse2-1t ref-sse2-32t ref-avx2-1t ref-avx2-32t
printf '%s\n' "${rows[@]}"
echo "milliseconds, 512x512 (16384 blocks), linear metric, 1 and 32 threads"
