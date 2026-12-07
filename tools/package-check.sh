#!/bin/sh
# Build and test a tree holding exactly the package's file whitelist.
#
#   tools/package-check.sh
#
# `build.zig.zon`'s `.paths` is what `zig fetch` and the package managers see,
# and it excludes `tools/` and `docs/`. A checkout-only target that `zig build
# test` depends on unconditionally would make the published package fail its
# own advertised command, which is not visible from a full checkout. This
# script copies the whitelist into an empty directory and runs the commands the
# README gives a consumer: bare `zig build` and `zig build test`.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The entries inside `.paths = .{ ... }`, quoted and one per line.
sed -n '/\.paths = \.{/,/}/p' build.zig.zon |
    sed -e '1d' -e '$d' -e 's/[",]//g' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' |
    grep -v '^$' >"$work/paths"
if [ ! -s "$work/paths" ]; then
    echo "package-check: build.zig.zon has no .paths entries" >&2
    exit 1
fi

mkdir "$work/pkg"
while read -r entry; do
    [ -e "$entry" ] || { echo "package-check: $entry is listed but missing" >&2; exit 1; }
    cp -R "$entry" "$work/pkg/"
done <"$work/paths"

# The whitelist must not need the checkout around it.
if [ -e "$work/pkg/tools" ] || [ -e "$work/pkg/docs" ]; then
    echo "package-check: the whitelist copied a checkout-only directory" >&2
    exit 1
fi

cd "$work/pkg"
status=0
echo "== zig build"
zig build || status=1
echo "== zig build test"
zig build test || status=1

if [ "$status" -eq 0 ]; then
    echo "package-check: the whitelisted tree builds and tests"
else
    echo "package-check: the whitelisted tree failed"
fi
exit "$status"
