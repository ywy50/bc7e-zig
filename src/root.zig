//! bc7enc: a Zig port of Richard Geldreich's bc7enc_rdo.
//!
//! See NOTICE for the provenance of every ported part and the licence each
//! part carries. New code is MIT: see LICENSE.

const std = @import("std");

// The container and PNG size arithmetic is done in `usize`: a BC7 level of
// 65536x65536 is 2^28 four-by-four blocks, whose payload is 2^32 bytes — one
// more than a 32-bit `usize` can address, and it must be representable before
// the bounds check runs. The library therefore requires a 64-bit target rather
// than silently trapping on a supported build.
comptime {
    if (@bitSizeOf(usize) < 64)
        @compileError("bc7enc requires a 64-bit target: block and container sizes are computed in usize");
}

pub const version = @import("build_options").version;

pub const bc7e = @import("bc7e.zig");
pub const bc7enc = @import("bc7enc.zig");
pub const decode = @import("decode.zig");
pub const decode_fast = @import("decode_fast.zig");
pub const ert = @import("ert.zig");
pub const image = @import("image.zig");
pub const png = @import("png.zig");
pub const dds = @import("dds.zig");
pub const ktx2 = @import("ktx2.zig");
pub const rgbcx = @import("rgbcx.zig");
pub const report = @import("report.zig");
pub const tool = @import("tool.zig");

test {
    _ = @import("bc7e.zig");
    _ = @import("bc7enc.zig");
    _ = @import("decode.zig");
    _ = @import("decode_fast.zig");
    _ = @import("ert.zig");
    _ = @import("image.zig");
    _ = @import("png.zig");
    _ = @import("dds.zig");
    _ = @import("ktx2.zig");
    _ = @import("rgbcx.zig");
    _ = @import("report.zig");
    _ = @import("tool.zig");
}

pub fn run(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    // Returning this to main would print Zig's own error line and a trace.
    const args = init.minimal.args.toSlice(arena) catch |err| failNamed(init.io, err);
    // The common `bc7enc --help` / `--version` case, before any file access.
    // `tool.parseArgs` honours the same two flags in any position, so this is
    // only the fast path.
    if (args.len >= 2 and (std.mem.eql(u8, args[1], "--version") or std.mem.eql(u8, args[1], "version"))) {
        tool.printVersion(init.io) catch |err| failNamed(init.io, err);
        return;
    }
    if (args.len >= 2 and (std.mem.eql(u8, args[1], "--help") or std.mem.eql(u8, args[1], "help"))) {
        writeAll(init.io, .stdout(), tool.help_text) catch |err| failNamed(init.io, err);
        return;
    }
    tool.run(init) catch |err| failNamed(init.io, err);
}

/// Report an error the tool did not already exit on, and exit 1. A read,
/// decode or write failure leaves from the tool with its own code; this path
/// is what remains, including `--version` and `--help` failing to write to
/// stdout. Returning those to `main` would print Zig's own `error: WriteFailed`
/// line instead of the tool's.
fn failNamed(io: std.Io, err: anyerror) noreturn {
    var buffer: [256]u8 = undefined;
    const line = std.fmt.bufPrint(&buffer, "bc7enc: {s}\n", .{@errorName(err)}) catch "bc7enc: failed\n";
    writeAll(io, .stderr(), line) catch {};
    std.process.exit(@backingInt(tool.Exit.failed));
}

fn writeAll(io: std.Io, file: std.Io.File, text: []const u8) !void {
    var buffer: [512]u8 = undefined;
    var writer: std.Io.File.Writer = .initStreaming(file, io, &buffer);
    try writer.interface.writeAll(text);
    try writer.interface.flush();
}
