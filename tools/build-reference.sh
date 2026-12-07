#!/bin/sh
# Build the reference encoder used for exactness and timing.
#
#   tools/build-reference.sh [OUT] [--no-bc7e]
#
# OUT defaults to zig-out/reference. It writes:
#   bc7enc        the SSE2 build with fast-math off: the byte-exact oracle
#   bc7enc_avx2   the AVX2 build with fast-math off, to show the lane effect
#
# With --no-bc7e it builds only `bc7enc`, without the bc7e.ispc object, so ispc
# is not needed. That binary still covers BC1-BC5 and the scalar BC7 encoder,
# which is what a runner without ISPC can check; the bc7e presets need the
# full build.
#
# The vendored source is not patched. ispc 1.32.0 and a C++ compiler are
# needed unless --no-bc7e is given, in which case only the compiler is.
# CI pins that ispc release because a different one can change the bytes
# the port is compared against; this script refuses any other version
# before it compiles.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
invoke_dir=$PWD
out=${1:-$root/zig-out/reference}
mode=${2:-}
case "$mode" in
'' | --no-bc7e) ;;
*)
    echo "build-reference: unknown option '$mode'; the options are --no-bc7e" >&2
    exit 1
    ;;
esac
# Presence alone is not enough: `ispc --version` must be the release the
# fixtures and CI use. A newer compiler still exits 0 and then the byte
# comparison fails with no mention of the toolchain. Checked before the
# output directory is created. --no-bc7e does not compile bc7e.ispc.
if [ "$mode" != --no-bc7e ]; then
    command -v ispc >/dev/null 2>&1 || {
        echo "build-reference: ispc 1.32.0 is not on PATH. CI pins that release; a different one can change the reference bytes." >&2
        exit 1
    }
    ispc_version=$(ispc --version 2>&1 | head -n 1)
    case "$ispc_version" in
    *"1.32.0 ("*) ;;
    *)
        echo "build-reference: ispc 1.32.0 is required (CI's pin, the release the fixtures were generated with); this one reports: $ispc_version" >&2
        exit 1
        ;;
    esac
fi
# The builds run from the vendored directory, so a relative OUT would otherwise
# resolve against that instead of the caller's directory.
case "$out" in
/*) ;;
*) out="$invoke_dir/$out" ;;
esac
mkdir -p "$out"
cd "$root/vendor/bc7enc_rdo"

build_no_bc7e() {
    g++ -std=c++11 -O2 -DSUPPORT_BC7E=0 \
        -include cstdint -include cstring -fopenmp -fno-pie -no-pie \
        test.cpp bc7enc.cpp bc7decomp.cpp bc7decomp_ref.cpp rgbcx.cpp ert.cpp \
        rdo_bc_encoder.cpp utils.cpp lodepng.cpp \
        -o "$out/bc7enc"
}

build_one() {
    target=$1
    name=$2
    # The sources include "bc7e_ispc.h" in quotes, which finds a file beside
    # them before any -I. Upstream's own CMake build leaves one there, and it
    # would be compiled against instead of the header written below.
    if [ -e bc7e_ispc.h ]; then
        echo "build-reference: $PWD/bc7e_ispc.h is build output left in the vendored tree and would shadow the fresh header; remove it and the other bc7e_ispc*.h and *.o files there" >&2
        exit 1
    fi
    # The sources include "bc7e_ispc.h", so each build gets a directory that
    # holds the header ISPC wrote for it under that name. Nothing is written
    # into the vendored tree, and nothing is read from it but its sources.
    mkdir -p "$out/include_$name"
    ispc bc7e.ispc -g -O2 -o "$out/bc7e_$name.o" -h "$out/include_$name/bc7e_ispc.h" \
        --target="$target" --opt=disable-assertions
    # The parameter probe includes the header by this build's name.
    cp "$out/include_$name/bc7e_ispc.h" "$out/bc7e_ispc_$name.h"
    g++ -std=c++11 -O2 -DSUPPORT_BC7E=1 -I"$out/include_$name" \
        -include cstdint -include cstring -fopenmp -fno-pie -no-pie \
        test.cpp bc7enc.cpp bc7decomp.cpp bc7decomp_ref.cpp rgbcx.cpp ert.cpp \
        rdo_bc_encoder.cpp utils.cpp lodepng.cpp "$out/bc7e_$name.o" \
        -o "$out/$name"
}

if [ "$mode" = --no-bc7e ]; then
    build_no_bc7e
    echo "built $out/bc7enc (no bc7e: BC1-BC5 and the scalar BC7 encoder only)"
    exit 0
fi

build_one sse2 bc7enc
build_one avx2 bc7enc_avx2
echo "built $out/bc7enc (sse2, exactness oracle) and $out/bc7enc_avx2"
