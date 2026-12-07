#!/bin/sh
# Export the port without the vendored original, as the tree a public
# repository would hold.
#
#   tools/export-public.sh OUT
#
# OUT must not exist. It receives the committed tree at HEAD minus vendor/,
# with vendor/ ignored there so tools/fetch-upstream.sh can put the original
# back for the comparison scripts. The export is then checked where it stands:
# the test suite, the docs check and the package check must pass without the
# original present.
#
# What it produces is still a port: every file keeps its licence header and
# NOTICE names the source. It only stops carrying a copy of that source. The
# script makes no repository and publishes nothing; that is a person's step.
set -eu

out=${1:?usage: tools/export-public.sh OUT}
# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
# Resolved against the caller's directory before anything changes directory:
# a relative OUT checked here and created after `cd` would be two places.
case "$out" in /*) ;; *) out=$(pwd)/$out ;; esac
[ ! -e "$out" ] || { echo "export-public: $out exists; name a directory that does not" >&2; exit 1; }
case "$out/" in "$root"/*) echo "export-public: $out is inside the repository; export somewhere else" >&2; exit 1 ;; esac
cd "$root"
if [ -n "$(git status --porcelain)" ]; then
    echo "export-public: the tree has uncommitted changes; the export is of HEAD, so commit or stash first" >&2
    exit 1
fi

mkdir -p "$out"
# What stays private, relative to the root.
git archive HEAD -- . ':(exclude)vendor' | tar -x -C "$out"
printf '# The original is fetched by tools/fetch-upstream.sh, not committed.\nvendor/\n' >>"$out/.gitignore"

cd "$out"
trap 'echo "export-public: a check failed; $out holds the export that failed it and must be removed before a rerun" >&2' EXIT
zig build test
zig build docs-check
tools/package-check.sh >/dev/null
echo "export-public: $out holds $(find . -type f -not -path './.zig-cache/*' -not -path './zig-out/*' | wc -l) files and passes its checks without vendor/"
trap - EXIT
echo "export-public: to compare with the original there, run tools/fetch-upstream.sh, then tools/build-reference.sh"
