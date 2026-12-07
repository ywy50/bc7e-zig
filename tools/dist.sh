#!/bin/sh
# Build release archives: the ReleaseSafe binary for a target, its licences,
# and the archive's .sha256.
#
#   tools/dist.sh TARGET|all [OUT]
#
# TARGET is one of the five below; `all` builds every one. OUT defaults to
# zig-out/dist. Zig cross-compiles each, so one Linux machine builds the whole
# release; the packaging itself uses GNU tar, sha256sum, zip and file.
#
#   x86_64-linux    bc7enc-x86_64-linux.tar.gz      static
#   aarch64-linux   bc7enc-aarch64-linux.tar.gz     static
#   x86_64-windows  bc7enc-x86_64-windows.zip
#   x86_64-macos    bc7enc-x86_64-macos.tar.gz
#   aarch64-macos   bc7enc-aarch64-macos.tar.gz     ad-hoc signed by the linker
#
# The names carry no version, so releases/latest/download/<name> is always the
# newest. A binary this host can execute — natively, or through qemu-aarch64 or
# wine when installed — must report build.zig.zon's version; the script says
# which ones it could not run.
#
# CI and the release workflow both run this script, so what CI checks is what
# a release ships.
#
# Archive bytes are part of that. Member times follow SOURCE_DATE_EPOCH, or
# the Unix epoch when it is unset; owners are root; names are sorted in the C
# locale; directory modes do not follow the caller's umask. gzip -n drops the
# compressor's timestamp. zip has no equivalent, so its members are touched
# and stored with TZ=UTC.
set -eu

# Name a missing packager before the cross-compile. zip, GNU tar and
# sha256sum are only invoked after `zig build`, so a machine without them
# otherwise spends the build and then stops on `command not found`.
need() {
    command -v "$1" >/dev/null 2>&1 || {
        echo "dist: missing '$1' ($2); install it before building" >&2
        exit 1
    }
}

preflight() {
    need sha256sum "archive checksums"
    need find "staging the tree"
    probe=$(mktemp)
    if ! touch -d @0 "$probe" 2>/dev/null; then
        rm -f "$probe"
        echo "dist: GNU touch is required (touch -d @epoch) so archive members do not follow the clock" >&2
        exit 1
    fi
    rm -f "$probe"
    case "$1" in
    all | *-linux)
        need file "checking the Linux binary is static"
        ;;
    esac
    case "$1" in
    all | *-windows)
        need zip "the Windows archive"
        ;;
    esac
    case "$1" in
    all | *-linux | *-macos)
        need gzip "the .tar.gz archives"
        need tar "the .tar.gz archives"
        if ! tar --version 2>/dev/null | grep -q 'GNU tar'; then
            echo "dist: tar is not GNU tar; the archives need --sort=name, --mtime and --owner" >&2
            exit 1
        fi
        ;;
    esac
}

targets="aarch64-linux aarch64-macos x86_64-linux x86_64-macos x86_64-windows"
target=${1:-}
# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
out=${2:-$root/zig-out/dist}
case "$out" in /*) ;; *) out=$(pwd)/$out ;; esac

usage() {
    echo "usage: tools/dist.sh TARGET|all [OUT]" >&2
    echo "targets: $targets" >&2
    exit 2
}

case "$target" in
all) selected=$targets ;;
'' | *' '*) usage ;;
*)
    case " $targets " in
    *" $target "*) selected=$target ;;
    *) usage ;;
    esac
    ;;
esac

epoch=${SOURCE_DATE_EPOCH:-0}
case "$epoch" in
*[!0-9]*) echo "dist: SOURCE_DATE_EPOCH must be seconds since 1970" >&2; exit 1 ;;
esac
case "$target" in
all | *-windows)
    # ZIP rounds to two-second steps. The following second would round
    # into 2108 and wrap the DOS date back to 1980.
    [ "$epoch" -le 4354819198 ] 2>/dev/null || {
        echo "dist: SOURCE_DATE_EPOCH is too late for Windows ZIP (maximum 2107-12-31 23:59:58 UTC)" >&2
        exit 1
    }
    ;;
esac

preflight "$target"
version=$(sed -n 's/^ *\.version = "\([^"]*\)",.*/\1/p' "$root/build.zig.zon" | head -1)
[ -n "$version" ] || { echo "dist: no .version in build.zig.zon" >&2; exit 1; }

build_archive() (
    target=$1
    archive=$2

    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    cd "$root"

    zig build -Doptimize=ReleaseSafe -Dtarget="$target" --prefix "$work/build"
    exe=bc7enc
    case "$target" in *-windows) exe=bc7enc.exe ;; esac
    bin="$work/build/bin/$exe"

    # Check that the Linux binaries are statically linked.
    case "$target" in
    *-linux)
        command -v file >/dev/null 2>&1 || { echo "dist: 'file' is needed to check the binary is static" >&2; exit 1; }
        # -b: the path is in the default output, so a directory named
        # "dynamically" would look like a dynamically linked binary.
        linkage=$(file -b "$bin") || {
            status=$?
            echo "dist: cannot check linkage of $bin" >&2
            exit "$status"
        }
        case "$linkage" in
        *dynamically*)
            echo "dist: $bin is dynamically linked; Linux releases are static" >&2
            exit 1
            ;;
        esac
        ;;
    esac

    # The binary proves its version wherever this host can run it.
    runner=
    case "$target" in
    "$(uname -m)-linux") [ "$(uname -s)" = Linux ] && runner="env" ;;
    aarch64-linux) runner=$(command -v qemu-aarch64 || command -v qemu-aarch64-static || true) ;;
    x86_64-windows) [ "$(uname -m)" = x86_64 ] && runner=$(command -v wine || true) ;;
    "$(uname -m | sed s/arm64/aarch64/)-macos") [ "$(uname -s)" = Darwin ] && runner="env" ;;
    esac
    if [ -n "$runner" ]; then
        reported=$(WINEDEBUG=-all "$runner" "$bin" --version) || {
            status=$?
            echo "dist: cannot read the version from the $target binary" >&2
            exit "$status"
        }
        reported=$(printf '%s' "$reported" | tr -d '\r')
        [ "$reported" = "$version" ] || {
            echo "dist: the $target binary reports '$reported', build.zig.zon says $version" >&2
            exit 1
        }
        echo "dist: $target reports $version"
    else
        echo "dist: $target built but not run: this host cannot execute it"
    fi

    name="bc7enc-$target"
    stage="$out/$name"
    rm -rf "$stage"
    mkdir -p "$stage/licenses"
    cp "$bin" LICENSE NOTICE README.md CHANGELOG.md "$stage/"
    cp LICENSES/*.txt "$stage/licenses/"
    # LICENSES/bc7enc_rdo.txt is the original's licence file, kept beside the
    # others so an archive does not need the vendored tree.
    mv "$stage/licenses/bc7enc_rdo.txt" "$stage/licenses/bc7enc_rdo-LICENSE.txt"

    # Archive bytes must not depend on the clock, the umask, the locale, or
    # directory order. SOURCE_DATE_EPOCH is that timestamp when the caller set
    # one; otherwise the epoch, which every rebuild shares. ustar has no atime
    # or ctime headers (pax would store the clock). gzip of a pipe-less file
    # with -n stores no name and no timestamp. Zip cannot represent dates
    # before 1980, so an epoch of 0 is stored as 1980-01-01, still stably.
    find "$stage" -exec touch -d "@$epoch" {} +
    find "$stage" -type d -exec chmod 755 {} +
    find "$stage" -type f -exec chmod 644 {} +
    chmod 755 "$stage/$exe"

    # Keep a previous archive and checksum until both replacements are ready.
    # Stage them on the destination filesystem so publication uses renames.
    publish=$(mktemp -d "$out/.$name.XXXXXX")
    trap 'rm -rf "$work" "$publish"' EXIT

    case "$target" in
    *-windows)
        # zip records local time and readdir order. Touch above fixed the times;
        # the list is sorted, and TZ=UTC makes the DOS timestamp follow the epoch
        # rather than the host's zone. An empty list is a failed stage.
        (cd "$out" && find "$name" -print >"$work/zip-list")
        LC_ALL=C sort -o "$work/zip-list" "$work/zip-list"
        [ -s "$work/zip-list" ]
        (cd "$out" && TZ=UTC zip -q -X -@ "$publish/$archive" <"$work/zip-list")
        ;;
    *)
        LC_ALL=C TZ=UTC tar -C "$out" --format=ustar --sort=name --mtime="@$epoch" \
            --owner=0 --group=0 --numeric-owner \
            -cf "$work/archive.tar" "$name"
        gzip -n -c "$work/archive.tar" >"$publish/$archive"
        ;;
    esac
    (cd "$publish" && sha256sum "$archive" >"$archive.sha256")
    for member in "$archive" "$archive.sha256"; do
        if [ -d "$out/$member" ]; then
            echo "dist: cannot replace $out/$member: it is a directory" >&2
            exit 1
        fi
    done
    mv -f "$publish/$archive" "$publish/$archive.sha256" "$out/"
    cat "$out/$archive.sha256"
)

set --
for each in $selected; do
    case "$each" in
    *-windows) archive="bc7enc-$each.zip" ;;
    *) archive="bc7enc-$each.tar.gz" ;;
    esac
    build_archive "$each" "$archive"
    set -- "$@" "$archive.sha256"
done

# Consolidate the per-archive checksums from this invocation in filename order.
(cd "$out" && cat "$@" >checksums.txt)
echo "wrote $out/checksums.txt"
# One SBOM for the release, identical whichever target was just built: it
# describes the tool, the upstream project and the compiler, not the archive.
"$root/tools/sbom.sh" >"$out/sbom.json"
echo "wrote $out/sbom.json"
