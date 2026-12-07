#!/bin/sh
# Build a package tree and consume it as another Zig project would.
#
#   tools/consumer-check.sh
#
# `tools/package-check.sh` proves the whitelisted tree can build and test
# itself. This one proves the thing a package is *for*: a separate project whose
# `build.zig.zon` depends on it by path, importing `bc7enc` as a module, calling
# the encoder and decoding what it produced. The dependency is the `.paths` copy,
# not the checkout, so a module that needs a file outside the whitelist fails
# here and nowhere else.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The package tree, exactly as `build.zig.zon` publishes it.
sed -n '/\.paths = \.{/,/}/p' build.zig.zon |
    sed -e '1d' -e '$d' -e 's/[",]//g' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' |
    grep -v '^$' >"$work/paths"
[ -s "$work/paths" ] || { echo "consumer-check: build.zig.zon has no .paths entries" >&2; exit 1; }
mkdir "$work/pkg"
while read -r entry; do
    [ -e "$entry" ] || { echo "consumer-check: $entry is listed but missing" >&2; exit 1; }
    cp -R "$entry" "$work/pkg/"
done <"$work/paths"

mkdir "$work/consumer"
cat >"$work/consumer/build.zig.zon" <<'EOF'
.{
    .name = .consumer,
    .version = "0.0.0",
    .fingerprint = 0x705b37278cbc9b78,
    .minimum_zig_version = "0.17.1",
    .dependencies = .{
        .bc7enc = .{ .path = "../pkg" },
    },
    .paths = .{ "build.zig", "build.zig.zon", "main.zig" },
}
EOF
cat >"$work/consumer/build.zig" <<'EOF'
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("bc7enc", .{ .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{
        .name = "consumer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "bc7enc", .module = dep.module("bc7enc") } },
        }),
    });
    b.installArtifact(exe);
}
EOF
cat >"$work/consumer/main.zig" <<'EOF'
const std = @import("std");
const bc7enc = @import("bc7enc");

pub fn main(init: std.process.Init) !void {
    var pixels: [16][4]u8 = undefined;
    for (&pixels, 0..) |*pixel, i| pixel.* = .{ @truncate(i * 17), @truncate(i * 3), @truncate(i * 29), 255 };
    const params = bc7enc.bc7e.Params.fast(.linear);
    const block = bc7enc.bc7e.compressBlock(&pixels, &params);

    // The decoder is part of the same module, so the consumer checks its own
    // output rather than trusting the encoder's return value.
    var decoded: [16][4]u8 = undefined;
    try bc7enc.decode.decodeBlock(&block, &decoded);

    var out: [64]u8 = undefined;
    var writer: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &out);
    try writer.interface.print("block={x}\n", .{block});
    try writer.interface.flush();
}
EOF

cd "$work/consumer"
status=0
echo "== zig build (consumer of the package tree)"
zig build || status=1
if [ "$status" -eq 0 ]; then
    line=$(./zig-out/bin/consumer)
    case $line in
        block=????????????????????????????????) echo "OK   $line" ;;
        *) echo "FAIL the consumer printed '$line'"; status=1 ;;
    esac
fi

if [ "$status" -eq 0 ]; then
    echo "consumer-check: the package tree builds and works as a dependency"
else
    echo "consumer-check: the package tree is not consumable"
fi
exit "$status"
