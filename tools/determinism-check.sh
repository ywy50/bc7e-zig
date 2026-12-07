#!/bin/bash
# Run the suite as other machines would compile it, to show the bytes do not
# depend on the instruction set.
#
#   tools/determinism-check.sh
#
# `zig build test` holds the golden test: fourteen SHA-256 digests of bc7e's
# blocks, one per preset and metric, at four thread counts and through every
# kernel the CPU can run. This script repeats the suite built for each x86-64
# feature level, and for ARM64 under qemu when qemu-aarch64 is installed; a
# digest that differed on any of them would fail it. A plain x86-64 build also
# carries the v2 and v3 kernels, so that run compares three compilations.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
run() {
    # Keep a passing run quiet. On failure, print the compiler or test log:
    # re-running one of these suites is the slow path, and the log is the
    # only record of which digest or build error failed.
    local log="$work/run.log"
    if "$@" >"$log" 2>&1; then
        echo "ok    $*"
    else
        echo "FAIL  $*"
        cat "$log"
        failures=$((failures + 1))
    fi
    rm -f "$log"
}

for cpu in x86_64 x86_64_v2 x86_64_v3 x86_64_v4; do
    # A test binary built for a level this CPU lacks would trap, not fail.
    case $cpu in x86_64_v4) flag=avx512bw ;; x86_64_v3) flag=avx2 ;; x86_64_v2) flag=sse4_2 ;; *) flag=sse2 ;; esac
    if ! grep -qw "$flag" /proc/cpuinfo; then
        echo "skip  -Dcpu=$cpu: this CPU has no $flag"
        continue
    fi
    run zig build test -Doptimize=ReleaseFast -Dcpu="$cpu"
done
run zig build test -Doptimize=ReleaseSafe -Dcpu=x86_64
run zig build test -Dcpu=x86_64

# Zig runs foreign tests through `qemu-aarch64`; some systems install only the
# static build under another name.
qemu=$(command -v qemu-aarch64 || command -v qemu-aarch64-static || true)
if [ -n "$qemu" ]; then
    mkdir -p "$work/qemu"
    ln -s "$qemu" "$work/qemu/qemu-aarch64"
    PATH="$work/qemu:$PATH" run zig build test -Doptimize=ReleaseFast -Dtarget=aarch64-linux -fqemu
else
    echo "skip  aarch64-linux: no qemu-aarch64"
fi

echo "failures=$failures"
[ "$failures" -eq 0 ]
