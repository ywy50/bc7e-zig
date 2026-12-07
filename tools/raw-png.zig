//! Development harness: decode a PNG to raw RGBA8.
//!
//!   raw-png in.png out.rgba
//!
//! The output is the reader's RGBA8 pixels, row-major, top row first, and the
//! dimensions are printed to stderr. This is a comparison harness, not the
//! command-line tool.

const std = @import("std");
const bc7enc = @import("bc7enc");

pub fn main(init: std.process.Init) void {
    // An allocation failure must not fall out of main: Zig would print a
    // stack trace and its own error line.
    run(init) catch |err| {
        writeStderrFmt(init.io, "raw-png: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}

fn run(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    // Returning this from main prints Zig's error line instead of exiting 1.
    const args = init.minimal.args.toSlice(arena) catch |err| {
        writeStderrFmt(init.io, "raw-png: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
    if (args.len != 3) {
        writeStderr(init.io, "usage: raw-png in.png out.rgba\n");
        std.process.exit(2);
    }

    const bytes = std.Io.Dir.cwd().readFileAlloc(init.io, args[1], arena, .limited(1 << 30)) catch |err| {
        writeStderrFmt(init.io, "raw-png: cannot read {s}: {s}\n", .{ args[1], @errorName(err) });
        std.process.exit(1);
    };
    const decoded = bc7enc.png.decode(arena, bytes) catch |err| {
        writeStderrFmt(init.io, "raw-png: {s}: {s}\n", .{ args[1], @errorName(err) });
        std.process.exit(1);
    };

    var file = std.Io.Dir.cwd().createFile(init.io, args[2], .{ .read = @import("builtin").os.tag == .windows, .truncate = false }) catch |err| {
        writeStderrFmt(init.io, "raw-png: cannot write {s}: {s}\n", .{ args[2], @errorName(err) });
        std.process.exit(1);
    };
    defer file.close(init.io);
    // Empty a regular file only once the handle is open. A write that stops
    // after some bytes are already on disk would otherwise leave a prefix the
    // next reader treats as the finished RGBA. A pipe has no length.
    const regular = fileIsRegular(init.io, file, args[2]);
    if (regular) setLengthOrExit(init.io, file, args[2], 0);
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(init.io, &buffer);
    // A full disk fails here, after createFile has already succeeded. Leaving
    // that to main prints Zig's error line and does not name the path.
    writer.interface.writeAll(std.mem.sliceAsBytes(decoded.pixels)) catch |err| {
        if (regular) undoShortWrite(init.io, file, args[2]);
        writeStderrFmt(init.io, "raw-png: cannot write {s}: {s}\n", .{ args[2], @errorName(err) });
        std.process.exit(1);
    };
    writer.interface.flush() catch |err| {
        if (regular) undoShortWrite(init.io, file, args[2]);
        writeStderrFmt(init.io, "raw-png: cannot write {s}: {s}\n", .{ args[2], @errorName(err) });
        std.process.exit(1);
    };

    var out: [128]u8 = undefined;
    const line = try std.fmt.bufPrint(&out, "decoded {d}x{d}\n", .{ decoded.width, decoded.height });
    writeStderr(init.io, line);
}

/// Whether `file` is a regular file. A failed stat is fatal: skipping the
/// truncation would leave a previous run's tail after the new bytes.
fn fileIsRegular(io: std.Io, file: std.Io.File, path: []const u8) bool {
    const stat = file.stat(io) catch |err| {
        writeStderrFmt(io, "raw-png: cannot write {s}: {s}\n", .{ path, @errorName(err) });
        std.process.exit(1);
    };
    return stat.kind == .file;
}

fn setLengthOrExit(io: std.Io, file: std.Io.File, path: []const u8, length: u64) void {
    file.setLength(io, length) catch |err| {
        writeStderrFmt(io, "raw-png: cannot write {s}: {s}\n", .{ path, @errorName(err) });
        std.process.exit(1);
    };
}

/// Drop a partial write. The file was emptied before the write, so zero is
/// the only length that does not look like a finished RGBA image.
fn undoShortWrite(io: std.Io, file: std.Io.File, path: []const u8) void {
    file.setLength(io, 0) catch |err| {
        writeStderrFmt(io, "raw-png: {s} may be short: cannot restore its length: {s}\n", .{ path, @errorName(err) });
    };
}

/// A closed stderr must not replace the exit that follows. The message is the
/// diagnosis; the code is what a caller branches on.
fn writeStderrFmt(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    var buffer: [512]u8 = undefined;
    var file: std.Io.File.Writer = .initStreaming(.stderr(), io, &buffer);
    file.interface.print(fmt, args) catch {};
    file.interface.flush() catch {};
}

fn writeStderr(io: std.Io, text: []const u8) void {
    var buffer: [512]u8 = undefined;
    var file: std.Io.File.Writer = .initStreaming(.stderr(), io, &buffer);
    file.interface.writeAll(text) catch {};
    file.interface.flush() catch {};
}
