#!/bin/sh
# Build the upstream reference tool from the vendored tree, with the flags
# current CMake and GCC need. The source is not patched.
#
#   tools/build-upstream.sh [BUILD_DIR]
#
# BUILD_DIR defaults to zig-out/upstream. The binary is $BUILD_DIR/bc7enc.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
build=${1:-$root/zig-out/upstream}

# Upstream's CMake writes bc7e.o and bc7e_ispc.h into the source directory
# (vendor/bc7enc_rdo/CMakeLists.txt). Configure a copy under the build tree
# so that output does not land in vendor/.
mkdir -p "$build"
src="$build/src"
rm -rf "$src"
mkdir -p "$src"
cp -a "$root/vendor/bc7enc_rdo/." "$src/"
cmake -S "$src" -B "$build/cmake" \
  -DSUPPORT_BC7E=TRUE \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -DCMAKE_CXX_FLAGS="-include cstdint -include cstring -O2" \
  -DCMAKE_C_FLAGS="-include stdint.h -include string.h -O2" \
  -DCMAKE_EXE_LINKER_FLAGS="-no-pie" \
  -DCMAKE_RUNTIME_OUTPUT_DIRECTORY="$build"
cmake --build "$build/cmake" -j
test -x "$build/bc7enc"
echo "built $build/bc7enc"
