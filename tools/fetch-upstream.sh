#!/bin/sh
# Fetch the original at the pinned commit into vendor/bc7enc_rdo/.
#
#   tools/fetch-upstream.sh
#
# The comparison and fixture scripts build and read the original from that
# directory. A tree that carries it already — this repository does — is left
# alone; a tree exported without it (tools/export-public.sh) gets it here. The
# commit is the one docs/migrations/0001-upstream-pin.md records.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
pin=b9438627eef73a1157e84201b6fa6eb2ffd6d9f0
dest=$root/vendor/bc7enc_rdo

if [ -f "$dest/bc7e.ispc" ]; then
    echo "fetch-upstream: $dest is already there"
    exit 0
fi
if [ -e "$dest" ]; then
    echo "fetch-upstream: $dest exists but holds no bc7e.ispc; remove it and run again" >&2
    exit 1
fi
grep -q "$pin" "$root/docs/migrations/0001-upstream-pin.md" || {
    echo "fetch-upstream: the pin in this script is not the one docs/migrations/0001-upstream-pin.md records" >&2
    exit 1
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL -o "$work/upstream.tar.gz" "https://github.com/richgel999/bc7enc_rdo/archive/$pin.tar.gz"
tar -xzf "$work/upstream.tar.gz" -C "$work"
# The archive is named by its commit; this checks it is that tree and whole.
echo "e10f27ea5993679305537eafd854d9f0b58836470b5646b13858eac5593b4b8f  $work/bc7enc_rdo-$pin/bc7e.ispc" | sha256sum -c - >/dev/null || {
    echo "fetch-upstream: the fetched bc7e.ispc is not the pinned file" >&2
    exit 1
}
mkdir -p "$root/vendor"
mv "$work/bc7enc_rdo-$pin" "$dest"
echo "fetch-upstream: fetched $pin into $dest"
