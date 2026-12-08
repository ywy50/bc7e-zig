#!/bin/sh
# Check the quality harness's command-line behaviour.
#
#   tools/psnr-checks.sh
#
# Drives zig-out/bin/psnr against containers the tool writes from the committed
# fixtures, asserting exit codes, the message stream, the channel and level
# rules, and the container variants it accepts. It is not part of `zig build
# test`, because it spawns the built binaries; run `zig build` first.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
tool=zig-out/bin/bc7enc
psnr=zig-out/bin/psnr
[ -x "$tool" ] || { echo "psnr-checks: $tool is missing; run zig build" >&2; exit 1; }
[ -x "$psnr" ] || { echo "psnr-checks: $psnr is missing; run zig build psnr" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
png=src/bc7e/fixtures/mixed_128x64.png
raw=src/bc7e/fixtures/mixed_128x64.rgba
fail=0

check() {
    name=$1
    want_status=$2
    want_stream=$3
    want_text=$4
    shift 4
    out="$work/$name.out"
    err="$work/$name.err"
    status=0
    "$psnr" "$@" >"$out" 2>"$err" || status=$?
    if [ "$status" -ne "$want_status" ]; then
        echo "FAIL $name: exit $status, wanted $want_status"
        fail=$((fail + 1))
        return
    fi
    if [ "$want_stream" = stdout ] && ! grep -q -e "$want_text" "$out"; then
        echo "FAIL $name: '$want_text' not on stdout"
        fail=$((fail + 1))
        return
    fi
    if [ "$want_stream" = stderr ] && ! grep -q -e "$want_text" "$err"; then
        echo "FAIL $name: '$want_text' not on stderr"
        fail=$((fail + 1))
        return
    fi
    echo "OK   $name"
}

"$tool" --pixel-format bc7 "$png" -o "$work/one.dds" >/dev/null
"$tool" --pixel-format bc7 --mips --srgb "$png" -o "$work/mips.dds" >/dev/null
"$tool" --pixel-format bc7 --mips --srgb "$png" -o "$work/mips.ktx2" >/dev/null
"$tool" --pixel-format bc7 --srgb "$png" -o "$work/srgb.dds" >/dev/null
"$tool" --pixel-format bc1 --bc1-3color --mips --srgb "$png" -o "$work/bc1ra.ktx2" >/dev/null
"$tool" --pixel-format bc4 "$png" -o "$work/bc4.dds" >/dev/null
"$tool" --pixel-format bc5 "$png" -o "$work/bc5.dds" >/dev/null
tail -c 8192 "$work/one.dds" >"$work/payload.bin"
dd if=/dev/zero of="$work/level1.rgba" bs=8192 count=1 2>/dev/null

check dx10-dds 0 stdout "rgb=" --format bc7 "$raw" 128 64 "$work/one.dds"
check srgb-dds 0 stdout "rgb=" --format bc7 "$raw" 128 64 "$work/srgb.dds"
check mip-level 0 stdout "rgb=" --format bc7 --level 1 "$work/level1.rgba" 64 32 "$work/mips.dds"

# Two independent measurements must agree: the tool's `--report` computes the
# per-channel and pooled PSNR from its own decode, and `psnr` decodes the
# container it wrote. A change to either that broke the arithmetic would show
# up here rather than only in a rate table. The red channel is exact on this
# fixture, so it is skipped: the report prints `inf` and `psnr` prints its cap.
"$tool" --pixel-format bc7 "$png" -o "$work/agree.dds" --report "$work/agree.txt" >/dev/null
for pair in "g:2:g" "b:3:b" "a:4:a" "rgb:5:rgb" "rgba:6:rgba"; do
    channel=${pair%%:*}
    rest=${pair#*:}
    field=${rest%%:*}
    psnr_channel=${rest#*:}
    reported=$(awk -v n="$field" '/^  (r|g|b|a|rgb|rgba) / { c++; if (c == n) print $NF }' "$work/agree.txt")
    measured=$("$psnr" --format bc7 --channel "$psnr_channel" "$raw" 128 64 "$work/agree.dds" |
        sed -e 's/.*psnr=\([0-9.]*\).*/\1/')
    if [ -z "$reported" ] || [ "$reported" != "$measured" ]; then
        echo "FAIL agree-$channel: report says '$reported', psnr says '$measured'"
        fail=$((fail + 1))
    fi
done
check mip-level-ktx2 0 stdout "rgb=" --format bc7 --level 1 "$work/level1.rgba" 64 32 "$work/mips.ktx2"
check raw-payload 0 stdout "rgb=" --format bc7 "$raw" 128 64 "$work/payload.bin"
dd if=/dev/zero of="$work/invalid.bin" bs=8192 count=1 2>/dev/null
check invalid-bc7-block 2 stderr "invalid BC7 block" --format bc7 "$raw" 128 64 "$work/invalid.bin"
check bc1-rgba-ktx2 0 stdout " channels=rgba max=" --format bc1 --channel rgba "$raw" 128 64 "$work/bc1ra.ktx2"
for spec in bc4:r bc5:rg; do
    format=${spec%:*}
    channels=${spec#*:}
    check "$format-default-channels" 0 stdout " channels=$channels max=" \
        --format "$format" "$raw" 128 64 "$work/$format.dds"
    "$psnr" --format "$format" --channel "$channels" "$raw" 128 64 "$work/$format.dds" \
        >"$work/$format-explicit.out"
    if ! cmp -s "$work/$format-default-channels.out" "$work/$format-explicit.out"; then
        echo "FAIL $format-default-channels: default score differs from --channel $channels"
        fail=$((fail + 1))
    fi
done

check level-out-of-range 2 stderr "LevelOutOfRange" --format bc7 --level 9 "$work/level1.rgba" 64 32 "$work/one.dds"
check level-dimension-mismatch 2 stderr "DimensionMismatch" --format bc7 --level 1 "$raw" 128 64 "$work/mips.dds"
check bc5-blue-refused 2 stderr "carries only rg" --format bc5 --channel rgb "$raw" 128 64 "$work/bc5.dds"
check format-mismatch 2 stderr "FormatMismatch" --format bc3 "$raw" 128 64 "$work/one.dds"
check missing-input 1 stderr "cannot read" --format bc7 "$work/absent.rgba" 128 64 "$work/one.dds"
check bad-width 2 stderr "W must be a" --format bc7 "$raw" four 64 "$work/one.dds"
check bad-level 2 stderr "--level must be" --format bc7 --level -1 "$raw" 128 64 "$work/one.dds"

# A length that does not match names the file and both lengths: two files are
# on the command line, so "does not match" alone would leave the reader
# guessing which one, and by how much.
head -c 10 "$raw" >"$work/short.rgba"
check source-length 2 stderr "RGBA8 is" --format bc7 "$work/short.rgba" 128 64 "$work/one.dds"
head -c 40 /dev/zero >"$work/short.bin"
check payload-length 2 stderr "block bytes, but" --format bc7 "$raw" 128 64 "$work/short.bin"

# Hostile argument vectors, as in cli-checks: a bad value on its own is covered
# above; these put two or three together and require exit 0, 1 or 2 with no
# trap. Every file named here either exists in the tree or is /dev/null, so the
# block leaves nothing behind.
while IFS= read -r line; do
    [ -n "$line" ] || continue
    status=0
    # shellcheck disable=SC2086 # $line is a space-separated argument vector
    "$psnr" $line >/dev/null 2>"$work/hostile.err" || status=$?
    case $status in
        0|1|2) ;;
        *)
            echo "FAIL hostile-args: exit $status for: $line"
            fail=$((fail + 1))
            ;;
    esac
    if grep -qE "panic|reached unreachable|integer overflow" "$work/hostile.err"; then
        echo "FAIL hostile-args: a trap for: $line"
        fail=$((fail + 1))
    fi
done <<VECTORS
--format bc9 --channel zzz raw 128 64 /dev/null
--level 9999 --format bc4 --channel rgb $raw 128 64 /dev/null
--bc1-approx nope --channel rgba $raw 128 64 /dev/null
--format bc1 --level -1 $raw 0 0 /dev/null
--channel r $raw 65537 1 /dev/null
--format bc7 $raw 128 64 /dev/null
% -- %s%n
VECTORS

echo "failures=$fail"
[ "$fail" -eq 0 ]
