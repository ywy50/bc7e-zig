#!/bin/bash
# A CLOCK_MONOTONIC reader, as a small binary.
#
# `date +%s%N` and Time::HiRes::time read the wall clock. A forward NTP step,
# or an operator setting the clock, lands inside the sample. Spawning python
# or perl to read the monotonic clock is the right clock and the wrong cost:
# the runtime starts after the command returns and before the second read, so
# every sample grows by tens of milliseconds. This binary starts about as
# fast as `date`.
#
# build_monotonic_ns DIR prints the executable path, or returns 1 when no
# compiler is available or the binary is not a monotonic clock. DIR is
# removed by the caller.

build_monotonic_ns() {
    local dir=$1
    local src="$dir/now-ns.c"
    local dest="$dir/now-ns"
    local built=0
    local sample real_s
    cat >"$src" <<'EOF'
#define _POSIX_C_SOURCE 199309L
#include <time.h>
#include <stdio.h>
int main(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 1;
    printf("%lld\n", (long long)ts.tv_sec * 1000000000LL + (long long)ts.tv_nsec);
    return 0;
}
EOF
    if command -v cc >/dev/null 2>&1; then
        if cc -O2 -o "$dest" "$src" >/dev/null 2>&1 || cc -o "$dest" "$src" >/dev/null 2>&1; then
            built=1
        fi
    fi
    if [ "$built" -eq 0 ] && command -v zig >/dev/null 2>&1; then
        if zig cc -O2 -o "$dest" "$src" >/dev/null 2>&1 || zig cc -o "$dest" "$src" >/dev/null 2>&1; then
            built=1
        fi
    fi
    rm -f "$src"
    if [ "$built" -eq 0 ]; then
        return 1
    fi
    sample=$("$dest" 2>/dev/null) || return 1
    case "$sample" in
        ''|*[!0-9]*) return 1 ;;
    esac
    # Within a day of `date +%s` means this binary read the wall clock.
    # Time since boot is not that close unless the machine booted in 1970.
    real_s=$(date +%s 2>/dev/null) || real_s=
    if [ -n "$real_s" ] && [ $((real_s - sample / 1000000000)) -lt 86400 ]; then
        rm -f "$dest"
        return 1
    fi
    printf '%s\n' "$dest"
}
