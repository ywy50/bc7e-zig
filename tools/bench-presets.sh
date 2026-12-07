#!/bin/bash
# Time every bc7e preset on one picture and print its closeness.
#
#   tools/bench-presets.sh PICTURE.png [BINARY] [THREADS] [EXTRA OPTIONS...]
#
# BINARY defaults to zig-out/bin/bc7enc and THREADS to 0, one worker per CPU.
# Each row is a timed run — the compressing time the tool prints (the encode
# and the container write), the whole run's wall and processor time — and then
# a second, untimed run with --report for the RGB PSNR, so that decode stays
# out of the wall and processor figures. The second run passes the same thread
# count: with RDO on, the pass splits by thread count and a different count
# would report the PSNR of a different encode. A format with no RGB PSNR is
# refused. The table is printed only after every preset has a row.
# NO_PSNR=1 skips the second run; PRESETS="basic slowest" limits the rows. The
# picture is encoded as sRGB with the linear metric, the tool's default.
set -eu
# `/usr/bin/time` and awk follow the locale. A comma decimal makes the
# processor-time sum drop the fraction and publish a smaller cost.
export LC_ALL=C
script_dir=$(cd "$(dirname "$0")" >/dev/null && pwd)
# shellcheck source=tools/monotonic-ns.sh
. "$script_dir/monotonic-ns.sh"

picture=${1:?usage: tools/bench-presets.sh PICTURE.png [BINARY] [THREADS] [EXTRA OPTIONS...]}
binary=${2:-zig-out/bin/bc7enc}
threads=${3:-0}
shift $(( $# < 3 ? $# : 3 ))

# The encoders cap a positive thread count at four times the CPU count.
# Timing that request would report a smaller run under the count asked for.
case "$threads" in
    *[!0-9]*|'') ;;
    *)
        if [ "$threads" -gt 0 ]; then
            cpus=
            if command -v nproc >/dev/null 2>&1; then
                cpus=$(nproc)
            else
                cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)
            fi
            case "$cpus" in
                ''|*[!0-9]*|0)
                    echo "bench-presets: cannot read the CPU count; this thread count would decide nothing" >&2
                    exit 1
                    ;;
            esac
            if [ "$threads" -gt $((cpus * 4)) ]; then
                echo "bench-presets: $threads threads runs at most $((cpus * 4)) workers here; not recording times" >&2
                exit 1
            fi
        fi
        ;;
esac

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
# Empty when no compiler can build one. wall-s then stays on time's "real",
# which is the wall clock.
clock_bin=
if clock_bin=$(build_monotonic_ns "$out"); then
    :
else
    clock_bin=
fi

: >"$out/rows"
want=0
for preset in ${PRESETS:-ultrafast veryfast fast basic slow veryslow slowest}; do
    want=$((want + 1))
    # -p is the POSIX format. GNU time's -f is absent from BSD time, so a
    # macOS run would reject the flag before timing anything. "real" from
    # that report follows the wall clock, so an NTP step or `date -s` during
    # the run is published as wall-s. user and sys come from rusage and do
    # not step. The bracket below is monotonic.
    if [ -n "$clock_bin" ]; then
        start_ns=$("$clock_bin") || start_ns=
        case "$start_ns" in
            ''|*[!0-9]*)
                echo "bench-presets: $preset clock read failed; this time decides nothing" >&2
                exit 1
                ;;
        esac
    fi
    /usr/bin/time -p -o "$out/time" \
        "$binary" --preset "$preset" --threads "$threads" --srgb "$@" \
        "$picture" -o "$out/out.ktx2" >"$out/line"
    # Stop before the report run. That second encode is untimed on purpose.
    if [ -n "$clock_bin" ]; then
        end_ns=$("$clock_bin") || end_ns=
        case "$end_ns" in
            ''|*[!0-9]*)
                echo "bench-presets: $preset clock read failed; this time decides nothing" >&2
                exit 1
                ;;
        esac
        elapsed_ns=$((end_ns - start_ns))
        # A monotonic clock does not step backwards. A negative span is a
        # broken reader, and it must not be published as wall-s.
        if [ "$elapsed_ns" -lt 0 ]; then
            echo "bench-presets: clock went backwards; not recording a time" >&2
            exit 1
        fi
        wall=$(awk -v ns="$elapsed_ns" 'BEGIN { printf "%.2f", ns / 1000000000 }')
    else
        wall=$(awk '$1 == "real" { print $2 }' "$out/time")
    fi
    ms=$(sed -n 's/.* \([0-9]*\) ms$/\1/p' "$out/line")
    case "$ms" in
        ''|*[!0-9]*)
            echo "bench-presets: $preset produced no compress time" >&2
            exit 1
            ;;
    esac
    # The tool reports whole milliseconds. 0 is every encode that clock cannot
    # tell from no work, and a row of 0 ms would be read as the preset costing
    # nothing.
    if [ "$ms" -eq 0 ]; then
        echo "bench-presets: $preset compress time is 0 ms; this time decides nothing" >&2
        exit 1
    fi
    psnr=-
    if [ -z "${NO_PSNR:-}" ]; then
        "$binary" --preset "$preset" --threads "$threads" --srgb --report "$out/report" "$@" \
            "$picture" -o "$out/out.ktx2" >/dev/null
        psnr=$(awk '$1 == "rgb" { print $4 }' "$out/report")
        case "$psnr" in
            ''|-*|*[[:space:]]*)
                echo "bench-presets: $preset produced no RGB PSNR" >&2
                exit 1
                ;;
        esac
    fi
    user=$(awk '$1 == "user" { print $2 }' "$out/time")
    sys=$(awk '$1 == "sys" { print $2 }' "$out/time")
    # An empty field is arithmetic zero, so a missing processor time would
    # be published as a cost of 0.
    for part in "$wall" "$user" "$sys"; do
        case "$part" in
            ''|*[!0-9.]*)
                echo "bench-presets: $preset produced no wall or processor time" >&2
                exit 1
                ;;
        esac
    done
    printf '%-10s %12s %10s %10s %10s\n' "$preset" "$ms" "$wall" \
        "$(awk -v u="$user" -v s="$sys" 'BEGIN { printf "%.1f", u + s }')" "$psnr" >>"$out/rows"
done
got=$(wc -l <"$out/rows")
got=${got// /}
# A PRESETS value that word-splits to nothing would otherwise exit 0, a run
# that did not time any preset. A short table is the same failure: the header
# is printed only once every preset has a row.
if [ "$want" -eq 0 ]; then
    echo "bench-presets: no presets ran" >&2
    exit 1
fi
if [ "$got" -ne "$want" ]; then
    echo "bench-presets: $want presets but $got results; not recording a table" >&2
    exit 1
fi
printf '%-10s %12s %10s %10s %10s\n' preset compress-ms wall-s cpu-s rgb-psnr
cat "$out/rows"
