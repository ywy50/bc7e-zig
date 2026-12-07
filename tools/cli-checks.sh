#!/bin/sh
# Check the command-line tool's error paths and output stream split.
#
#   tools/cli-checks.sh
#
# Every case drives `zig-out/bin/bc7enc` as a user would. It asserts exit
# codes, which stream the message went to, and that a failed run creates no
# output file. It is not part of `zig build test`, because it spawns the built
# binary; run `zig build` first.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
tool=zig-out/bin/bc7enc
[ -x "$tool" ] || { echo "cli-checks: $tool is missing; run zig build" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
png=src/png/fixtures/rgba8_5x4.png
mixed=src/bc7e/fixtures/mixed_128x64.png
printf 'not a png\n' >"$work/not-a-png.png"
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
    "$tool" "$@" >"$out" 2>"$err" || status=$?
    if [ "$status" -ne "$want_status" ]; then
        echo "FAIL $name: exit $status, wanted $want_status"
        fail=$((fail + 1))
        return
    fi
    if [ "$want_stream" = stdout ] && ! grep -q "$want_text" "$out"; then
        echo "FAIL $name: '$want_text' not on stdout"
        fail=$((fail + 1))
        return
    fi
    if [ "$want_stream" = stderr ] && ! grep -q "$want_text" "$err"; then
        echo "FAIL $name: '$want_text' not on stderr"
        fail=$((fail + 1))
        return
    fi
    echo "OK   $name"
}

check missing-input 3 stderr "cannot read" "$work/absent.png"
check unknown-option 2 stderr "UnknownOption" --frobnicate "$png"
check version 0 stdout "^[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*$" --version
# --version prints the version and nothing else, so a caller can read it
# without parsing: one line, equal to build.zig.zon's.
shipped=$(sed -n 's/^ *\.version = "\([^"]*\)",.*/\1/p' build.zig.zon | head -1)
if [ "$("$tool" --version)" = "$shipped" ]; then
    echo "OK   version-is-bare"
else
    echo "FAIL version-is-bare: --version printed '$("$tool" --version)', build.zig.zon says '$shipped'"
    fail=$((fail + 1))
fi
check help 0 stdout "USAGE" --help
# The two flags stop the run wherever they appear, and their message goes to
# stdout with nothing on stderr: listing them as options and then rejecting
# them as unknown anywhere but the first position is what this pins.
check version-after-input 0 stdout "^$shipped\$" "$png" --version
check help-after-input 0 stdout "USAGE" "$png" --help
check help-after-option 0 stdout "USAGE" --mips --help
check version-after-option 0 stdout "^$shipped\$" --pixel-format bc1 --version
check bad-preset 2 stderr "BadPreset" --preset turbo "$png"
check bad-pixel-format 2 stderr "BadPixelFormat" --pixel-format bc2 "$png"
check bad-bc1-level 2 stderr "BadBc1Level" --bc1-level 20 "$png" -o "$work/l20.dds"
check bad-bc1-approx 2 stderr "BadBc1Approx" --bc1-approx fourier "$png"
check reduced-entropy-needs-scalar 2 stderr "ReducedEntropyNeedsScalar" --reduced-entropy "$png"
check reduced-toggle-needs-reduced 2 stderr "ReducedToggleNeedsReducedEntropy" \
    --bc7-encoder scalar --reduced-quant-mode6 off "$png"
check bad-reduced-toggle 2 stderr "BadReducedToggle" \
    --bc7-encoder scalar --reduced-entropy --reduced-pbit1-weighting maybe "$png"
check encode-reduced-toggles 0 stdout "level(s)" --bc7-encoder scalar --reduced-entropy \
    --reduced-weight-modes off --reduced-low-freq-partitions off \
    --reduced-quant-mode6 off --reduced-pbit1-weighting off "$png" -o "$work/reduced-off.dds"
check missing-value 2 stderr "MissingValue" "$png" --threads
check too-many-inputs 2 stderr "TooManyInputs" "$png" "$png"

# A rejected run must not leave the output file behind.
if [ -e "$work/l20.dds" ]; then
    echo "FAIL bad-bc1-level: output file was created"
    fail=$((fail + 1))
fi

check encode-mips 0 stdout "level(s)" --mips --srgb "$png" -o "$work/mips.dds"
check rdo-bc5-component-count 0 stderr '^rdo: level 0: modified [0-9]*/4 block components' \
    --mips --pixel-format bc5 --rdo-lambda 1 --rdo-debug "$png" -o "$work/rdo-bc5.dds"
if ! grep -q '^rdo: total: modified [0-9]*/8 block components' "$work/rdo-bc5-component-count.err"; then
    echo "FAIL rdo-bc5-component-count: wrong total component count"
    fail=$((fail + 1))
fi
check encode-ktx2 0 stdout "level(s)" "$png" -o "$work/one.ktx2"
check encode-bc1-flags 0 stdout "level(s)" --pixel-format bc1 --bc1-level 19 \
    --bc1-3color --bc1-transparent-black "$png" -o "$work/bc1.dds"
check encode-bc1-nvidia 0 stdout "level(s)" --pixel-format bc1 --bc1-approx nvidia \
    "$png" -o "$work/bc1n.dds"
check encode-flip-y 0 stdout "level(s)" --flip-y "$png" -o "$work/flip.dds"
cp "$png" "$work/alpha-mask.png"
check alpha-from-missing 3 stderr "cannot read" --alpha-from "$work/absent-mask.png" \
    "$png" -o "$work/a.dds"
check alpha-from-report 0 stdout "covered 5x4" --alpha-from "$work/alpha-mask.png" \
    "$png" -o "$work/alpha.dds"
check alpha-from-partial 0 stdout "covered 4x3" --alpha-from src/png/fixtures/rgb8_4x3.png \
    "$png" -o "$work/alpha2.dds"
check alpha-equals-output 2 stderr "AlphaIsOutput" --alpha-from "$work/alpha-mask.png" \
    "$png" -o "$work/alpha-mask.png"
check alpha-equals-unpack 2 stderr "AlphaIsUnpack" --alpha-from "$work/alpha-mask.png" \
    --unpack "$work/alpha-mask.png" "$png" -o "$work/alpha3.dds"
check alpha-not-a-png 4 stderr "cannot decode $work/not-a-png.png: NotPng" --alpha-from "$work/not-a-png.png" \
    "$png" -o "$work/alpha4.dds"
ln -s alpha-mask.png "$work/alpha-link.dds"
check alias-alpha-symlink 2 stderr "AlphaIsOutput" --alpha-from "$work/alpha-link.dds" \
    "$png" -o "$work/alpha-link.dds"
if ! cmp -s "$png" "$work/alpha-mask.png"; then
    echo "FAIL alias-alpha-symlink: the mask was overwritten"
    fail=$((fail + 1))
fi
check bad-bc4-channel 2 stderr "BadBc45Channel" --bc4-channel 4 "$png"
# A decode failure names the file: a batch run otherwise cannot tell which
# picture was unreadable.
check bad-png 4 stderr "cannot decode $work/not-a-png.png: NotPng" "$work/not-a-png.png"
mkdir -p "$work/a-directory"
check input-is-directory 3 stderr "cannot read $work/a-directory: IsDir" "$work/a-directory" -o "$work/dir.dds"
check sweep-list-is-directory 3 stderr "cannot read $work/a-directory: IsDir" --sweep "$work/a-directory"
check output-is-directory 5 stderr "cannot write $work/a-directory: IsDir" "$png" -o "$work/a-directory"
check unpack-is-directory 5 stderr "cannot write $work/a-directory: IsDir" "$png" -o "$work/dir2.dds" \
    --unpack "$work/a-directory"
if ln -s "$work/loop.png" "$work/loop.png" 2>/dev/null; then
    check input-symlink-loop 3 stderr "cannot read $work/loop.png" "$work/loop.png" -o "$work/loop.dds"
fi
# A closed stdout is reported in the tool's own shape, not as Zig's error line.
for flag in --version --help; do
    if "$tool" $flag 1>&- 2>"$work/closed.txt"; then
        echo "FAIL closed-stdout-$flag: exit 0 with no stdout"
        fail=$((fail + 1))
    elif ! grep -q "^bc7enc: " "$work/closed.txt"; then
        echo "FAIL closed-stdout-$flag: $(head -1 "$work/closed.txt")"
        fail=$((fail + 1))
    fi
done
cp "$png" "$work/same.png"
check input-equals-output 2 stderr "InputIsOutput" "$work/same.png" -o "$work/same.png"
check input-equals-output-resolved 2 stderr "InputIsOutput" "$work/same.png" -o "$work/./same.png"
check unpack-input-conflict 2 stderr "InputIsOutput" --unpack "$work/same.png" "$work/same.png"
check unpack-output-conflict 2 stderr "UnpackIsOutput" --unpack "$work/same.dds" "$png" -o "$work/same.dds"

# Filesystem aliases, not just different spellings.
mkdir -p "$work/alias"
cp "$png" "$work/alias/source.png"
ln -s source.png "$work/alias/alias.dds"
check alias-symlink 2 stderr "InputIsOutput" "$work/alias/source.png" -o "$work/alias/alias.dds"
if ! cmp -s "$png" "$work/alias/source.png"; then
    echo "FAIL alias-symlink: the source was overwritten"
    fail=$((fail + 1))
fi
touch "$work/alias/out.dds"
ln "$work/alias/out.dds" "$work/alias/unpack.png"
check alias-hardlink 2 stderr "UnpackIsOutput" "$png" -o "$work/alias/out.dds" --unpack "$work/alias/unpack.png"

mkdir -p "$work/deep/real"
cp "$png" "$work/deep/real/source.png"
ln -s real "$work/deep/link"
check alias-parent 2 stderr "InputIsOutput" "$work/deep/real/source.png" -o "$work/deep/link/source.png"
if ! cmp -s "$png" "$work/deep/real/source.png"; then
    echo "FAIL alias-parent: the source was overwritten"
    fail=$((fail + 1))
fi

cp "$png" "$work/alias/source2.png"
ln "$work/alias/source2.png" "$work/alias/unpack2.png"
check alias-unpack-input 2 stderr "InputIsOutput" "$work/alias/source2.png" --unpack "$work/alias/unpack2.png"
if ! cmp -s "$png" "$work/alias/source2.png"; then
    echo "FAIL alias-unpack-input: the source was overwritten"
    fail=$((fail + 1))
fi
check bad-output-dir 5 stderr "cannot write" "$png" -o "$work/no-such-dir/out.dds"
cmp -s "$png" "$work/same.png" || { echo "FAIL input-equals-output: the source was overwritten"; fail=$((fail + 1)); }
check bad-bc5-channels 2 stderr "BadBc45Channel" --bc5-channels 0 "$png"
check encode-bc4-green 0 stdout "level(s)" --pixel-format bc4 --bc4-channel 1 \
    "$png" -o "$work/bc4g.dds"
check encode-bc5-blue-alpha 0 stdout "level(s)" --pixel-format bc5 --bc5-channels 2,3 \
    "$png" -o "$work/bc5ba.dds"
check encode-bc4-modes 0 stdout "level(s)" --pixel-format bc4 --bc45-modes 6 \
    "$png" -o "$work/bc4m6.dds"
check encode-bc4-fast 0 stdout "level(s)" --pixel-format bc4 --bc45-hq off \
    "$png" -o "$work/bc4fast.dds"
check encode-bc4-radius 0 stdout "level(s)" --pixel-format bc4 --bc45-radius 9 \
    "$png" -o "$work/bc4r9.dds"
# The unrestricted scalar encode uses mode 1 on this fixture. Forcing mode 6
# must select it for all 512 blocks in the encoded payload.
check encode-scalar-mode6 0 stdout '^  bc7 modes 0:0 1:0 2:0 3:0 4:0 5:0 6:512 7:0$' \
    --bc7-encoder scalar --scalar-mode6-only --report - "$mixed" -o "$work/scalar-m6.dds"
check bad-bc45-hq 2 stderr "BadBc45Hq" --bc45-hq maybe "$png"
check bad-bc45-modes 2 stderr "BadBc45Modes" --bc45-modes 7 "$png"
check bad-bc45-radius 2 stderr "BadBc45Radius" --bc45-radius 33 "$png"
check bad-rdo-lambda 2 stderr "BadRdoLambda" --rdo-lambda 501 "$png"
check bad-rdo-lookback-low 2 stderr "BadRdoLookback" --rdo-lookback 7 "$png"
check bad-rdo-lookback-high 2 stderr "BadRdoLookback" --rdo-lookback 131073 "$png"
check bad-rdo-smooth-scale 2 stderr "BadRdoSmoothScale" --rdo-smooth-scale 0.5 "$png"
check bad-rdo-stddev 2 stderr "BadRdoMaxStdDev" --rdo-max-smooth-stddev 300 "$png"
check bad-rdo-rms-ratio 2 stderr "BadRdoRmsRatio" --rdo-rms-ratio 0 "$png"
check encode-rdo-bounds 0 stdout "level(s)" --pixel-format bc1 --bc1-3color \
    --bc1-transparent-black --rdo-lambda 500 --rdo-lookback 131072 \
    --rdo-smooth-scale 500 --rdo-max-smooth-stddev 256 --rdo-rms-ratio 0.5 \
    "$png" -o "$work/rdo-bounds.dds"
check encode-ktx-name 0 stdout "level(s)" "$png" -o "$work/named.ktx"
check encode-unpack 0 stdout "RGBA" --unpack "$work/unpacked.png" "$png" -o "$work/unpacked.dds"
check encode-unpack-ktx2 0 stdout "RGBA" --unpack "$work/unpacked-ktx.png" "$png" -o "$work/unpacked.ktx2"
check encode-unpack-level 0 stdout "level 1" --mips --unpack "$work/unpacked-l1.png" \
    --unpack-level 1 "$png" -o "$work/unpacked-l1.dds"
check encode-unpack-level0 0 stdout "level 0" --unpack "$work/unpacked-l0.png" \
    --unpack-level 0 "$png" -o "$work/unpacked-l0.dds"

# The report: stdout with `-`, a file otherwise, and refused where it would
# overwrite another output.
check report-stdout 0 stdout "bc7enc report" "$png" -o "$work/report.dds" --report -
# The report on `-` is the document. The wrote line is status, on stderr.
if grep -q '^wrote ' "$work/report-stdout.out"; then
    echo "FAIL report-stdout: status line on stdout"
    fail=$((fail + 1))
elif ! grep -q '^wrote ' "$work/report-stdout.err"; then
    echo "FAIL report-stdout: wrote line not on stderr"
    fail=$((fail + 1))
elif ! grep -q '^bc7enc report' "$work/report-stdout.out"; then
    echo "FAIL report-stdout: report missing"
    fail=$((fail + 1))
else
    echo "OK   report-stdout-clean"
fi
check report-stdout-alpha 0 stderr "covered 5x4" --alpha-from "$work/alpha-mask.png" \
    "$png" -o "$work/report-alpha.dds" --report -
if grep -q '^alpha:' "$work/report-stdout-alpha.out"; then
    echo "FAIL report-stdout-alpha: alpha line on the report"
    fail=$((fail + 1))
elif ! grep -q '^bc7enc report' "$work/report-stdout-alpha.out"; then
    echo "FAIL report-stdout-alpha: report missing"
    fail=$((fail + 1))
elif ! grep -q '^alpha:' "$work/report-stdout-alpha.err"; then
    echo "FAIL report-stdout-alpha: alpha line not on stderr"
    fail=$((fail + 1))
else
    echo "OK   report-stdout-alpha-clean"
fi
check report-file 0 stdout "report" "$png" -o "$work/report2.dds" --report "$work/report.txt"
# The report's keys are part of the command-line contract
# (docs/contracts/report.md, Stable shape): exactly these lines, in this order.
keys=$(awk 'NF { k = $1; if ($1 == "bc7enc" || $1 == "block" || $1 == "bc7") k = $1 " " $2; if ($1 == "psnr") k = "psnr per bit"; printf "%s|", k }' "$work/report.txt")
want_keys="bc7enc report|input|picture|format|payload|block data|channel|r|g|b|a|rgb|rgba|psnr per bit|bc7 modes|"
if [ "$keys" = "$want_keys" ]; then
    echo "OK   report-keys"
else
    echo "FAIL report-keys: the report's lines are '$keys'"
    fail=$((fail + 1))
fi
if ! grep -q "psnr" "$work/report.txt"; then
    echo "FAIL report-file: the report has no psnr line"
    fail=$((fail + 1))
fi
# Report numbers only for channels stored by the format.
row_is() {
    # row_is FILE ROW -|number
    if [ "$3" = "-" ]; then
        awk -v row="$2" '$1 == row && $2 == "-" { found = 1 } END { exit !found }' "$1"
    else
        awk -v row="$2" '$1 == row && $2 != "-" { found = 1 } END { exit !found }' "$1"
    fi
}
for spec in "bc1:a:-" "bc1:rgba:-" "bc4:g:-" "bc4:rgb:-" "bc4:r:number" "bc5:g:number" "bc5:b:-" "bc7:g:number"; do
    fmt=${spec%%:*}
    rest=${spec#*:}
    row=${rest%%:*}
    want=${rest#*:}
    "$tool" --pixel-format "$fmt" "$png" -o "$work/channels-$fmt.dds" \
        --report "$work/channels-$fmt.txt" >/dev/null
    if ! row_is "$work/channels-$fmt.txt" "$row" "$want"; then
        echo "FAIL report-channels-$fmt-$row: the $row row is wrong"
        fail=$((fail + 1))
    fi
done
check report-bc1-punch-through-alpha 0 stdout '^  a  *[0-9]' --pixel-format bc1 --bc1-3color \
    "$png" -o "$work/channels-bc1-alpha.dds" --report -

if ! grep -q "bc7 modes" "$work/report.txt"; then
    echo "FAIL report-file: a BC7 run's report has no mode histogram"
    fail=$((fail + 1))
fi
check report-equals-output 2 stderr "ReportIsOutput" "$png" -o "$work/report3.dds" \
    --report "$work/report3.dds"
check report-equals-input 2 stderr "ReportIsInput" "$png" -o "$work/report4.dds" \
    --report "$png"

# The sweep: a listing of pictures, the CSV shape upstream's graph mode writes,
# no container, and a positional input refused.
printf '%s\n  %s  \n\n' "$png" "$png" >"$work/sweep-list.txt"
check sweep-csv 0 stdout "lambda, avg_rate, avg_psnr" --preset ultrafast \
    --sweep "$work/sweep-list.txt"
check sweep-to-file 0 stdout "picture(s)" --preset ultrafast --sweep "$work/sweep-list.txt" \
    --report "$work/sweep.csv"
rows=$(wc -l <"$work/sweep.csv")
if [ "$rows" -ne 16 ]; then
    echo "FAIL sweep-to-file: $rows rows, wanted a header and fifteen lambdas"
    fail=$((fail + 1))
fi
# The average columns are the means of the per-picture ones, for every lambda.
printf '%s\n%s\n' "$png" "$mixed" >"$work/sweep-two.txt"
"$tool" --preset ultrafast --sweep "$work/sweep-two.txt" --report "$work/sweep-two.csv" >/dev/null
if ! awk -F, '
    NR == 1 {
        if (NF != 7 || $1 != "lambda") bad = 1
        next
    }
    {
        if (NF != 7) bad = 1
        for (i = 1; i <= NF; i++) {
            if ($i !~ /^[0-9]+[.][0-9]+$/) bad = 1
        }
        e1 = $2 - ($4 + $6) / 2; if (e1 < 0) e1 = -e1
        e2 = $3 - ($5 + $7) / 2; if (e2 < 0) e2 = -e2
        if (e1 > 0.000001 || e2 > 0.000001) { bad = 1 }
    }
    END { exit (NR != 16 || bad) }
' "$work/sweep-two.csv"; then
    echo "FAIL sweep-averages: expected fifteen numeric rows with two pictures and matching averages"
    fail=$((fail + 1))
fi
# BC4 reads red by default, so this mask leaves the encoded channel alone.
# The tool warns in addition to reporting the area that the mask covered.
check alpha-inert-bc4 0 stderr "no effect on bc4" --pixel-format bc4 \
    --alpha-from "$work/alpha-mask.png" "$png" -o "$work/inert1.dds"
check alpha-carried-bc7 0 stdout "level(s)" --pixel-format bc7 \
    --alpha-from "$work/alpha-mask.png" "$png" -o "$work/inert2.dds"
if grep -q "has no effect" "$work/alpha-carried-bc7.err"; then
    echo "FAIL alpha-carried-bc7: a warning for a format that stores alpha"
    fail=$((fail + 1))
fi
check alpha-carried-bc1-3color 0 stdout "level(s)" --pixel-format bc1 --bc1-3color \
    --alpha-from "$work/alpha-mask.png" "$png" -o "$work/inert3.dds"
if grep -q "has no effect" "$work/alpha-carried-bc1-3color.err"; then
    echo "FAIL alpha-carried-bc1-3color: a warning although the flag uses alpha"
    fail=$((fail + 1))
fi
# RDO scores BC4 on red and BC5 on red and green whatever the block stores, so
# a run that stores other channels warns. The bytes are upstream's, unchanged.
check rdo-unscored-channel 0 stderr "RDO scores BC4 on red" --pixel-format bc4 \
    --bc4-channel 2 --rdo-lambda 1 "$png" -o "$work/score1.dds"
check rdo-unscored-channel-bc5 0 stderr "RDO scores BC4 on red and BC5 on red and green" \
    --pixel-format bc5 --bc5-channels 2,3 --rdo-lambda 1 "$png" -o "$work/score2.dds"
check rdo-scored-channel 0 stdout "level(s)" --pixel-format bc4 \
    --rdo-lambda 1 "$png" -o "$work/score3.dds"
if grep -q "RDO scores BC4" "$work/rdo-scored-channel.err"; then
    echo "FAIL rdo-scored-channel: a warning for the channel the pass scores"
    fail=$((fail + 1))
fi
check sweep-takes-no-input 2 stderr "SweepTakesNoInput" --sweep "$work/sweep-list.txt" "$png"
check sweep-writes-no-container 2 stderr "SweepWritesNoContainer" --sweep "$work/sweep-list.txt" \
    --unpack "$work/sweep.png"
check sweep-takes-no-output 2 stderr "SweepWritesNoContainer" --sweep "$work/sweep-list.txt" \
    -o "$work/sweep-out.dds"
check sweep-takes-no-mips 2 stderr "SweepTakesNoMips" --sweep "$work/sweep-list.txt" --mips
check sweep-takes-no-csv 2 stderr "SweepTakesNoCsv" --sweep "$work/sweep-list.txt" \
    --csv "$work/sweep-rows.csv"
# An empty listing names the file it read rather than printing a bare error.
printf '  \n\n \t\r\n' >"$work/sweep-empty.txt"
check sweep-empty 4 stderr "no pictures in the listing" --sweep "$work/sweep-empty.txt"
# A listing with CRLF endings and blank lines is read like a LF one.
printf '%s\r\n\r\n  %s  \r\n' "$png" "$png" >"$work/sweep-crlf.txt"
check sweep-crlf 0 stdout "lambda, avg_rate, avg_psnr" --preset ultrafast --sweep "$work/sweep-crlf.txt"

# The per-run CSV row: two runs append two rows, and a path naming the
# container is refused.
check csv-first 0 stdout "level(s)" "$png" -o "$work/csv1.dds" --csv "$work/rows.csv" --rdo-lambda 0.5
# `-` is stdout for the row too, and leaves no file named `-` behind.
check csv-stdout 0 stdout "0.500000," "$png" -o "$work/csv-stdout.dds" --csv - --rdo-lambda 0.5
# `-` is one row. A status line after it is not a row a reader can parse.
csv_lines=$(grep -c . "$work/csv-stdout.out" || true)
if [ "$csv_lines" -ne 1 ]; then
    echo "FAIL csv-stdout: $csv_lines lines, wanted the row alone"
    fail=$((fail + 1))
elif ! grep -q '^wrote ' "$work/csv-stdout.err"; then
    echo "FAIL csv-stdout: wrote line not on stderr"
    fail=$((fail + 1))
else
    echo "OK   csv-stdout-clean"
fi
check csv-second 0 stdout "level(s)" "$png" -o "$work/csv2.dds" --csv "$work/rows.csv" --rdo-lambda 1.0
rows=$(wc -l <"$work/rows.csv")
if [ "$rows" -ne 2 ]; then
    echo "FAIL csv-second: $rows rows after two runs, wanted 2"
    fail=$((fail + 1))
fi
if ! grep -q "^0.500000," "$work/rows.csv"; then
    echo "FAIL csv-first: the row does not start with the lambda"
    fail=$((fail + 1))
fi

# Concurrent runs share one row file, which is how a batch encodes: the row
# append is a critical section under an exclusive lock, so four runs produce
# four rows, one per lambda, none overwritten or torn.
parallel_lambdas='0.25 0.5 0.75 1.5'
for lambda in $parallel_lambdas; do
    "$tool" "$png" -o "$work/reference-$lambda.dds" --csv - --rdo-lambda "$lambda"
done >"$work/parallel-expected.csv" 2>"$work/parallel-reference.err"
LC_ALL=C sort "$work/parallel-expected.csv" >"$work/parallel-expected.sorted"

parallel_pids=
for lambda in $parallel_lambdas; do
    "$tool" "$png" -o "$work/parallel-$lambda.dds" --csv "$work/parallel.csv" \
        --rdo-lambda "$lambda" >/dev/null &
    parallel_pids="$parallel_pids $!"
done
for pid in $parallel_pids; do
    if ! wait "$pid"; then
        echo "FAIL csv-concurrent: writer $pid failed"
        fail=$((fail + 1))
    fi
done
if [ ! -f "$work/parallel.csv" ] || [ "$(wc -l <"$work/parallel.csv")" -ne 4 ] ||
    ! LC_ALL=C sort "$work/parallel.csv" >"$work/parallel.sorted" ||
    ! cmp -s "$work/parallel-expected.sorted" "$work/parallel.sorted"; then
    echo "FAIL csv-concurrent: expected four complete rows matching the serial runs"
    fail=$((fail + 1))
fi
check csv-equals-output 2 stderr "CsvIsOutput" "$png" -o "$work/csv3.dds" --csv "$work/csv3.dds"

# The measurement writers must not be able to destroy a file the run reads or
# another output it writes. Each case keeps a byte-identical copy of the file it
# would have clobbered, and the copy must survive.
cp "$png" "$work/role-mask.png"
check report-equals-alpha 2 stderr "ReportIsAlpha" "$png" -o "$work/role1.dds" \
    --alpha-from "$work/role-mask.png" --report "$work/role-mask.png"
cmp -s "$png" "$work/role-mask.png" || { echo "FAIL report-equals-alpha: the mask was overwritten"; fail=$((fail + 1)); }

cp "$png" "$work/role-unpack.png"
check csv-equals-unpack 2 stderr "CsvIsUnpack" "$png" -o "$work/role2.dds" \
    --unpack "$work/role-unpack.png" --csv "$work/role-unpack.png"
cmp -s "$png" "$work/role-unpack.png" || { echo "FAIL csv-equals-unpack: the unpacked PNG was appended to"; fail=$((fail + 1)); }

printf '%s\n' "$work/role-pic.png" >"$work/role-list.txt"
cp "$png" "$work/role-pic.png"
check sweep-equals-image 2 stderr "SweepIsImage" --sweep "$work/role-list.txt" \
    --report "$work/role-pic.png"
cmp -s "$png" "$work/role-pic.png" || { echo "FAIL sweep-equals-image: the picture was overwritten"; fail=$((fail + 1)); }

check sweep-equals-listing 2 stderr "SweepIsListing" --sweep "$work/role-list.txt" \
    --report "$work/role-list.txt"
grep -q "role-pic.png" "$work/role-list.txt" || { echo "FAIL sweep-equals-listing: the listing was overwritten"; fail=$((fail + 1)); }

check report-equals-csv 2 stderr "ReportIsCsv" "$png" -o "$work/role3.dds" \
    --csv "$work/role.csv" --report "$work/role.csv"

# A sweep row must measure the same encode a single run does at that lambda,
# including the metric: a positive lambda forces the BC7 base encoder to linear,
# as a single run's does, so a perceptual sweep used to differ here.
printf '%s\n' "$png" >"$work/sweep-one.txt"
"$tool" --preset ultrafast --perceptual --rdo-lambda 1.0 --rdo-sequential \
    --csv "$work/single.csv" "$png" -o "$work/single.dds" >/dev/null
"$tool" --preset ultrafast --perceptual --sweep "$work/sweep-one.txt" \
    --report "$work/sweep-one.csv" >/dev/null
single_row=$(awk -F, 'NF == 3 && $1 == "1.000000" { print $2 "," $3 }' "$work/single.csv")
sweep_row=$(awk -F, 'NF == 5 && $1 == "1.000000" { print $4 "," $5 }' "$work/sweep-one.csv")
if [ "$single_row" != "$sweep_row" ] ||
    ! printf '%s\n' "$single_row" | awk -F, '
        NF == 2 && $1 ~ /^[0-9]+[.][0-9]+$/ && $2 ~ /^[0-9]+[.][0-9]+$/ { valid++ }
        END { exit (NR != 1 || valid != 1) }
    '; then
    echo "FAIL sweep-matches-single: single '$single_row' sweep '$sweep_row'"
    fail=$((fail + 1))
else
    echo "OK   sweep-matches-single"
fi

# This RGB fixture has constant opaque alpha and varying red and green.
# Encoding its alpha in either BC4 or both BC5 slots is exact.
opaque_png=src/png/fixtures/rgb8_4x3.png
check bc4-report-source 0 stdout '^0\.000000,[^,]*,inf$' --pixel-format bc4 --bc4-channel 3 \
    "$opaque_png" -o "$work/bc4-source.dds" --report - --csv -
check bc5-report-source 0 stdout 'bc7enc report' --pixel-format bc5 --bc5-channels 3,3 \
    "$opaque_png" -o "$work/bc5-source.dds" --report -
if ! awk '$1 == "r" && $4 == "inf" { exact = 1 } END { exit !exact }' "$work/bc4-report-source.out" ||
    ! awk '($1 == "r" || $1 == "g") && $4 == "inf" { exact++ } END { exit exact != 2 }' "$work/bc5-report-source.out"; then
    echo "FAIL report-source: a decoded slot differs from the exact source channel"
    fail=$((fail + 1))
fi
printf '%s\n' "$opaque_png" >"$work/sweep-source.txt"
check sweep-source 0 stdout '^1\.000000,[^,]*,inf,[^,]*,inf$' \
    --pixel-format bc4 --bc4-channel 3 --sweep "$work/sweep-source.txt"

# A valid path longer than a small status buffer must not turn success into
# an error after the file is already written.
longdir=$work
long_i=0
while [ "$long_i" -lt 6 ]; do
    longdir="$longdir/abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnop"
    long_i=$((long_i + 1))
done
mkdir -p "$longdir"
check encode-long-output 0 stdout "level(s)" "$png" -o "$longdir/result.dds"
check encode-long-unpack 0 stdout "RGBA" --unpack "$longdir/unpacked.png" "$png" -o "$longdir/result2.dds"
check long-missing-input 3 stderr "cannot read" "$longdir/missing.png"
for name in result.dds result2.dds unpacked.png; do
    if [ ! -s "$longdir/$name" ]; then
        echo "FAIL encode-long-output: $name is missing"
        fail=$((fail + 1))
    fi
done
check bad-unpack-level-needs-unpack 2 stderr "UnpackLevelNeedsUnpack" \
    --mips --unpack-level 1 "$png" -o "$work/x.dds"
check bad-unpack-level-needs-mips 2 stderr "UnpackLevelNeedsMips" \
    --unpack "$work/x.png" --unpack-level 1 "$png" -o "$work/x.dds"
check bad-unpack-level-range 2 stderr "LevelOutOfRange" \
    --mips --unpack "$work/x.png" --unpack-level 9 "$png" -o "$work/x.dds"

# The unpacked file is a PNG at level 0's dimensions.
if ! file "$work/unpacked.png" | grep -q "PNG image data, 5 x 4"; then
    echo "FAIL encode-unpack: the file is not a 5x4 PNG"
    fail=$((fail + 1))
fi
if ! file "$work/unpacked-ktx.png" | grep -q "PNG image data, 5 x 4"; then
    echo "FAIL encode-unpack-ktx2: the file is not a 5x4 PNG"
    fail=$((fail + 1))
fi
if ! file "$work/unpacked-l1.png" | grep -q "PNG image data, 2 x 2"; then
    echo "FAIL encode-unpack-level: the file is not a 2x2 PNG"
    fail=$((fail + 1))
fi
if ! file "$work/unpacked-l0.png" | grep -q "PNG image data, 5 x 4"; then
    echo "FAIL encode-unpack-level0: the file is not a 5x4 PNG"
    fail=$((fail + 1))
fi

# The successful paths must have produced files, and the DDS ones a DX10
# header: 148 bytes plus at least one block per level.
for name in mips.dds one.ktx2 bc1.dds; do
    if [ ! -s "$work/$name" ]; then
        echo "FAIL output $name: missing or empty"
        fail=$((fail + 1))
    fi
done
# `--bc4-channel` must not move BC5's channels: the two formats have separate
# options, so a BC5 encode with the BC4 option set is byte-identical to the
# default one.
./zig-out/bin/bc7enc --pixel-format bc5 "$png" -o "$work/bc5-default.dds" >/dev/null 2>&1
./zig-out/bin/bc7enc --pixel-format bc5 --bc4-channel 3 "$png" -o "$work/bc5-with-bc4-option.dds" >/dev/null 2>&1
if ! cmp -s "$work/bc5-default.dds" "$work/bc5-with-bc4-option.dds"; then
    echo "FAIL bc4-channel-scope: --bc4-channel changed BC5's output"
    fail=$((fail + 1))
fi

# The reverse direction too: `--bc5-channels` must not move BC4, and the BC1
# approximation must not reach a BC7 encode.
./zig-out/bin/bc7enc --pixel-format bc4 "$png" -o "$work/bc4-default.dds" >/dev/null 2>&1
./zig-out/bin/bc7enc --pixel-format bc4 --bc5-channels 2,3 "$png" -o "$work/bc4-with-bc5-option.dds" >/dev/null 2>&1
if ! cmp -s "$work/bc4-default.dds" "$work/bc4-with-bc5-option.dds"; then
    echo "FAIL bc5-channels-scope: --bc5-channels changed BC4's output"
    fail=$((fail + 1))
fi
./zig-out/bin/bc7enc --pixel-format bc7 "$png" -o "$work/bc7-default.dds" >/dev/null 2>&1
./zig-out/bin/bc7enc --pixel-format bc7 --bc1-approx amd "$png" -o "$work/bc7-with-approx.dds" >/dev/null 2>&1
if ! cmp -s "$work/bc7-default.dds" "$work/bc7-with-approx.dds"; then
    echo "FAIL bc1-approx-scope: --bc1-approx changed a BC7 encode"
    fail=$((fail + 1))
fi

# The BC3/4/5 quality options must not reach BC1 or BC7, and within BC3 they
# may change only the leading BC4 alpha half of each 16-byte block.
./zig-out/bin/bc7enc --pixel-format bc1 --bc1-level 18 "$mixed" -o "$work/bc1-q-default.dds" >/dev/null 2>&1
./zig-out/bin/bc7enc --pixel-format bc1 --bc1-level 18 --bc45-hq off --bc45-modes 6 \
    "$mixed" -o "$work/bc1-q-options.dds" >/dev/null 2>&1
if ! cmp -s "$work/bc1-q-default.dds" "$work/bc1-q-options.dds"; then
    echo "FAIL bc45-scope-bc1: the BC3/4/5 options changed a BC1 encode"
    fail=$((fail + 1))
fi
./zig-out/bin/bc7enc --pixel-format bc7 "$mixed" -o "$work/bc7-q-default.dds" >/dev/null 2>&1
./zig-out/bin/bc7enc --pixel-format bc7 --bc45-radius 9 "$mixed" -o "$work/bc7-q-options.dds" >/dev/null 2>&1
if ! cmp -s "$work/bc7-q-default.dds" "$work/bc7-q-options.dds"; then
    echo "FAIL bc45-scope-bc7: --bc45-radius changed a BC7 encode"
    fail=$((fail + 1))
fi
# A scalar-encoder option must not reach the bc7e path.
./zig-out/bin/bc7enc --pixel-format bc7 --scalar-mode6-only "$mixed" -o "$work/bc7-m6-scope.dds" >/dev/null 2>&1
if ! cmp -s "$work/bc7-q-default.dds" "$work/bc7-m6-scope.dds"; then
    echo "FAIL scalar-mode6-scope: --scalar-mode6-only changed a bc7e encode"
    fail=$((fail + 1))
fi
# RDO forces BC7 to the linear metric, as upstream's pass does; without RDO
# the option still selects the perceptual weights.
./zig-out/bin/bc7enc --perceptual --rdo-lambda 1 "$mixed" -o "$work/rdo-perceptual.dds" >/dev/null 2>&1
./zig-out/bin/bc7enc --linear --rdo-lambda 1 "$mixed" -o "$work/rdo-linear.dds" >/dev/null 2>&1
if ! cmp -s "$work/rdo-perceptual.dds" "$work/rdo-linear.dds"; then
    echo "FAIL rdo-perceptual: --perceptual changed a BC7 RDO encode"
    fail=$((fail + 1))
fi
./zig-out/bin/bc7enc --perceptual "$mixed" -o "$work/bc7-perceptual.dds" >/dev/null 2>&1
if cmp -s "$work/bc7-q-default.dds" "$work/bc7-perceptual.dds"; then
    echo "FAIL bc7-perceptual: --perceptual did not change a non-RDO encode"
    fail=$((fail + 1))
fi
./zig-out/bin/bc7enc --pixel-format bc3 "$mixed" -o "$work/bc3-hq.dds" >/dev/null 2>&1
./zig-out/bin/bc7enc --pixel-format bc3 --bc45-hq off "$mixed" -o "$work/bc3-fast.dds" >/dev/null 2>&1
if cmp -s "$work/bc3-hq.dds" "$work/bc3-fast.dds"; then
    echo "FAIL bc45-scope-bc3: --bc45-hq off did not change BC3's alpha"
    fail=$((fail + 1))
fi
# Byte 1 of the file is offset 0; the DX10 payload starts at byte 149. Every
# difference inside a BC3 block must be at block offset 0..7, the BC4 half.
if ! cmp -l "$work/bc3-hq.dds" "$work/bc3-fast.dds" | awk -v hdr=148 '
        { if (($1 - 1 - hdr) % 16 >= 8) bad = 1 }
        END { exit bad ? 1 : 0 }
    '; then
    echo "FAIL bc45-scope-bc3: --bc45-hq off changed BC3's colour half"
    fail=$((fail + 1))
fi

# The worker split is a speed change, mips and RDO included: the bytes must
# not depend on the thread count.
"$tool" --mips --rdo-lambda 1 --threads 1 "$png" -o "$work/threads1.dds" >/dev/null 2>&1
"$tool" --mips --rdo-lambda 1 --threads 4 "$png" -o "$work/threads4.dds" >/dev/null 2>&1
if ! cmp -s "$work/threads1.dds" "$work/threads4.dds"; then
    echo "FAIL thread-equality: --threads changed a mips+RDO encode"
    fail=$((fail + 1))
fi

# A `.ktx` name is KTX1 to a reader; the writer has no KTX1, so inference
# leaves the container as DDS rather than writing KTX2 under that name.
magic=$(dd if="$work/named.ktx" bs=4 count=1 2>/dev/null)
if [ "$magic" != "DDS " ]; then
    echo "FAIL encode-ktx-name: a .ktx name did not fall back to DDS"
    fail=$((fail + 1))
fi
magic=$(dd if="$work/one.ktx2" bs=1 skip=1 count=6 2>/dev/null)
if [ "$magic" != "KTX 20" ]; then
    echo "FAIL encode-ktx2: the file does not carry the KTX2 identifier"
    fail=$((fail + 1))
fi

size=$(wc -c <"$work/bc1.dds")
if [ "$size" -lt 156 ]; then
    echo "FAIL bc1.dds: $size bytes is too small for a DX10 DDS"
    fail=$((fail + 1))
fi

# An output that is not a regular file has no length to truncate, and writing
# to it must still work: `-o /dev/null` is how a timing run discards its file.
if [ -c /dev/null ]; then
    check output-dev-null 0 stdout "level(s)" "$png" -o /dev/null
    check unpack-dev-null 0 stdout "RGBA" "$png" -o "$work/devnull.dds" --unpack /dev/null
else
    echo "SKIP output-dev-null unpack-dev-null: /dev/null is not a character device"
fi
if [ -c /dev/full ]; then
    check output-dev-full 5 stderr "cannot write /dev/full" "$png" -o /dev/full
else
    echo "SKIP output-dev-full: /dev/full is not a character device"
fi
write_only="$work/write-only.dds"
printf 'previous output\n' >"$write_only"
chmod 0200 "$write_only"
if [ -w "$write_only" ] && [ ! -r "$write_only" ]; then
    fail_before_write_only=$fail
    check output-write-only 0 stdout "level(s)" --mips --srgb "$png" -o "$write_only"
    if [ "$fail" -eq "$fail_before_write_only" ]; then
        if [ ! -w "$write_only" ] || [ -r "$write_only" ]; then
            echo "FAIL output-write-only: write-only permissions changed"
            fail=$((fail + 1))
        fi
        chmod u+r "$write_only"
        if ! cmp -s "$work/mips.dds" "$write_only"; then
            echo "FAIL output-write-only: the container bytes differ"
            fail=$((fail + 1))
        fi
    fi
else
    echo "SKIP output-write-only: write-only permissions are not enforced"
fi
if [ "$(uname -s)" = Linux ]; then
    printf '%s\n' "$png" >"$work/write-limit.list"
    status=0
    message=$(
        trap '' XFSZ
        ulimit -f 0
        "$tool" --sweep "$work/write-limit.list" --report "$work/write-limit.csv" 2>&1
    ) || status=$?
    if [ "$status" -eq 5 ] && [ "$message" = "bc7enc: cannot write $work/write-limit.csv: FileTooBig" ]; then
        echo "OK   sweep-write-limit"
    else
        echo "FAIL sweep-write-limit: exit $status, $message"
        fail=$((fail + 1))
    fi
fi

# A read-only descriptor lets the tool start and makes its stdout write fail.
check_unwritable_stdout() {
    name=$1
    shift
    status=0
    "$tool" "$@" 1<"$png" 2>"$work/$name.err" || status=$?
    if [ "$status" -ne 5 ]; then
        echo "FAIL $name: exit $status, wanted 5"
        fail=$((fail + 1))
    elif ! grep -q "cannot write stdout" "$work/$name.err"; then
        echo "FAIL $name: stdout write error not reported on stderr"
        fail=$((fail + 1))
    else
        echo "OK   $name"
    fi
}
check_unwritable_stdout report-stdout-unwritable \
    "$png" -o "$work/full-report.dds" --report -
check_unwritable_stdout csv-stdout-unwritable \
    "$png" -o "$work/full-csv.dds" --csv -
check_unwritable_stdout sweep-stdout-unwritable \
    --preset ultrafast --sweep "$work/sweep-list.txt"
check_unwritable_stdout sweep-report-stdout-unwritable \
    --preset ultrafast --sweep "$work/sweep-list.txt" --report -

if command -v mkfifo >/dev/null 2>&1; then
    rm -f "$work/out.fifo"
    if mkfifo "$work/out.fifo" 2>/dev/null; then
        cat "$work/out.fifo" >"$work/fifo.dds" &
        fifo_reader=$!
        fail_before_fifo=$fail
        check output-fifo 0 stdout "level(s)" "$png" -o "$work/out.fifo"
        if [ "$fail" -ne "$fail_before_fifo" ]; then
            # The encoder may have exited before opening the pipe for writing.
            kill "$fifo_reader" 2>/dev/null || true
        fi
        wait "$fifo_reader" || true
        if [ ! -s "$work/fifo.dds" ]; then
            echo "FAIL output-fifo: the reader received nothing"
            fail=$((fail + 1))
        fi
    else
        echo "SKIP output-fifo: mkfifo could not create $work/out.fifo"
    fi
else
    echo "SKIP output-fifo: mkfifo is not installed"
fi

# Hostile argument vectors look at combinations, which the cases above cannot:
# whatever is passed, the tool exits with a documented code, 0 to 5, and never traps. Runs that could
# succeed write to /dev/null so the check leaves nothing behind.
while IFS= read -r line; do
    [ -n "$line" ] || continue
    status=0
    # shellcheck disable=SC2086 # $line is a space-separated argument vector
    "$tool" $line >/dev/null 2>"$work/hostile.err" || status=$?
    case $status in
        0|1|2|3|4|5) ;;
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
--rdo-lambda nan --pixel-format bc4 --bc4-channel 9
--rdo-lambda -5 --preset fast --threads 99999
--pixel-format bc9 --mips --unpack /dev/null "$png" -o /dev/null
--bc1-level 300 --bc1-3color --bc45-radius -1
--bc5-channels 1 --bc45-modes 7 --bc4-channel 9
--sweep /nonexistent --mips --csv -
--threads 99999 --preset 99 "$png" -o /dev/null
--scalar-uber 9 --reduced-entropy --pixel-format bc3
--rdo-lookback 0 --rdo-smooth-scale 0 --rdo-rms-ratio -1
--unpack-level 99 --unpack /dev/null "$png" -o /dev/null
--alpha-from /nonexistent.png --report /dev/null "$png" -o /dev/null
--percent %s%n --format ktx3 --pixel-format bc1
VECTORS

echo "failures=$fail"
[ "$fail" -eq 0 ]
