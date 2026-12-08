#!/bin/sh
# Check one release archive the way someone who downloaded it would use it.
#
#   tools/verify-archive.sh TARGET DIR
#
# DIR holds bc7enc-TARGET.tar.gz (or .zip for Windows) and its .sha256, as
# tools/dist.sh writes them and a release publishes them. The script checks
# the checksum, unpacks the archive, and runs the binary: --version must print
# build.zig.zon's version, and encoding the committed fixture at the default
# preset must write the block bytes of the upstream reference, which are
# committed beside it. It runs on the target's own system; RUNNER names an
# emulator to run the binary through instead (qemu-aarch64, wine).
set -eu

target=${1:?usage: tools/verify-archive.sh TARGET DIR}
# A set CDPATH makes cd print the directory, which this assignment would keep.
dir=$(cd "${2:?usage: tools/verify-archive.sh TARGET DIR}" >/dev/null && pwd)
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
version=$(sed -n 's/^ *\.version = "\([^"]*\)",.*/\1/p' "$root/build.zig.zon" | head -1)

case "$target" in
*-windows) archive="bc7enc-$target.zip" exe=bc7enc.exe ;;
*) archive="bc7enc-$target.tar.gz" exe=bc7enc ;;
esac

cd "$dir"
if ! IFS= read -r checksum <"$archive.sha256"; then
    echo "verify-archive: cannot read the checksum from $archive.sha256" >&2
    exit 1
fi
digest=${checksum%% *}
case "$checksum" in
"$digest  $archive" | "$digest *$archive") ;;
*) echo "verify-archive: $archive.sha256 does not name $archive" >&2; exit 1 ;;
esac
# Hash the archive we will extract. A checksum file passed to -c can name
# another file, leaving this archive unchecked.
if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum -b "$archive")
else
    actual=$(shasum -a 256 -b "$archive")
fi
if [ "$(printf '%s' "$digest" | tr 'A-F' 'a-f')" != "${actual%% *}" ]; then
    echo "verify-archive: $archive does not match $archive.sha256" >&2
    exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$archive" in
*.zip)
    # The Windows verify runner has no unzip. bsdtar (Git Bash) and 7-Zip do
    # read zip; GNU tar does not, so only use tar when it recognises the file.
    if command -v unzip >/dev/null 2>&1; then
        unzip -q "$archive" -d "$work"
    elif tar -tf "$archive" >/dev/null 2>&1; then
        tar -xf "$archive" -C "$work"
    elif command -v 7z >/dev/null 2>&1; then
        7z x -y "-o$work" "$archive" >/dev/null
    else
        echo "verify-archive: need unzip, 7z, or a tar that reads zip to open $archive" >&2
        exit 1
    fi
    ;;
*) tar -xzf "$archive" -C "$work" ;;
esac
bin="$work/bc7enc-$target/$exe"
for file in LICENSE NOTICE README.md CHANGELOG.md; do
    [ -f "$work/bc7enc-$target/$file" ] || { echo "verify-archive: $archive has no $file" >&2; exit 1; }
done

# The fixture is copied beside the unpacked archive and named by a relative
# path from there, as a user in that directory would name it.
cp "$root/src/bc7e/fixtures/mixed_128x64.png" "$work/in.png"
cd "$work"
bin="bc7enc-$target/$exe"

reported=$(WINEDEBUG=-all ${RUNNER:-} "$bin" --version) || {
    status=$?
    echo "verify-archive: cannot read the version from $bin in $archive" >&2
    exit "$status"
}
reported=$(printf '%s' "$reported" | tr -d '\r')
[ "$reported" = "$version" ] || { echo "verify-archive: $target reports '$reported', expected $version" >&2; exit 1; }

WINEDEBUG=-all ${RUNNER:-} "$bin" in.png -o out.dds >/dev/null
# A DX10 DDS is a 148-byte header and then the blocks.
tail -c +149 out.dds >out.blocks || {
    status=$?
    echo "verify-archive: cannot read the DDS payload written by $target" >&2
    exit "$status"
}
cmp out.blocks "$root/src/bc7e/fixtures/mixed_128x64_p6_linear.bc7" || {
    echo "verify-archive: $target wrote blocks that differ from the reference fixture" >&2
    exit 1
}
# An absolute path too, where the system's spelling of one is this shell's.
# An emulator or a Windows path translation uses a different spelling, so
# that run is not the check a user on the target system would make.
if [ -n "${RUNNER:-}" ]; then
    echo "verify-archive: skip absolute path: RUNNER=${RUNNER} runs the binary, and this shell's path is not the one it opens"
elif command -v cygpath >/dev/null 2>&1; then
    echo "verify-archive: skip absolute path: cygpath is present, so this shell's path spelling is not the one the binary opens"
else
    "$work/$bin" "$work/in.png" -o "$work/absolute.dds" >/dev/null
    cmp -s out.dds absolute.dds || { echo "verify-archive: $target wrote another file for an absolute path" >&2; exit 1; }
fi
echo "verify-archive: $archive ok: checksum, version $version, reference bytes"
