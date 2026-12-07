#!/bin/sh
# Run the shellcheck CI runs.
#
#   zig build shellcheck
#   tools/shellcheck.sh
#
# CI uses this script with its downloaded copy of ShellCheck 0.11.0.
# Ubuntu 24.04's package is 0.9.0, which drops the optional checks
# .shellcheckrc enables, so a passing run of that package is not the CI run.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"

want=0.11.0
command -v shellcheck >/dev/null 2>&1 || {
    echo "shellcheck: ShellCheck $want is not on PATH. CI runs $want; Ubuntu 24.04's package is 0.9.0 and does not match." >&2
    exit 1
}

got=$(shellcheck --version | sed -n 's/^version: //p')
if [ "$got" != "$want" ]; then
    echo "shellcheck: need $want (the version CI runs); this one reports '${got:-unknown}'." >&2
    exit 1
fi

exec shellcheck -S style --check-sourced tools/*.sh
