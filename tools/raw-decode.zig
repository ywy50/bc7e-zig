//! Development harness: decode a raw block file to RGBA8.
//!
//!   raw-decode FORMAT VARIANT in.bin COUNT out.rgba
//!
//! FORMAT is bc1, bc3, bc4, bc5 or bc7. VARIANT is ideal, ideal_round4, nvidia
//! or amd and only changes BC1 and BC3. The output is COUNT * 16 RGBA8 texels,
//! matching the layout tools/decode-probe.cpp and tools/bc7dec-probe.cpp write.
//! This is a comparison harness, not the command-line tool.
//!
//! Exit 2 is a bad invocation: the wrong number of arguments, a value this
//! harness does not accept, or a file whose length is not COUNT blocks (a
//! mistyped COUNT is the usual cause). Exit 1 is a read, write, or decode
//! failure.

const std = @import("std");
const bc7enc = @import("bc7enc");

pub fn main(init: std.process.Init) void {
    // An allocation failure must not fall out of main: Zig would print a
    // stack trace and its own error line.
    run(init) catch |err| {
        writeStderrFmt(init.io, "raw-decode: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}

fn run(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    // Returning this from main prints Zig's error line instead of exiting 1.
    const args = init.minimal.args.toSlice(arena) catch |err| {
        writeStderrFmt(init.io, "raw-decode: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
    if (args.len != 6) {
        writeStderr(init.io, "usage: raw-decode FORMAT VARIANT in.bin COUNT out.rgba\n");
        std.process.exit(2);
    }

    const format = std.meta.stringToEnum(Format, args[1]) orelse {
        writeStderr(init.io, "raw-decode: format is bc1, bc3, bc4, bc5 or bc7\n");
        std.process.exit(2);
    };
    const variant = std.meta.stringToEnum(bc7enc.decode.Bc1Variant, args[2]) orelse {
        writeStderr(init.io, "raw-decode: variant is ideal, ideal_round4, nvidia or amd\n");
        std.process.exit(2);
    };
    const count = std.fmt.parseInt(usize, args[4], 10) catch {
        writeStderr(init.io, "raw-decode: COUNT must be a number\n");
        std.process.exit(2);
    };
    if (count == 0 or count > (1 << 24)) {
        writeStderr(init.io, "raw-decode: COUNT must be 1..16777216\n");
        std.process.exit(2);
    }

    const block_bytes = format.blockBytes();
    const input = try readFile(init, args[3], arena, count * block_bytes);
    const output = try arena.alloc(u8, count * 16 * 4);

    for (0..count) |index| {
        const block = input[index * block_bytes ..][0..block_bytes];
        var pixels: [16][4]u8 = undefined;
        for (0..16) |i| pixels[i] = .{ 0, 0, 0, 255 };
        switch (format) {
            .bc1 => _ = bc7enc.decode.decodeBc1(block[0..8], &pixels, variant),
            .bc3 => _ = bc7enc.decode.decodeBc3(block[0..16], &pixels, variant),
            .bc4 => bc7enc.decode.decodeBc4(block[0..8], &pixels),
            .bc5 => bc7enc.decode.decodeBc5(block[0..16], &pixels),
            .bc7 => bc7enc.decode.decodeBlock(block[0..16], &pixels) catch {
                writeStderrFmt(init.io, "raw-decode: block {d} is not a valid BC7 block\n", .{index});
                std.process.exit(1);
            },
        }
        @memcpy(output[index * 64 ..][0..64], std.mem.sliceAsBytes(&pixels));
    }

    var file = std.Io.Dir.cwd().createFile(init.io, args[5], .{ .read = @import("builtin").os.tag == .windows, .truncate = false }) catch |err| {
        writeStderrFmt(init.io, "raw-decode: cannot write {s}: {s}\n", .{ args[5], @errorName(err) });
        std.process.exit(1);
    };
    defer file.close(init.io);
    // Empty a regular file only once the handle is open. A write that stops
    // after some bytes are already on disk would otherwise leave a prefix the
    // next reader treats as the finished decode. A pipe has no length.
    const regular = fileIsRegular(init.io, file, args[5]);
    if (regular) setLengthOrExit(init.io, file, args[5], 0);
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(init.io, &buffer);
    // A full disk fails here, after createFile has already succeeded. Leaving
    // that to main prints Zig's error line and does not name the path.
    writer.interface.writeAll(output) catch |err| {
        if (regular) undoShortWrite(init.io, file, args[5]);
        writeStderrFmt(init.io, "raw-decode: cannot write {s}: {s}\n", .{ args[5], @errorName(err) });
        std.process.exit(1);
    };
    writer.interface.flush() catch |err| {
        if (regular) undoShortWrite(init.io, file, args[5]);
        writeStderrFmt(init.io, "raw-decode: cannot write {s}: {s}\n", .{ args[5], @errorName(err) });
        std.process.exit(1);
    };
}

const Format = enum {
    bc1,
    bc3,
    bc4,
    bc5,
    bc7,

    fn blockBytes(self: Format) usize {
        return switch (self) {
            .bc1, .bc4 => 8,
            .bc3, .bc5, .bc7 => 16,
        };
    }
};

fn readFile(init: std.process.Init, path: []const u8, arena: std.mem.Allocator, expected: usize) ![]u8 {
    const bytes = std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(1 << 30)) catch |err| {
        // A fixed buffer would drop the path when it is long, and the path is
        // the whole point of the message; the writer streams instead.
        writeStderrFmt(init.io, "raw-decode: cannot read {s}: {s}\n", .{ path, @errorName(err) });
        std.process.exit(1);
    };
    if (bytes.len != expected) {
        // Same class of mistake as raw-bc7 and psnr: the size on the command
        // line does not match the file, so this is a usage error, not a
        // failed read.
        writeStderrFmt(init.io, "raw-decode: {s} holds {d} bytes, the image needs {d}\n", .{ path, bytes.len, expected });
        std.process.exit(2);
    }
    return bytes;
}

/// Whether `file` is a regular file. A failed stat is fatal: skipping the
/// truncation would leave a previous run's tail after the new bytes.
fn fileIsRegular(io: std.Io, file: std.Io.File, path: []const u8) bool {
    const stat = file.stat(io) catch |err| {
        writeStderrFmt(io, "raw-decode: cannot write {s}: {s}\n", .{ path, @errorName(err) });
        std.process.exit(1);
    };
    return stat.kind == .file;
}

fn setLengthOrExit(io: std.Io, file: std.Io.File, path: []const u8, length: u64) void {
    file.setLength(io, length) catch |err| {
        writeStderrFmt(io, "raw-decode: cannot write {s}: {s}\n", .{ path, @errorName(err) });
        std.process.exit(1);
    };
}

/// Drop a partial write. The file was emptied before the write, so zero is
/// the only length that does not look like a finished decode.
fn undoShortWrite(io: std.Io, file: std.Io.File, path: []const u8) void {
    file.setLength(io, 0) catch |err| {
        writeStderrFmt(io, "raw-decode: {s} may be short: cannot restore its length: {s}\n", .{ path, @errorName(err) });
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
