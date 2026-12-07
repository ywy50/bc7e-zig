//! Development harness: encode a raw RGBA8 file to BC7 blocks.
//!
//!   zig run -O ReleaseFast tools/raw-bc7.zig -- in.rgba W H PRESET METRIC THREADS out.bin
//!
//! PRESET is 0 (ultrafast) through 6 (slowest). METRIC is linear or
//! perceptual. THREADS 0 means one per CPU. The image is padded to a multiple
//! of four by repeating its last row and column, as the upstream tool does.
//!
//! This is a comparison harness, not the command-line tool (step 3).

const std = @import("std");
const bc7enc = @import("bc7enc");
const bc7e = bc7enc.bc7e;

pub fn main(init: std.process.Init) void {
    // An allocation or encode failure must not fall out of main: Zig would
    // print a stack trace and its own error line.
    run(init) catch |err| {
        var buffer: [128]u8 = undefined;
        const line = std.fmt.bufPrint(&buffer, "raw-bc7: {s}\n", .{@errorName(err)}) catch "raw-bc7: failed\n";
        writeStderr(init.io, line);
        std.process.exit(1);
    };
}

fn run(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    // Returning this from main prints Zig's error line instead of exiting 1.
    const args = init.minimal.args.toSlice(arena) catch {
        writeStderr(init.io, "raw-bc7: cannot read arguments\n");
        std.process.exit(1);
    };
    if (args.len != 8 and args.len != 9) {
        writeStderr(init.io, "usage: raw-bc7 in.rgba W H PRESET METRIC THREADS [CONFIG] out.bin\n");
        std.process.exit(2);
    }

    const w = std.fmt.parseInt(usize, args[2], 10) catch {
        writeStderr(init.io, "raw-bc7: W must be a number\n");
        std.process.exit(2);
    };
    const h = std.fmt.parseInt(usize, args[3], 10) catch {
        writeStderr(init.io, "raw-bc7: H must be a number\n");
        std.process.exit(2);
    };
    const preset = std.fmt.parseInt(u32, args[4], 10) catch {
        writeStderr(init.io, "raw-bc7: PRESET must be a number\n");
        std.process.exit(2);
    };
    const metric: bc7e.Metric = if (std.mem.eql(u8, args[5], "linear"))
        .linear
    else if (std.mem.eql(u8, args[5], "perceptual"))
        .perceptual
    else {
        writeStderr(init.io, "raw-bc7: METRIC is linear or perceptual\n");
        std.process.exit(2);
    };
    const threads = std.fmt.parseInt(usize, args[6], 10) catch {
        writeStderr(init.io, "raw-bc7: THREADS must be a number\n");
        std.process.exit(2);
    };
    // A zero or huge side makes `w * h * 4` trap, or `w - 1` wrap, before the
    // length check can refuse the file.
    if (w == 0 or h == 0 or w > (1 << 16) or h > (1 << 16)) {
        writeStderr(init.io, "raw-bc7: W and H must be 1..65536\n");
        std.process.exit(2);
    }
    const config: ?[]const u8 = if (args.len == 9) args[7] else null;
    const out_path: []const u8 = if (args.len == 9) args[8] else args[7];

    // A checked product: `W * H * 4` traps in Debug when it does not fit in
    // `usize`, and wraps in ReleaseFast, where an empty file can then pass
    // the length check.
    const rgba_bytes: ?usize = blk: {
        const pixels = std.math.mul(usize, w, h) catch break :blk null;
        break :blk std.math.mul(usize, pixels, 4) catch null;
    };
    const raw = std.Io.Dir.cwd().readFileAlloc(init.io, args[1], arena, .limited(1 << 30)) catch |err| {
        const line = std.fmt.allocPrint(arena, "raw-bc7: cannot read {s}: {s}\n", .{ args[1], @errorName(err) }) catch "raw-bc7: cannot read input\n";
        writeStderr(init.io, line);
        std.process.exit(1);
    };
    if (rgba_bytes == null or raw.len != rgba_bytes.?) {
        writeStderr(init.io, "raw-bc7: input length does not match W*H*4\n");
        std.process.exit(2);
    }

    const pixels = try bc7enc.image.blockTexels(arena, .{
        .width = w,
        .height = h,
        .pixels = std.mem.bytesAsSlice([4]u8, raw),
    });
    const blocks = try arena.alloc(u8, pixels.len);

    var params = switch (preset) {
        0 => bc7e.Params.ultrafast(metric),
        1 => bc7e.Params.veryfast(metric),
        2 => bc7e.Params.fast(metric),
        3 => bc7e.Params.basic(metric),
        4 => bc7e.Params.slow(metric),
        5 => bc7e.Params.veryslow(metric),
        6 => bc7e.Params.slowest(metric),
        else => {
            writeStderr(init.io, "raw-bc7: preset must be 0..6\n");
            std.process.exit(2);
        },
    };
    if (config != null and preset != 6) {
        writeStderr(init.io, "raw-bc7: a config starts from preset 6; drop the preset\n");
        std.process.exit(2);
    }
    if (config) |name| params = bc7e.configParams(name) orelse {
        var message: [512]u8 = undefined;
        var list = std.Io.Writer.fixed(&message);
        list.writeAll("raw-bc7: unknown config; the configs are:\n") catch {};
        for (bc7e.config_names) |known| list.print("  {s}\n", .{known}) catch {};
        writeStderr(init.io, list.buffered());
        std.process.exit(2);
    };

    // The same cap as `compressBlocksThreaded`: a CPU count it cannot read is
    // one CPU, then four times that, then the block count. The result line
    // names the count it was asked for, so a smaller run must not be a time.
    const cpu_count = std.Thread.getCpuCount() catch 1;
    const nblocks = blocks.len / 16;
    const ceiling = @max(cpu_count, 1) * 4;
    if (threads != 0) {
        const resolved = @max(@min(threads, @min(ceiling, nblocks)), 1);
        if (resolved != threads) {
            var message: [160]u8 = undefined;
            const line = std.fmt.bufPrint(&message, "raw-bc7: {d} threads runs as {d} workers here; this time decides nothing\n", .{ threads, resolved }) catch "raw-bc7: thread count was capped; this time decides nothing\n";
            writeStderr(init.io, line);
            std.process.exit(1);
        }
    }

    const start = std.Io.Clock.awake.now(init.io);
    try bc7e.compressBlocksThreaded(arena, blocks, pixels, &params, threads);
    const end = std.Io.Clock.awake.now(init.io);
    // A failed clock_gettime is returned as timestamp 0. Printing that as
    // 0 ms, or as the time since boot when only one read failed, would be
    // taken as the encode time.
    if (start.nanoseconds == 0 or end.nanoseconds == 0 or end.nanoseconds < start.nanoseconds) {
        writeStderr(init.io, "raw-bc7: monotonic clock read failed; this time decides nothing\n");
        std.process.exit(1);
    }
    const elapsed_ms: i64 = start.durationTo(end).toMilliseconds();
    // Same cap `bc7e.compressBlocksThreaded` just applied. The request is
    // what the caller typed; the line has to name the run that was timed.
    const requested = if (threads == 0) cpu_count else threads;
    const used = @max(@min(requested, @min(ceiling, nblocks)), 1);

    var file = std.Io.Dir.cwd().createFile(init.io, out_path, .{ .read = @import("builtin").os.tag == .windows, .truncate = false }) catch |err| {
        const line = std.fmt.allocPrint(arena, "raw-bc7: cannot write {s}: {s}\n", .{ out_path, @errorName(err) }) catch "raw-bc7: cannot write output\n";
        writeStderr(init.io, line);
        std.process.exit(1);
    };
    defer file.close(init.io);
    // Empty a regular file only once the handle is open. A write that stops
    // after some bytes are already on disk would otherwise leave a prefix the
    // next reader treats as the finished block list. A pipe has no length.
    const regular = fileIsRegular(init.io, file, out_path);
    if (regular) setLengthOrExit(init.io, arena, file, out_path, 0);
    var buf: [4096]u8 = undefined;
    var writer = file.writer(init.io, &buf);
    // A full disk fails here, after createFile has already succeeded. Leaving
    // that to main prints Zig's error line and does not name the path.
    writer.interface.writeAll(blocks) catch |err| {
        if (regular) undoShortWrite(init.io, file, out_path);
        const line = std.fmt.allocPrint(arena, "raw-bc7: cannot write {s}: {s}\n", .{ out_path, @errorName(err) }) catch "raw-bc7: cannot write output\n";
        writeStderr(init.io, line);
        std.process.exit(1);
    };
    writer.interface.flush() catch |err| {
        if (regular) undoShortWrite(init.io, file, out_path);
        const line = std.fmt.allocPrint(arena, "raw-bc7: cannot write {s}: {s}\n", .{ out_path, @errorName(err) }) catch "raw-bc7: cannot write output\n";
        writeStderr(init.io, line);
        std.process.exit(1);
    };

    var out: [128]u8 = undefined;
    const line = try std.fmt.bufPrint(&out, "blocks={d} threads={d} ms={d:.3}\n", .{
        blocks.len / 16,
        used,
        @as(f64, @floatFromInt(elapsed_ms)),
    });
    writeStderr(init.io, line);
}

/// Whether `file` is a regular file. A failed stat is fatal: skipping the
/// truncation would leave a previous run's tail after the new bytes.
fn fileIsRegular(io: std.Io, file: std.Io.File, path: []const u8) bool {
    const stat = file.stat(io) catch |err| {
        var buffer: [512]u8 = undefined;
        const line = std.fmt.bufPrint(&buffer, "raw-bc7: cannot write {s}: {s}\n", .{ path, @errorName(err) }) catch "raw-bc7: cannot write output\n";
        writeStderr(io, line);
        std.process.exit(1);
    };
    return stat.kind == .file;
}

fn setLengthOrExit(io: std.Io, arena: std.mem.Allocator, file: std.Io.File, path: []const u8, length: u64) void {
    file.setLength(io, length) catch |err| {
        const line = std.fmt.allocPrint(arena, "raw-bc7: cannot write {s}: {s}\n", .{ path, @errorName(err) }) catch "raw-bc7: cannot write output\n";
        writeStderr(io, line);
        std.process.exit(1);
    };
}

/// Drop a partial write. The file was emptied before the write, so zero is
/// the only length that does not look like a finished block list.
fn undoShortWrite(io: std.Io, file: std.Io.File, path: []const u8) void {
    file.setLength(io, 0) catch |err| {
        var buffer: [512]u8 = undefined;
        const line = std.fmt.bufPrint(&buffer, "raw-bc7: {s} may be short: cannot restore its length: {s}\n", .{ path, @errorName(err) }) catch "raw-bc7: output may be short: cannot restore its length\n";
        writeStderr(io, line);
    };
}

/// A closed stderr must not replace the exit that follows this line. The
/// message is the diagnosis; the code is what a caller branches on.
fn writeStderr(io: std.Io, text: []const u8) void {
    var buffer: [512]u8 = undefined;
    var file: std.Io.File.Writer = .initStreaming(.stderr(), io, &buffer);
    file.interface.writeAll(text) catch {};
    file.interface.flush() catch {};
}
