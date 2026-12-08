//! Measure the quality of a block file against its source image.
//!
//!   zig build psnr -- [--format bc7|bc1|bc3|bc4|bc5] in.rgba W H blocks.bin
//!                    [--channel r|g|b|a|rg|rgb|rgba] [--level N]
//!                    [--bc1-approx ideal|ideal_round4|nvidia|amd]
//!
//! `blocks.bin` may be a raw block payload (level 0 only), a DX10 DDS the tool
//! wrote, a legacy fourCC DDS for BC1-BC5 (what upstream's command-line tool
//! writes), or a KTX2 the tool wrote. `--level N` measures that mip level
//! instead of the top one; W and H are then that level's dimensions, and the
//! container must carry a level of them at that index. A container is
//! recognised by its magic, and its format is checked against the arguments.
//! An invalid BC7 block is named and exits 2 instead of being skipped, so a
//! measurement never covers only part of the file.
//!
//! Prints RGB and RGBA PSNR in dB and the largest per-channel error. With
//! `--channel`, only the named channels are compared and one `psnr=` line is
//! printed instead; BC4 carries `r` and BC5 `rg`, which are also each format's
//! default when the option is omitted, and a mask naming a channel the format
//! does not store is refused rather than scored against decoded zeros. Only
//! the real W x H texels are compared; padding is ignored. The default format
//! is BC7.
//!
//! The comparison is between decoded 8-bit codes and the source bytes, with no
//! transfer function: an sRGB source is scored in its stored encoding, the same
//! values the encoder read. A container's sRGB or BC1_RGBA variant therefore
//! measures the same way as the linear one.
//!
//! `--help` and `-h` print the usage on stdout and exit 0. A bad argument
//! prints the usage on stderr and exits 2; an unreadable input names the path
//! and exits 1. A file whose length does not match the size it was given
//! exits 2 with the path, the length it has and the length it needs, because a
//! mistyped W or H is the usual cause and "does not match" alone leaves the
//! reader guessing which of the two files was wrong.

const std = @import("std");
const bc7enc = @import("bc7enc");

const Format = enum { bc1, bc3, bc4, bc5, bc7 };

/// A legacy (pre-DX10) DDS header names the format only by fourCC. The writer
/// never emits one, but upstream's command-line tool writes BC1-BC5 this way,
/// and a measurement tool should be able to score those files.
fn legacyFormat(file: []const u8) ?Format {
    if (file.len < 128) return null;
    if (std.mem.readInt(u32, file[4..8], .little) != 124) return null;
    if (std.mem.readInt(u32, file[76..80], .little) != 32) return null;
    const fourcc = file[84..88];
    if (std.mem.eql(u8, fourcc, "DXT1")) return .bc1;
    if (std.mem.eql(u8, fourcc, "DXT5")) return .bc3;
    if (std.mem.eql(u8, fourcc, "ATI1") or std.mem.eql(u8, fourcc, "BC4U")) return .bc4;
    if (std.mem.eql(u8, fourcc, "ATI2") or std.mem.eql(u8, fourcc, "BC5U")) return .bc5;
    return null;
}

/// Bytes in one block of this measurement format.
fn payloadBlockBytes(format: Format) usize {
    return switch (format) {
        .bc1, .bc4 => 8,
        .bc3, .bc5, .bc7 => 16,
    };
}

/// One level's payload size: its block count times `payloadBlockBytes`.
fn levelBytes(format: Format, w: usize, h: usize) usize {
    return ((w + 3) / 4) * ((h + 3) / 4) * payloadBlockBytes(format);
}

/// The level's dimensions after `level` halvings, never below 1.
fn levelDimensions(width: usize, height: usize, level: usize) [2]usize {
    var w = width;
    var h = height;
    var i: usize = 0;
    while (i < level and (w > 1 or h > 1)) : (i += 1) {
        w = @max(1, w / 2);
        h = @max(1, h / 2);
    }
    return .{ w, h };
}

/// The level's payload in `file`: a raw block payload (level 0 only), a DX10
/// or legacy DDS, or a KTX2. `w` and `h` are the requested level's dimensions;
/// the container's own dimensions at that level must agree with them, so
/// measuring the wrong file or level fails instead of scoring noise.
fn payloadAtLevel(file: []const u8, format: Format, w: usize, h: usize, level: usize) ![]const u8 {
    const expected = levelBytes(format, w, h);

    if (file.len >= 4 and std.mem.eql(u8, file[0..4], "DDS ")) {
        // DX10 spells the format out; everything else is a fourCC header, and
        // BC2 (DXT3) or a signed BC4/BC5 has no decoder here.
        if (file.len >= 88 and std.mem.eql(u8, file[84..88], "DX10")) {
            const header = try bc7enc.dds.parseHeader(file);
            if (!ddsFormatMatches(format, header.dxgi_format)) return error.FormatMismatch;
            if (level >= header.mip_count) return error.LevelOutOfRange;
            var offset = header.data_offset;
            var dims: [2]usize = .{ header.width, header.height };
            var i: usize = 0;
            while (i < level) : (i += 1) {
                offset += levelBytes(format, dims[0], dims[1]);
                dims = levelDimensions(header.width, header.height, i + 1);
            }
            if (dims[0] != w or dims[1] != h) return error.DimensionMismatch;
            if (offset + expected > file.len) return error.Truncated;
            return file[offset..][0..expected];
        }
        const legacy = legacyFormat(file) orelse return error.Unsupported;
        if (legacy != format) return error.FormatMismatch;
        const height = std.mem.readInt(u32, file[12..16], .little);
        const width = std.mem.readInt(u32, file[16..20], .little);
        if (width == 0 or height == 0) return error.BadDimensions;
        // The legacy header has no field-size check at all; bound the walk.
        // A count past the chain the dimensions can halve to is the same lie
        // the DX10 parser refuses: the walk would otherwise treat bytes after
        // the last real level as another 1x1 mip.
        if (@as(usize, width) > bc7enc.dds.max_dimension or @as(usize, height) > bc7enc.dds.max_dimension) return error.Unsupported;
        const mip_count = @max(@as(usize, 1), @as(usize, std.mem.readInt(u32, file[28..32], .little)));
        if (level >= mip_count) return error.LevelOutOfRange;
        // DX10 refuses a count the base dimensions cannot halve to. A legacy
        // header has no such check; an index past that chain still has 1×1
        // dimensions, so a file with padding would be scored as that level.
        if (level >= bc7enc.dds.levelsFromDimensions(width, height)) return error.LevelOutOfRange;
        var offset: usize = 128;
        var dims: [2]usize = .{ width, height };
        var i: usize = 0;
        while (i < level) : (i += 1) {
            offset += levelBytes(format, dims[0], dims[1]);
            dims = levelDimensions(@as(usize, width), @as(usize, height), i + 1);
        }
        if (dims[0] != w or dims[1] != h) return error.DimensionMismatch;
        if (offset + expected > file.len) return error.Truncated;
        return file[offset..][0..expected];
    }

    if (file.len >= bc7enc.ktx2.identifier_bytes.len and
        std.mem.eql(u8, file[0..bc7enc.ktx2.identifier_bytes.len], bc7enc.ktx2.identifier_bytes))
    {
        const header = try bc7enc.ktx2.parseHeader(file);
        if (!ktxFormatMatches(format, header.vk_format)) return error.FormatMismatch;
        if (level >= header.level_count) return error.LevelOutOfRange;
        const dims = levelDimensions(header.width, header.height, level);
        if (dims[0] != w or dims[1] != h) return error.DimensionMismatch;
        // The index entry for the level holds its offset and length.
        const entry = bc7enc.ktx2.header_size + level * bc7enc.ktx2.level_index_size;
        if (entry + bc7enc.ktx2.level_index_size > file.len) return error.Truncated;
        const offset: usize = @intCast(std.mem.readInt(u64, file[entry..][0..8], .little));
        const length: usize = @intCast(std.mem.readInt(u64, file[entry + 8 ..][0..8], .little));
        const uncompressed_length = std.mem.readInt(u64, file[entry + 16 ..][0..8], .little);
        if (length != expected or uncompressed_length != length) return error.LengthMismatch;
        // Compare without adding: a crafted header can put both near 2^64,
        // and `offset + length` would trap instead of being refused.
        if (offset > file.len or length > file.len - offset) return error.Truncated;
        // The payload starts after the metadata, on a boundary aligned to
        // the format's block size (8 or 16 bytes for the formats read here).
        if (offset < header.base_data or offset % payloadBlockBytes(format) != 0) return error.BadOffset;
        return file[offset..][0..length];
    }

    if (level != 0) return error.LevelOutOfRange;
    return file;
}

/// The level-0 payload, for callers that measure the top level.
fn levelPayload(file: []const u8, format: Format, w: usize, h: usize) ![]const u8 {
    return payloadAtLevel(file, format, w, h, 0);
}

/// The DXGI identifiers a requested format may carry. Every block family except
/// BC4/BC5 has an sRGB variant the tool writes with `--srgb`, and BC1_RGBA is
/// stored under the same DXGI identifiers as BC1.
fn ddsFormatMatches(format: Format, actual: u32) bool {
    return switch (format) {
        .bc1 => actual == 71 or actual == 72, // BC1_UNORM(_SRGB)
        .bc3 => actual == 77 or actual == 78, // BC3_UNORM(_SRGB)
        .bc4 => actual == 80, // BC4_UNORM
        .bc5 => actual == 83, // BC5_UNORM
        .bc7 => actual == 98 or actual == 99, // BC7_UNORM(_SRGB)
    };
}

/// The Vulkan identifiers a requested format may carry. KTX2 distinguishes
/// BC1_RGB from BC1_RGBA, and like DDS has sRGB variants except for BC4/BC5.
/// Both BC1 forms decode with the same BC1 block decoder.
fn ktxFormatMatches(format: Format, actual: u32) bool {
    return switch (format) {
        .bc1 => actual >= 131 and actual <= 134, // BC1_RGB/RGBA_UNORM(_SRGB)
        .bc3 => actual == 137 or actual == 138, // BC3_UNORM(_SRGB)
        .bc4 => actual == 139, // BC4_UNORM
        .bc5 => actual == 141, // BC5_UNORM
        .bc7 => actual == 145 or actual == 146, // BC7_UNORM(_SRGB)
    };
}

/// The channels a format's decode actually carries. BC4 stores one and BC5
/// two; the others carry all four.
fn carriedChannels(format: Format) [4]bool {
    return switch (format) {
        .bc4 => .{ true, false, false, false },
        .bc5 => .{ true, true, false, false },
        .bc1, .bc3, .bc7 => .{ true, true, true, true },
    };
}

/// Whether a requested channel mask is meaningful for the format. Scoring a
/// channel the format does not store would compare decoded zeros with the
/// source and print a plausible but meaningless number.
fn formatCarries(format: Format, mask: [4]bool) bool {
    const carried = carriedChannels(format);
    for (mask, carried) |want, has| {
        if (want and !has) return false;
    }
    return true;
}

fn formatName(format: Format) []const u8 {
    return switch (format) {
        .bc1 => "BC1",
        .bc3 => "BC3",
        .bc4 => "BC4",
        .bc5 => "BC5",
        .bc7 => "BC7",
    };
}

fn carriedName(format: Format) []const u8 {
    return switch (format) {
        .bc4 => "r",
        .bc5 => "rg",
        .bc1, .bc3, .bc7 => "rgba",
    };
}

fn channelMask(name: []const u8) ?[4]bool {
    const names = [_]struct { name: []const u8, mask: [4]bool }{
        .{ .name = "r", .mask = .{ true, false, false, false } },
        .{ .name = "g", .mask = .{ false, true, false, false } },
        .{ .name = "b", .mask = .{ false, false, true, false } },
        .{ .name = "a", .mask = .{ false, false, false, true } },
        .{ .name = "rg", .mask = .{ true, true, false, false } },
        .{ .name = "rgb", .mask = .{ true, true, true, false } },
        .{ .name = "rgba", .mask = .{ true, true, true, true } },
    };
    for (names) |candidate| {
        if (std.mem.eql(u8, name, candidate.name)) return candidate.mask;
    }
    return null;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    // A failure here must not fall out of main: Zig would print a stack trace
    // and exit 1, which is its own code, not this tool's.
    const args = init.minimal.args.toSlice(arena) catch |err|
        fail(init.io, "{s}", .{@errorName(err)}, 1);

    var format: Format = .bc7;
    var bc1_approx: bc7enc.decode.Bc1Variant = .ideal;
    var channel_name: ?[]const u8 = null;
    var selected: ?[4]bool = null;
    var level: usize = 0;
    var positional: [4][]const u8 = undefined;
    var count: usize = 0;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--format")) {
            i += 1;
            if (i >= args.len) return badUsage(init.io);
            format = std.meta.stringToEnum(Format, args[i]) orelse return badUsage(init.io);
        } else if (std.mem.eql(u8, args[i], "--bc1-approx")) {
            i += 1;
            if (i >= args.len) return badUsage(init.io);
            bc1_approx = std.meta.stringToEnum(bc7enc.decode.Bc1Variant, args[i]) orelse return badUsage(init.io);
        } else if (std.mem.eql(u8, args[i], "--channel")) {
            i += 1;
            if (i >= args.len) return badUsage(init.io);
            selected = channelMask(args[i]) orelse return badUsage(init.io);
            channel_name = args[i];
        } else if (std.mem.eql(u8, args[i], "--level")) {
            i += 1;
            if (i >= args.len) return badUsage(init.io);
            level = std.fmt.parseInt(usize, args[i], 10) catch
                fail(init.io, "--level must be a number", .{}, 2);
            if (level > 30) fail(init.io, "--level must be 0..30", .{}, 2);
        } else if (std.mem.eql(u8, args[i], "--help") or std.mem.eql(u8, args[i], "-h")) {
            // A request for help is not a missing file. Checked here so a
            // value such as a width is never parsed as the flag.
            help(init.io);
        } else {
            if (count >= positional.len) return badUsage(init.io);
            positional[count] = args[i];
            count += 1;
        }
    }
    if (count != positional.len) return badUsage(init.io);
    // A format that carries fewer than four channels defaults to the ones it
    // has, so the plain invocation cannot score decoded zeros as if they were
    // stored data.
    if (selected == null and (format == .bc4 or format == .bc5)) {
        selected = carriedChannels(format);
        channel_name = carriedName(format);
    }
    if (selected) |mask| {
        if (!formatCarries(format, mask)) {
            fail(init.io, "{s} carries only {s}", .{ formatName(format), carriedName(format) }, 2);
        }
    }

    const w = std.fmt.parseInt(usize, positional[1], 10) catch
        fail(init.io, "W must be a positive number", .{}, 2);
    const h = std.fmt.parseInt(usize, positional[2], 10) catch
        fail(init.io, "H must be a positive number", .{}, 2);
    // W*H*4 has to fit before it is compared with a file length.
    if (w == 0 or h == 0 or w > (1 << 16) or h > (1 << 16)) {
        fail(init.io, "W and H must be 1..65536", .{}, 2);
    }
    const raw = std.Io.Dir.cwd().readFileAlloc(init.io, positional[0], arena, .limited(1 << 30)) catch |err|
        fail(init.io, "cannot read {s}: {s}", .{ positional[0], @errorName(err) }, 1);
    const file = std.Io.Dir.cwd().readFileAlloc(init.io, positional[3], arena, .limited(1 << 30)) catch |err|
        fail(init.io, "cannot read {s}: {s}", .{ positional[3], @errorName(err) }, 1);
    if (raw.len != w * h * 4) {
        // Two files are on the command line, so the message says which one and
        // by how much: a mistyped W or H is the usual cause.
        // Printing the reason must not replace exit 2. A closed stderr makes
        // the write fail, and returning that error from main exits 1.
        const message = std.fmt.allocPrint(
            arena,
            "psnr: {s}: {d} bytes, but {d}x{d} RGBA8 is {d}\n",
            .{ positional[0], raw.len, w, h, w * h * 4 },
        ) catch "psnr: source length does not match W*H*4\n";
        stderr(init.io, message) catch {};
        std.process.exit(2);
    }

    const blocks_x = (w + 3) / 4;
    const blocks_y = (h + 3) / 4;
    const block_bytes = payloadBlockBytes(format);
    const blocks = payloadAtLevel(file, format, w, h, level) catch |err| {
        const message = std.fmt.allocPrint(arena, "psnr: {s}: {s}\n", .{ positional[3], @errorName(err) }) catch "psnr: cannot use the block file\n";
        stderr(init.io, message) catch {};
        std.process.exit(2);
    };
    if (blocks.len != blocks_x * blocks_y * block_bytes) {
        const message = std.fmt.allocPrint(
            arena,
            "psnr: {s}: {d} block bytes, but {d}x{d} in {s} is {d}\n",
            .{ positional[3], blocks.len, w, h, formatName(format), blocks_x * blocks_y * block_bytes },
        ) catch "psnr: block file length does not match W and H\n";
        stderr(init.io, message) catch {};
        std.process.exit(2);
    }

    var se_rgb: u64 = 0;
    var se_a: u64 = 0;
    var rgb_count: u64 = 0;
    var a_count: u64 = 0;
    var max_err: u32 = 0;
    var se_selected: u64 = 0;
    var selected_count: u64 = 0;

    var by: usize = 0;
    while (by < blocks_y) : (by += 1) {
        var bx: usize = 0;
        while (bx < blocks_x) : (bx += 1) {
            const offset = (by * blocks_x + bx) * block_bytes;
            var pixels: [16][4]u8 = undefined;
            switch (format) {
                .bc7 => bc7enc.decode.decodeBlock(blocks[offset..][0..16], &pixels) catch {
                    const message = std.fmt.allocPrint(arena, "psnr: {s}: invalid BC7 block {d}\n", .{ positional[3], by * blocks_x + bx }) catch "psnr: invalid BC7 block\n";
                    stderr(init.io, message) catch {};
                    std.process.exit(2);
                },
                .bc1 => _ = bc7enc.decode.decodeBc1(blocks[offset..][0..8], &pixels, bc1_approx),
                .bc3 => _ = bc7enc.decode.decodeBc3(blocks[offset..][0..16], &pixels, bc1_approx),
                .bc4 => bc7enc.decode.decodeBc4(blocks[offset..][0..8], &pixels),
                .bc5 => bc7enc.decode.decodeBc5(blocks[offset..][0..16], &pixels),
            }

            var y: usize = 0;
            while (y < 4) : (y += 1) {
                var x: usize = 0;
                while (x < 4) : (x += 1) {
                    const px = bx * 4 + x;
                    const py = by * 4 + y;
                    if (px >= w or py >= h) continue;
                    const src = raw[(py * w + px) * 4 ..][0..4];
                    const dec = pixels[y * 4 + x];
                    if (selected) |mask| {
                        for (0..4) |c| {
                            if (!mask[c]) continue;
                            const d = @abs(@as(i32, src[c]) - @as(i32, dec[c]));
                            se_selected += @intCast(d * d);
                            selected_count += 1;
                            max_err = @max(max_err, @as(u32, @intCast(d)));
                        }
                    } else {
                        for (0..3) |c| {
                            const d = @abs(@as(i32, src[c]) - @as(i32, dec[c]));
                            se_rgb += @intCast(d * d);
                            rgb_count += 1;
                            max_err = @max(max_err, @as(u32, @intCast(d)));
                        }
                        const d = @abs(@as(i32, src[3]) - @as(i32, dec[3]));
                        se_a += @intCast(d * d);
                        a_count += 1;
                        max_err = @max(max_err, @as(u32, @intCast(d)));
                    }
                }
            }
        }
    }

    var out: [256]u8 = undefined;
    if (selected) |_| {
        const mse_selected = @as(f64, @floatFromInt(se_selected)) / @as(f64, @floatFromInt(selected_count));
        const line = try std.fmt.bufPrint(&out, "psnr={d:.3} dB channels={s} max={d}\n", .{
            psnr(mse_selected),
            channel_name.?,
            max_err,
        });
        stdout(init.io, line) catch |err| fail(init.io, "{s}", .{@errorName(err)}, 1);
        return;
    }

    const mse_rgb = @as(f64, @floatFromInt(se_rgb)) / @as(f64, @floatFromInt(rgb_count));
    const mse_a = @as(f64, @floatFromInt(se_a)) / @as(f64, @floatFromInt(a_count));
    const mse_rgba = @as(f64, @floatFromInt(se_rgb + se_a)) / @as(f64, @floatFromInt(rgb_count + a_count));
    const line = try std.fmt.bufPrint(&out, "rgb={d:.3} dB alpha={d:.3} dB rgba={d:.3} dB max={d}\n", .{
        psnr(mse_rgb),
        psnr(mse_a),
        psnr(mse_rgba),
        max_err,
    });
    stdout(init.io, line) catch |err| fail(init.io, "{s}", .{@errorName(err)}, 1);
}

fn fail(io: std.Io, comptime message: []const u8, args: anytype, code: u8) noreturn {
    var buffer: [512]u8 = undefined;
    var file: std.Io.File.Writer = .initStreaming(.stderr(), io, &buffer);
    file.interface.print("psnr: " ++ message ++ "\n", args) catch {};
    file.interface.flush() catch {};
    std.process.exit(code);
}

const usage_text =
    \\usage: psnr [options] in.rgba W H blocks.bin
    \\  --format bc7|bc1|bc3|bc4|bc5
    \\                         block format (default: bc7)
    \\  --bc1-approx ideal|ideal_round4|nvidia|amd
    \\                         BC1 and BC3 decode (default: ideal)
    \\  --channel r|g|b|a|rg|rgb|rgba
    \\                         channels compared; bc4 defaults to r, bc5 to rg
    \\  --level N              mip to measure; W and H are that level's size
    \\  --help                 print this text and stop
    \\
;

fn help(io: std.Io) noreturn {
    stdout(io, usage_text) catch |err| fail(io, "{s}", .{@errorName(err)}, 1);
    std.process.exit(0);
}

fn badUsage(io: std.Io) noreturn {
    stderr(io, usage_text) catch {};
    std.process.exit(2);
}

test "psnr usage ends with a newline" {
    try testing.expect(std.mem.endsWith(u8, usage_text, "\n"));
    var line_start: usize = 0;
    for (usage_text, 0..) |byte, i| {
        if (byte != '\n') continue;
        try testing.expect(i - line_start <= 80);
        line_start = i + 1;
    }
}

fn psnr(mse: f64) f64 {
    // A perfect match is 99 dB. The same ceiling applies to a positive MSE:
    // one code of error across 512×512 RGB is about 107 dB, which would
    // otherwise rank a worse picture above an exact one.
    if (mse == 0) return 99.0;
    return @min(10.0 * @log10((255.0 * 255.0) / mse), 99.0);
}

test "a single-code error cannot outrank a perfect match" {
    // 512×512 RGB, one channel of one texel off by 1. Uncapped this is ~107 dB.
    const mse = 1.0 / @as(f64, 512 * 512 * 3);
    const uncapped = 10.0 * @log10((255.0 * 255.0) / mse);
    try testing.expect(uncapped > 99.0);
    try testing.expectEqual(@as(f64, 99.0), psnr(0));
    try testing.expectEqual(@as(f64, 99.0), psnr(mse));
    // A full-scale error is 0 dB. Returning the ceiling for every MSE would
    // still satisfy the two checks above, and would rank that picture with a
    // perfect one.
    try testing.expectEqual(@as(f64, 0.0), psnr(255.0 * 255.0));
    // Just under the ceiling the formula is returned, not raised to 99.
    const mse_90 = (255.0 * 255.0) / 1.0e9;
    const at_90 = psnr(mse_90);
    try testing.expectApproxEqAbs(90.0, at_90, 1e-6);
    try testing.expect(at_90 < psnr(0));
}

fn stdout(io: std.Io, text: []const u8) !void {
    var buffer: [256]u8 = undefined;
    var file: std.Io.File.Writer = .initStreaming(.stdout(), io, &buffer);
    try file.interface.writeAll(text);
    try file.interface.flush();
}

fn stderr(io: std.Io, text: []const u8) !void {
    var buffer: [256]u8 = undefined;
    var file: std.Io.File.Writer = .initStreaming(.stderr(), io, &buffer);
    try file.interface.writeAll(text);
    try file.interface.flush();
}

test "sRGB and BC1_RGBA container variants are read" {
    var bc7_block: [64]u8 = @splat(0x33);
    const bc7_levels = [_]bc7enc.dds.Level{.{ .width = 8, .height = 8, .blocks = &bc7_block }};
    var dds_out = std.Io.Writer.Allocating.init(testing.allocator);
    defer dds_out.deinit();
    try bc7enc.dds.write(&dds_out.writer, .bc7, 8, 8, true, &bc7_levels);
    try testing.expectEqualSlices(u8, &bc7_block, try levelPayload(dds_out.written(), .bc7, 8, 8));

    var bc1_block: [32]u8 = @splat(0x55);
    const bc1_levels = [_]bc7enc.ktx2.Level{.{ .width = 8, .height = 8, .blocks = &bc1_block }};
    var ktx_bc1 = std.Io.Writer.Allocating.init(testing.allocator);
    defer ktx_bc1.deinit();
    try bc7enc.ktx2.write(&ktx_bc1.writer, .bc1_rgba, 8, 8, true, &bc1_levels);
    try testing.expectEqualSlices(u8, &bc1_block, try levelPayload(ktx_bc1.written(), .bc1, 8, 8));

    // A different block family is still refused.
    try testing.expectError(error.FormatMismatch, levelPayload(ktx_bc1.written(), .bc3, 8, 8));
    try testing.expectError(error.FormatMismatch, levelPayload(dds_out.written(), .bc1, 8, 8));
}

test "a channel mask must fit the format's stored channels" {
    try testing.expect(formatCarries(.bc4, .{ true, false, false, false }));
    try testing.expect(!formatCarries(.bc4, .{ true, true, false, false }));
    try testing.expect(formatCarries(.bc5, .{ true, true, false, false }));
    try testing.expect(!formatCarries(.bc5, .{ true, true, true, false }));
    try testing.expect(formatCarries(.bc1, .{ false, false, false, true }));
    try testing.expect(formatCarries(.bc3, .{ true, true, true, true }));
    try testing.expect(formatCarries(.bc7, .{ true, true, true, true }));
    try testing.expect(!formatCarries(.bc4, .{ false, false, false, true }));
}

test "a legacy fourCC DDS is read for the formats it names" {
    var block: [64]u8 = @splat(0x77);
    const cases = [_]struct { fourcc: *const [4]u8, format: Format, payload: usize }{
        .{ .fourcc = "DXT1", .format = .bc1, .payload = 32 },
        .{ .fourcc = "DXT5", .format = .bc3, .payload = 64 },
        .{ .fourcc = "ATI1", .format = .bc4, .payload = 32 },
        .{ .fourcc = "ATI2", .format = .bc5, .payload = 64 },
    };
    for (cases) |case| {
        var file: [128 + 64]u8 = @splat(0);
        @memcpy(file[0..4], "DDS ");
        std.mem.writeInt(u32, file[4..8], 124, .little);
        std.mem.writeInt(u32, file[12..16], 8, .little); // height
        std.mem.writeInt(u32, file[16..20], 8, .little); // width
        std.mem.writeInt(u32, file[76..80], 32, .little); // pixel-format size
        @memcpy(file[84..88], case.fourcc);
        @memcpy(file[128..], &block);

        const payload = try levelPayload(file[0 .. 128 + case.payload], case.format, 8, 8);
        try testing.expectEqualSlices(u8, block[0..case.payload], payload);
        // A different block family is still refused.
        const wrong: Format = if (case.format == .bc1) .bc3 else .bc1;
        try testing.expectError(error.FormatMismatch, levelPayload(file[0 .. 128 + case.payload], wrong, 8, 8));
    }

    // BC2 has no decoder here, and a short payload is refused.
    var dxt3: [128 + 64]u8 = @splat(0);
    @memcpy(dxt3[0..4], "DDS ");
    std.mem.writeInt(u32, dxt3[4..8], 124, .little);
    std.mem.writeInt(u32, dxt3[76..80], 32, .little);
    @memcpy(dxt3[84..88], "DXT3");
    try testing.expectError(error.Unsupported, levelPayload(&dxt3, .bc3, 8, 8));

    var short_dxt1: [128 + 16]u8 = @splat(0);
    @memcpy(short_dxt1[0..4], "DDS ");
    std.mem.writeInt(u32, short_dxt1[4..8], 124, .little);
    std.mem.writeInt(u32, short_dxt1[12..16], 8, .little);
    std.mem.writeInt(u32, short_dxt1[16..20], 8, .little);
    std.mem.writeInt(u32, short_dxt1[76..80], 32, .little);
    @memcpy(short_dxt1[84..88], "DXT1");
    try testing.expectError(error.Truncated, levelPayload(&short_dxt1, .bc1, 8, 8));
}

test "a mip level is read from a DDS and a KTX2 chain" {
    var l0: [64]u8 = @splat(0x10);
    var l1: [16]u8 = @splat(0x20);
    var l2: [16]u8 = @splat(0x30);
    var l3: [16]u8 = @splat(0x40);
    const levels = [_]bc7enc.dds.Level{
        .{ .width = 8, .height = 8, .blocks = &l0 },
        .{ .width = 4, .height = 4, .blocks = &l1 },
        .{ .width = 2, .height = 2, .blocks = &l2 },
        .{ .width = 1, .height = 1, .blocks = &l3 },
    };

    var dds_out = std.Io.Writer.Allocating.init(testing.allocator);
    defer dds_out.deinit();
    try bc7enc.dds.write(&dds_out.writer, .bc7, 8, 8, false, &levels);
    try testing.expectEqualSlices(u8, &l0, try payloadAtLevel(dds_out.written(), .bc7, 8, 8, 0));
    try testing.expectEqualSlices(u8, &l1, try payloadAtLevel(dds_out.written(), .bc7, 4, 4, 1));
    try testing.expectEqualSlices(u8, &l2, try payloadAtLevel(dds_out.written(), .bc7, 2, 2, 2));
    try testing.expectEqualSlices(u8, &l3, try payloadAtLevel(dds_out.written(), .bc7, 1, 1, 3));
    try testing.expectError(error.LevelOutOfRange, payloadAtLevel(dds_out.written(), .bc7, 1, 1, 4));
    try testing.expectError(error.DimensionMismatch, payloadAtLevel(dds_out.written(), .bc7, 4, 4, 2));

    var ktx_out = std.Io.Writer.Allocating.init(testing.allocator);
    defer ktx_out.deinit();
    try bc7enc.ktx2.write(&ktx_out.writer, .bc7, 8, 8, false, &levels);
    try testing.expectEqualSlices(u8, &l1, try payloadAtLevel(ktx_out.written(), .bc7, 4, 4, 1));
    try testing.expectEqualSlices(u8, &l3, try payloadAtLevel(ktx_out.written(), .bc7, 1, 1, 3));
    try testing.expectError(error.LevelOutOfRange, payloadAtLevel(ktx_out.written(), .bc7, 1, 1, 4));

    // A raw payload has no levels above zero.
    try testing.expectError(error.LevelOutOfRange, payloadAtLevel(&l0, .bc7, 8, 8, 1));
}

test "a legacy fourCC DDS mip level is read" {
    var file: [128 + 40]u8 = @splat(0);
    @memcpy(file[0..4], "DDS ");
    std.mem.writeInt(u32, file[4..8], 124, .little);
    std.mem.writeInt(u32, file[12..16], 8, .little); // height
    std.mem.writeInt(u32, file[16..20], 8, .little); // width
    std.mem.writeInt(u32, file[28..32], 2, .little); // mip count
    std.mem.writeInt(u32, file[76..80], 32, .little);
    @memcpy(file[84..88], "DXT1");
    const level0: [32]u8 = @splat(0x55);
    const level1: [8]u8 = @splat(0x66);
    @memcpy(file[128..160], &level0);
    @memcpy(file[160..168], &level1);

    try testing.expectEqualSlices(u8, &level0, try payloadAtLevel(&file, .bc1, 8, 8, 0));
    try testing.expectEqualSlices(u8, &level1, try payloadAtLevel(&file, .bc1, 4, 4, 1));
    try testing.expectError(error.LevelOutOfRange, payloadAtLevel(&file, .bc1, 4, 4, 2));

    // An 8x8 texture has four levels, but this file holds only the first two.
    // A request for the missing 1x1 tail is within the dimensions but truncated.
    std.mem.writeInt(u32, file[28..32], 6, .little);
    try testing.expectError(error.Truncated, payloadAtLevel(&file, .bc1, 1, 1, 3));

    // Halving a zero axis must not make the file look like a real mip chain.
    std.mem.writeInt(u32, file[16..20], 0, .little);
    try testing.expectError(error.BadDimensions, payloadAtLevel(&file, .bc1, 1, 4, 1));
    std.mem.writeInt(u32, file[16..20], 8, .little);
    std.mem.writeInt(u32, file[12..16], 0, .little);
    try testing.expectError(error.BadDimensions, payloadAtLevel(&file, .bc1, 4, 1, 1));
}

test "a legacy DDS does not score padding as a level past the chain" {
    // 8×8 BC1 packs as 32 + 8 + 8 + 8. Sixteen extra bytes sit where a fifth
    // 1×1 level would, and the header claims ten mips. Level 3 is the real
    // tail; level 4 must not be read from the padding.
    var file: [128 + 56 + 16]u8 = @splat(0);
    @memcpy(file[0..4], "DDS ");
    std.mem.writeInt(u32, file[4..8], 124, .little);
    std.mem.writeInt(u32, file[12..16], 8, .little);
    std.mem.writeInt(u32, file[16..20], 8, .little);
    std.mem.writeInt(u32, file[28..32], 10, .little);
    std.mem.writeInt(u32, file[76..80], 32, .little);
    @memcpy(file[84..88], "DXT1");
    const level3: [8]u8 = @splat(0x3C);
    @memset(file[128 + 56 ..], 0xEE);
    @memcpy(file[128 + 48 ..][0..8], &level3);

    try testing.expectEqualSlices(u8, &level3, try payloadAtLevel(&file, .bc1, 1, 1, 3));
    try testing.expectError(error.LevelOutOfRange, payloadAtLevel(&file, .bc1, 1, 1, 4));
}

test "a level walk refuses invalid base dimensions" {
    const allocator = testing.allocator;
    var l0: [64]u8 = @splat(0);
    var l1: [16]u8 = @splat(0);
    const levels = [_]bc7enc.dds.Level{
        .{ .width = 8, .height = 8, .blocks = &l0 },
        .{ .width = 4, .height = 4, .blocks = &l1 },
    };
    var out = std.Io.Writer.Allocating.init(allocator);
    defer out.deinit();
    try bc7enc.dds.write(&out.writer, .bc7, 8, 8, false, &levels);
    const bytes = try allocator.dupe(u8, out.written());
    defer allocator.free(bytes);
    std.mem.writeInt(u32, bytes[16..20], 0xFFFFFFFF, .little); // width
    std.mem.writeInt(u32, bytes[12..16], 0xFFFFFFFF, .little); // height
    try testing.expectError(error.BadDimensions, payloadAtLevel(bytes, .bc7, 4, 4, 1));

    var legacy: [128 + 40]u8 = @splat(0);
    @memcpy(legacy[0..4], "DDS ");
    std.mem.writeInt(u32, legacy[4..8], 124, .little);
    std.mem.writeInt(u32, legacy[12..16], 0xFFFFFFFF, .little);
    std.mem.writeInt(u32, legacy[16..20], 0xFFFFFFFF, .little);
    std.mem.writeInt(u32, legacy[28..32], 2, .little);
    std.mem.writeInt(u32, legacy[76..80], 32, .little);
    @memcpy(legacy[84..88], "DXT1");
    try testing.expectError(error.Unsupported, payloadAtLevel(&legacy, .bc1, 4, 4, 1));

    std.mem.writeInt(u32, legacy[12..16], 8, .little);
    std.mem.writeInt(u32, legacy[16..20], 0, .little);
    try testing.expectError(error.BadDimensions, payloadAtLevel(&legacy, .bc1, 1, 4, 1));
    std.mem.writeInt(u32, legacy[12..16], 0, .little);
    std.mem.writeInt(u32, legacy[16..20], 8, .little);
    try testing.expectError(error.BadDimensions, payloadAtLevel(&legacy, .bc1, 4, 1, 1));
}

test "mutated containers are read or refused, never trap" {
    const allocator = testing.allocator;
    var l0: [64]u8 = @splat(0x11);
    var l1: [16]u8 = @splat(0x22);
    var l2: [16]u8 = @splat(0x33);
    var l3: [16]u8 = @splat(0x44);
    const levels = [_]bc7enc.dds.Level{
        .{ .width = 8, .height = 8, .blocks = &l0 },
        .{ .width = 4, .height = 4, .blocks = &l1 },
        .{ .width = 2, .height = 2, .blocks = &l2 },
        .{ .width = 1, .height = 1, .blocks = &l3 },
    };

    var dds_out = std.Io.Writer.Allocating.init(allocator);
    defer dds_out.deinit();
    try bc7enc.dds.write(&dds_out.writer, .bc7, 8, 8, false, &levels);
    var ktx_out = std.Io.Writer.Allocating.init(allocator);
    defer ktx_out.deinit();
    try bc7enc.ktx2.write(&ktx_out.writer, .bc7, 8, 8, false, &levels);

    const containers = [_][]const u8{ dds_out.written(), ktx_out.written() };
    var seed: u32 = 0x9E3779B9;
    for (containers) |valid| {
        const copy = try allocator.dupe(u8, valid);
        defer allocator.free(copy);
        for (0..256) |_| {
            @memcpy(copy, valid);
            // Four deterministic byte flips; a header field may be any of them.
            for (0..4) |_| {
                seed ^= seed << 13;
                seed ^= seed >> 17;
                seed ^= seed << 5;
                copy[seed % copy.len] ^= @truncate(seed >> 8);
            }
            // A returned slice that is not this file's level — the header, a
            // neighbour level, or a length the grid does not have — still
            // comes back without trapping. `checkPayload` is that claim.
            try checkPayload(copy);
        }
    }
}

const testing = std.testing;

test "a DX10 DDS is read from its level 0 payload" {
    var block: [64]u8 = @splat(0x5A);
    const levels = [_]bc7enc.dds.Level{.{ .width = 8, .height = 8, .blocks = &block }};

    var out = std.Io.Writer.Allocating.init(testing.allocator);
    defer out.deinit();
    try bc7enc.dds.write(&out.writer, .bc7, 8, 8, false, &levels);

    try testing.expectEqualSlices(u8, &block, try levelPayload(out.written(), .bc7, 8, 8));
    try testing.expectError(error.DimensionMismatch, levelPayload(out.written(), .bc7, 4, 8));
    try testing.expectError(error.FormatMismatch, levelPayload(out.written(), .bc3, 8, 8));
}

test "a KTX2 is read from its level 0 index entry, which is stored last" {
    var level0: [64]u8 = @splat(0x11);
    var level1: [16]u8 = @splat(0x22);
    const levels = [_]bc7enc.ktx2.Level{
        .{ .width = 8, .height = 8, .blocks = &level0 },
        .{ .width = 4, .height = 4, .blocks = &level1 },
    };

    var out = std.Io.Writer.Allocating.init(testing.allocator);
    defer out.deinit();
    try bc7enc.ktx2.write(&out.writer, .bc7, 8, 8, false, &levels);

    try testing.expectEqualSlices(u8, &level0, try levelPayload(out.written(), .bc7, 8, 8));
    try testing.expectError(error.DimensionMismatch, levelPayload(out.written(), .bc7, 8, 4));
    try testing.expectError(error.FormatMismatch, levelPayload(out.written(), .bc1, 8, 8));

    // A file cut inside the level index is rejected rather than read past.
    const short = out.written()[0 .. bc7enc.ktx2.header_size + 8];
    try testing.expectError(error.Truncated, levelPayload(short, .bc7, 8, 8));

    // Level 0 starts inside the file, but its final byte is missing.
    const short_payload = out.written()[0 .. out.written().len - 1];
    try testing.expectError(error.Truncated, levelPayload(short_payload, .bc7, 8, 8));

    // A level index that points past the end, with a length that matches, is
    // refused without adding the two.
    const crafted = try testing.allocator.dupe(u8, out.written());
    defer testing.allocator.free(crafted);
    std.mem.writeInt(u64, crafted[bc7enc.ktx2.header_size..][0..8], std.math.maxInt(u64), .little);
    try testing.expectError(error.Truncated, levelPayload(crafted, .bc7, 8, 8));

    // A level index that points into the metadata is refused too: the payload
    // has to start after the level index, the DFD and any key/value block.
    std.mem.writeInt(u64, crafted[bc7enc.ktx2.header_size..][0..8], 0, .little);
    try testing.expectError(error.BadOffset, levelPayload(crafted, .bc7, 8, 8));
    // Offsets with arbitrary byte alignment are refused.
    const base = bc7enc.ktx2.parseHeader(out.written()) catch unreachable;
    std.mem.writeInt(u64, crafted[bc7enc.ktx2.header_size..][0..8], base.base_data + 2, .little);
    try testing.expectError(error.BadOffset, levelPayload(crafted, .bc7, 8, 8));

    // Eight bytes before the real offset is still within the level data,
    // but would read half a block from the preceding mip.
    const offset = std.mem.readInt(u64, out.written()[bc7enc.ktx2.header_size..][0..8], .little);
    std.mem.writeInt(u64, crafted[bc7enc.ktx2.header_size..][0..8], offset - 8, .little);
    try testing.expectError(error.BadOffset, levelPayload(crafted, .bc7, 8, 8));

    @memcpy(crafted, out.written());
    const entry = crafted[bc7enc.ktx2.header_size..][0..bc7enc.ktx2.level_index_size];
    // The uncompressed length must agree with the stored length, and even
    // two matching lengths must describe the full 8x8 BC7 payload.
    std.mem.writeInt(u64, entry[16..24], level0.len - 1, .little);
    try testing.expectError(error.LengthMismatch, levelPayload(crafted, .bc7, 8, 8));
    std.mem.writeInt(u64, entry[8..16], level0.len - 1, .little);
    try testing.expectError(error.LengthMismatch, levelPayload(crafted, .bc7, 8, 8));
}

/// A file this tool will measure: a four-level BC7 chain in DX10 or KTX2, or
/// the two-level legacy fourCC DDS upstream's encoder writes. `kind` is 0, 1
/// or 2 in that order.
fn writeFuzzSample(file: []u8, kind: usize) !usize {
    const l0: [64]u8 = @splat(0x11);
    const l1: [16]u8 = @splat(0x22);
    const l2: [16]u8 = @splat(0x33);
    const l3: [16]u8 = @splat(0x44);
    const levels = [_]bc7enc.dds.Level{
        .{ .width = 8, .height = 8, .blocks = &l0 },
        .{ .width = 4, .height = 4, .blocks = &l1 },
        .{ .width = 2, .height = 2, .blocks = &l2 },
        .{ .width = 1, .height = 1, .blocks = &l3 },
    };
    if (kind >= 2) {
        // 128-byte fourCC header, then a 32-byte level and an 8-byte level.
        const n = 128 + 32 + 8;
        @memset(file[0..n], 0);
        @memcpy(file[0..4], "DDS ");
        std.mem.writeInt(u32, file[4..8], 124, .little);
        std.mem.writeInt(u32, file[12..16], 8, .little);
        std.mem.writeInt(u32, file[16..20], 8, .little);
        std.mem.writeInt(u32, file[28..32], 2, .little);
        std.mem.writeInt(u32, file[76..80], 32, .little);
        @memcpy(file[84..88], "DXT1");
        @memset(file[128..160], 0x55);
        @memset(file[160..168], 0x66);
        return n;
    }
    var writer = std.Io.Writer.fixed(file);
    if (kind == 0) {
        try bc7enc.dds.write(&writer, .bc7, 8, 8, false, &levels);
    } else {
        try bc7enc.ktx2.write(&writer, .bc7, 8, 8, false, &levels);
    }
    return writer.end;
}

/// A payload that was returned is a subslice of `file`. A container's slice is
/// the block grid of the dimensions asked for, and it is the level the header
/// names: past the header, and for KTX2 the index entry's own offset and length.
fn expectPayload(file: []const u8, payload: []const u8, format: Format, w: usize, h: usize, level: usize) !void {
    const file_start = @intFromPtr(file.ptr);
    const pay_start = @intFromPtr(payload.ptr);
    try testing.expect(pay_start >= file_start);
    const off = pay_start - file_start;
    try testing.expect(off <= file.len);
    try testing.expect(payload.len <= file.len - off);

    const dds_magic = file.len >= 4 and std.mem.eql(u8, file[0..4], "DDS ");
    const ktx_id = bc7enc.ktx2.identifier_bytes;
    const ktx_magic = file.len >= ktx_id.len and std.mem.eql(u8, file[0..ktx_id.len], ktx_id);
    if (!dds_magic and !ktx_magic) {
        // No header: level 0 is the whole file, and a later level is refused.
        try testing.expectEqual(@as(usize, 0), level);
        try testing.expectEqual(@as(usize, 0), off);
        try testing.expectEqual(file.len, payload.len);
        return;
    }

    const expected = ((w + 3) / 4) * ((h + 3) / 4) * payloadBlockBytes(format);
    try testing.expectEqual(expected, payload.len);

    if (dds_magic) {
        if (file.len >= 88 and std.mem.eql(u8, file[84..88], "DX10")) {
            const header = try bc7enc.dds.parseHeader(file);
            try testing.expect(ddsFormatMatches(format, header.dxgi_format));
            try testing.expect(level < header.mip_count);
            try testing.expect(off >= header.data_offset);
            const dims = levelDimensions(header.width, header.height, level);
            try testing.expectEqual(w, dims[0]);
            try testing.expectEqual(h, dims[1]);
        } else {
            const named = legacyFormat(file) orelse return error.TestUnexpectedResult;
            try testing.expectEqual(format, named);
            try testing.expect(off >= 128);
            const width: usize = std.mem.readInt(u32, file[16..20], .little);
            const height: usize = std.mem.readInt(u32, file[12..16], .little);
            const mip_count = @max(@as(u32, 1), std.mem.readInt(u32, file[28..32], .little));
            try testing.expect(level < mip_count);
            const dims = levelDimensions(width, height, level);
            try testing.expectEqual(w, dims[0]);
            try testing.expectEqual(h, dims[1]);
        }
        return;
    }

    const header = try bc7enc.ktx2.parseHeader(file);
    try testing.expect(ktxFormatMatches(format, header.vk_format));
    try testing.expect(level < header.level_count);
    try testing.expect(off >= header.base_data);
    try testing.expect(off % 8 == 0);
    const entry = bc7enc.ktx2.header_size + level * bc7enc.ktx2.level_index_size;
    try testing.expect(entry + 16 <= file.len);
    const stored_off: usize = @intCast(std.mem.readInt(u64, file[entry..][0..8], .little));
    const stored_len: usize = @intCast(std.mem.readInt(u64, file[entry + 8 ..][0..8], .little));
    try testing.expectEqual(stored_off, off);
    try testing.expectEqual(stored_len, payload.len);
    const dims = levelDimensions(header.width, header.height, level);
    try testing.expectEqual(w, dims[0]);
    try testing.expectEqual(h, dims[1]);
}

/// Every format at the sizes of an 8×8 chain, plus one mismatched size. A
/// refusal is success; a returned slice must satisfy `expectPayload`.
fn checkPayload(file: []const u8) !void {
    const formats = [_]Format{ .bc1, .bc3, .bc4, .bc5, .bc7 };
    const grids = [_][3]usize{
        .{ 8, 8, 0 },
        .{ 4, 4, 1 },
        .{ 2, 2, 2 },
        .{ 1, 1, 3 },
        .{ 4, 4, 0 },
    };
    for (formats) |format| {
        for (grids) |grid| {
            const payload = payloadAtLevel(file, format, grid[0], grid[1], grid[2]) catch continue;
            try expectPayload(file, payload, format, grid[0], grid[1], grid[2]);
        }
    }
}

/// One fuzz input. Arbitrary bytes, or a container this tool reads with a
/// byte, a 32-bit field or a cut changed. The level index and the legacy
/// fourCC header are the bytes the header parsers do not walk.
fn fuzzPayload(_: void, smith: *std.testing.Smith) !void {
    var file: [512]u8 = undefined;
    const len: usize = if (smith.index(2) == 0) smith.slice(&file) else len: {
        const written = try writeFuzzSample(&file, smith.index(3));
        var n = written;
        while (!smith.eos()) {
            switch (smith.valueRangeAtMost(u8, 0, 2)) {
                0 => file[smith.index(n)] = smith.value(u8),
                1 => {
                    const at = smith.index(n);
                    const field = std.mem.toBytes(smith.value(u32));
                    const take = @min(@as(usize, 4), n - at);
                    @memcpy(file[at..][0..take], field[0..take]);
                },
                else => n = 1 + smith.index(n),
            }
        }
        break :len n;
    };
    try checkPayload(file[0..len]);
}

test "fuzz: a container payload is a slice of the file or is refused" {
    // Choice streams, not files. A leading 1 selects a built container and the
    // next integer selects DX10, KTX2 or legacy; a non-zero byte then ends the
    // input so the file is unmutated. The last two exercise a byte flip and a
    // raw truncated header. The runner also feeds the empty input.
    try std.testing.fuzz({}, fuzzPayload, .{
        .corpus = &.{
            "\x01\x00\x00\x00\x00\x00\x00\x00" ++
                "\x00\x00\x00\x00\x00\x00\x00\x00" ++
                "\x01",
            "\x01\x00\x00\x00\x00\x00\x00\x00" ++
                "\x01\x00\x00\x00\x00\x00\x00\x00" ++
                "\x01",
            "\x01\x00\x00\x00\x00\x00\x00\x00" ++
                "\x02\x00\x00\x00\x00\x00\x00\x00" ++
                "\x01",
            "\x01\x00\x00\x00\x00\x00\x00\x00" ++
                "\x00\x00\x00\x00\x00\x00\x00\x00" ++
                "\x00" ++
                "\x00\x00\x00\x00\x00\x00\x00\x00" ++
                "\x00\x00\x00\x00\x00\x00\x00\x00" ++
                "\xff\x00\x00\x00\x00\x00\x00\x00" ++
                "\x01",
            "\x00\x00\x00\x00\x00\x00\x00\x00" ++
                "\x04\x00\x00\x00DDS ",
        },
    });
}
