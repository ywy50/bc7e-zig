//! The tool's quality and size report: per-channel error and PSNR, the deflate
//! size of the block payload, and the BC7 mode histogram.
//!
//! This is the capability the original tool prints after an encode, kept out of
//! the encode path so a successful run says nothing about quality unless the
//! caller asked for a report. The arithmetic follows the original's
//! `image_metrics` for the error terms; SSIM is not ported because the original
//! compiles it out (`COMPUTE_SSIM (0)`), and the deflate figure comes from this
//! port's zlib rather than miniz, so its byte count is this tool's number rather
//! than the original's.
//!
//! New code, MIT: see LICENSE.

const std = @import("std");
const flate = std.compress.flate;

pub const Rgba = [4]u8;
pub const Format = @import("compressed_texture.zig").Format;

const max_value: f64 = 255.0;

/// One comparison's numbers. `psnr` is per channel; `psnr_rgb` and `psnr_rgba`
/// pool the channels into one mean squared error, as the original's RGB and
/// RGBA lines do. `sum_sq` and `count` are kept so a caller can pool a subset
/// of the channels, which is what a format that carries fewer than four needs.
pub const Metrics = struct {
    max_error: [4]f64,
    rmse: [4]f64,
    psnr: [4]f64,
    psnr_rgb: f64,
    psnr_rgba: f64,
    sum_sq: [4]f64,
    count: usize,
};

/// The channels a format's decode actually carries. BC4 stores one and BC5
/// two; BC1's punch-through alpha is still a decoded channel. Comparing a
/// channel the format does not store against the source measures the decoded
/// zeros, not the encoder, so the report says `-` for it.
pub fn carriedChannels(format: Format) [4]bool {
    return switch (format) {
        .bc4 => .{ true, false, false, false },
        .bc5 => .{ true, true, false, false },
        .bc1, .bc1_rgba, .bc3, .bc7 => .{ true, true, true, true },
    };
}

/// The pooled PSNR a sweep row and a single run's CSV row both quote: the
/// three colour channels when the format carries all three, which is what both
/// pages call "the pooled RGB figure", and otherwise the channels it does
/// carry, so a BC4 row measures red rather than red against decoded zeros.
/// An empty comparison is the infinite PSNR `metrics` reports when the mask
/// names a channel. `psnrChannels` returns null for that case because there
/// is nothing to divide, and a mask that names no channel stays 0.
pub fn pooledColourPsnr(m: Metrics, carried: [4]bool) f64 {
    if (carried[0] and carried[1] and carried[2]) return m.psnr_rgb;
    if (m.count == 0) {
        for (carried) |on| if (on) return std.math.inf(f64);
    }
    return psnrChannels(m, carried) orelse 0.0;
}

/// The pooled PSNR over the channels `mask` selects, or `null` when the mask
/// selects none. This is the number a format with a channel subset should
/// quote, and the one the sweep uses.
pub fn psnrChannels(m: Metrics, mask: [4]bool) ?f64 {
    var total: f64 = 0.0;
    var channels: usize = 0;
    for (0..4) |c| {
        if (!mask[c]) continue;
        total += m.sum_sq[c];
        channels += 1;
    }
    if (channels == 0 or m.count == 0) return null;
    return psnrFor(total / (@as(f64, @floatFromInt(m.count * channels))));
}

fn psnrFor(mse: f64) f64 {
    if (mse == 0.0) return std.math.inf(f64);
    return 10.0 * std.math.log10(max_value * max_value / mse);
}

/// Compare two equally sized RGBA8 images. Lengths must match; the callers are
/// the tool (which knows both sizes) and the tests.
pub fn metrics(source: []const Rgba, decoded: []const Rgba) Metrics {
    std.debug.assert(source.len == decoded.len);
    // No texels means no error. Dividing the zero sums by a zero count would
    // be NaN, which is not the infinite PSNR a zero MSE reports.
    if (source.len == 0) {
        return .{
            .max_error = @splat(0),
            .rmse = @splat(0),
            .psnr = @splat(std.math.inf(f64)),
            .psnr_rgb = std.math.inf(f64),
            .psnr_rgba = std.math.inf(f64),
            .sum_sq = @splat(0),
            .count = 0,
        };
    }
    var max_error: [4]f64 = @splat(0.0);
    var sum_sq: [4]f64 = @splat(0.0);

    for (source, decoded) |a, b| {
        for (0..4) |c| {
            const d = @abs(@as(f64, @floatFromInt(a[c])) - @as(f64, @floatFromInt(b[c])));
            max_error[c] = @max(max_error[c], d);
            sum_sq[c] += d * d;
        }
    }

    var out: Metrics = undefined;
    const count: f64 = @floatFromInt(source.len);
    for (0..4) |c| {
        out.max_error[c] = max_error[c];
        out.rmse[c] = @sqrt(sum_sq[c] / count);
        out.psnr[c] = psnrFor(sum_sq[c] / count);
    }
    const rgb_mse = (sum_sq[0] + sum_sq[1] + sum_sq[2]) / (count * 3.0);
    out.psnr_rgb = psnrFor(rgb_mse);
    out.psnr_rgba = psnrFor((sum_sq[0] + sum_sq[1] + sum_sq[2] + sum_sq[3]) / (count * 4.0));
    out.sum_sq = sum_sq;
    out.count = source.len;
    return out;
}

/// The zlib size of a block payload, the number the report quotes as the rate
/// the encoder's output costs before any container overhead.
pub fn deflateSize(allocator: std.mem.Allocator, bytes: []const u8) !usize {
    // Count the zlib stream without keeping its compressed bytes.
    const buffer = try allocator.alloc(u8, 4096);
    defer allocator.free(buffer);
    var out: std.Io.Writer.Discarding = .init(buffer);
    var window: [flate.max_window_len]u8 = undefined;
    var zlib = flate.Compress.init(&out.writer, &window, .zlib, .default) catch unreachable;
    zlib.writer.writeAll(bytes) catch unreachable;
    zlib.finish() catch unreachable;
    return @intCast(out.fullCount());
}

/// Count the BC7 mode of every 16-byte block. A block with no mode bit set is
/// `error.InvalidBlock`, which the tool's own output never is.
pub fn modeHistogram(blocks: []const u8) error{ LengthMismatch, InvalidBlock }![8]u32 {
    if (blocks.len % 16 != 0) return error.LengthMismatch;
    var counts: [8]u32 = @splat(0);
    var i: usize = 0;
    while (i < blocks.len) : (i += 16) {
        const first = blocks[i];
        if (first == 0) return error.InvalidBlock;
        // A flat 262144x262144 picture is 2^32 blocks of one mode, one past
        // what a u32 holds. Saturate instead of trapping on that last block.
        counts[@ctz(first)] +|= 1;
    }
    return counts;
}

/// The channels a mask selects, as the names the report and `psnr` use.
pub fn carriedName(carried: [4]bool) []const u8 {
    if (carried[0] and carried[1] and carried[2] and carried[3]) return "rgba";
    if (carried[0] and carried[1] and carried[2]) return "rgb";
    if (carried[0] and carried[1]) return "rg";
    if (carried[0]) return "r";
    return "-";
}

/// Write the report. Lines are laid out as columns and kept inside 80 columns,
/// so the file reads in a terminal as well as in an editor.
pub fn write(
    writer: *std.Io.Writer,
    name: []const u8,
    width: usize,
    height: usize,
    /// The block-padded texel count, which is what the rate divides by: the
    /// original counts the padding of a picture whose edge blocks are partial.
    padded_texels: usize,
    format_name: []const u8,
    /// The channels `format` decodes. A row for a channel it does not carry
    /// prints `-`: the number would measure the source against decoded zeros.
    carried: [4]bool,
    levels: usize,
    threads: usize,
    payload_bytes: usize,
    deflate_bytes: usize,
    m: Metrics,
    modes: ?[8]u32,
) !void {
    try writer.print("bc7enc report\n", .{});
    // Keep path controls from introducing records or acting on a terminal.
    try writer.writeAll("  input      ");
    try writeSingleLine(writer, name);
    try writer.writeByte('\n');
    try writer.print("  picture    {d}x{d}\n", .{ width, height });
    try writer.print("  format     {s}, {d} level(s), {d} thread(s)\n", .{ format_name, levels, threads });
    try writer.print("  payload    {d} bytes ({d:.3} bits per texel)\n", .{
        deflate_bytes,
        if (padded_texels == 0) 0.0 else @as(f64, @floatFromInt(@as(u128, deflate_bytes) * 8)) / @as(f64, @floatFromInt(padded_texels)),
    });
    try writer.print("  block data {d} bytes, level 0\n", .{payload_bytes});

    try writer.print("\n  channel      max      rmse      psnr\n", .{});
    const names = [_][]const u8{ "r", "g", "b", "a" };
    for (0..4) |c| {
        if (!carried[c]) {
            try writer.print("  {s:<6} {s:>9} {s:>9} {s:>9}\n", .{ names[c], "-", "-", "-" });
            continue;
        }
        try writer.print("  {s:<6} {d:>9.3} {d:>9.3} {d:>9.3}\n", .{ names[c], m.max_error[c], m.rmse[c], m.psnr[c] });
    }
    // A pooled row that would include a channel the format does not carry is
    // not printed as a number either.
    if (carried[0] and carried[1] and carried[2]) {
        try writer.print("  {s:<6} {s:>9} {s:>9} {d:>9.3}\n", .{ "rgb", "-", "-", m.psnr_rgb });
    } else {
        try writer.print("  {s:<6} {s:>9} {s:>9} {s:>9}\n", .{ "rgb", "-", "-", "-" });
    }
    if (carried[0] and carried[1] and carried[2] and carried[3]) {
        try writer.print("  {s:<6} {s:>9} {s:>9} {d:>9.3}\n", .{ "rgba", "-", "-", m.psnr_rgba });
    } else {
        try writer.print("  {s:<6} {s:>9} {s:>9} {s:>9}\n", .{ "rgba", "-", "-", "-" });
    }

    // The original also prints PSNR per bit, quality against rate: its figure is
    // `psnr / bits_per_texel * 10000`, and the rate is the padded-texel one
    // above.
    if (padded_texels != 0 and deflate_bytes != 0) {
        const bits_per_texel = @as(f64, @floatFromInt(@as(u128, deflate_bytes) * 8)) / @as(f64, @floatFromInt(padded_texels));
        const all_rgba = carried[0] and carried[1] and carried[2] and carried[3];
        if (all_rgba) {
            try writer.print("\n  psnr per bit   rgb {d:>9.1}   rgba {d:>9.1}\n", .{
                m.psnr_rgb / bits_per_texel * 10000.0,
                m.psnr_rgba / bits_per_texel * 10000.0,
            });
        } else if (psnrChannels(m, carried)) |pooled| {
            // A format with a channel subset gets one figure, over the
            // channels it carries, rather than two that pool decoded zeros.
            try writer.print("\n  psnr per bit   {s} {d:>9.1}\n", .{ carriedName(carried), pooled / bits_per_texel * 10000.0 });
        }
    }

    if (modes) |counts| {
        try writer.print("\n  bc7 modes", .{});
        for (counts, 0..) |count, mode| {
            try writer.print(" {d}:{d}", .{ mode, count });
        }
        try writer.print("\n", .{});
    }
}

/// Copy `text`, with each CR or LF replaced by U+FFFD.
///
/// Those two bytes are the report's record separators and are also legal in a
/// POSIX path. Replacing them keeps `input` on one line. The substitute is one
/// Unicode scalar, so a multibyte character elsewhere in the name is not split.
fn writeSingleLine(writer: *std.Io.Writer, text: []const u8) !void {
    var start: usize = 0;
    for (text, 0..) |byte, index| {
        if (!std.ascii.isControl(byte)) continue;
        try writer.writeAll(text[start..index]);
        try writer.writeAll("\u{FFFD}");
        start = index + 1;
    }
    try writer.writeAll(text[start..]);
}

const testing = std.testing;

test "identical images measure as infinite PSNR and zero error" {
    var a: [16]Rgba = undefined;
    for (&a, 0..) |*p, i| p.* = .{ @intCast(i * 11), @intCast(255 - i * 7), @intCast(i * 3), 255 };
    const m = metrics(&a, &a);
    for (0..4) |c| {
        try testing.expectEqual(@as(f64, 0.0), m.max_error[c]);
        try testing.expectEqual(@as(f64, 0.0), m.rmse[c]);
        try testing.expect(std.math.isInf(m.psnr[c]));
    }
    try testing.expect(std.math.isInf(m.psnr_rgb));
    try testing.expect(std.math.isInf(m.psnr_rgba));

    const empty = metrics(&.{}, &.{});
    try testing.expectEqual(@as(usize, 0), empty.count);
    try testing.expectEqual(@as(f64, 0.0), empty.rmse[0]);
    try testing.expect(std.math.isInf(empty.psnr[0]));
    try testing.expect(std.math.isInf(empty.psnr_rgb));
    try testing.expect(std.math.isInf(empty.psnr_rgba));
    try testing.expect(psnrChannels(empty, .{ true, true, true, true }) == null);
    // The sweep figure must not turn that null into 0 for a format whose
    // pooled value is not the RGB field: 0 dB is a total miss, and the empty
    // comparison is infinite, the same as BC7's RGB field above.
    try testing.expect(std.math.isInf(pooledColourPsnr(empty, carriedChannels(.bc4))));
    try testing.expect(std.math.isInf(pooledColourPsnr(empty, carriedChannels(.bc5))));
    try testing.expect(std.math.isInf(pooledColourPsnr(empty, carriedChannels(.bc7))));
    try testing.expectEqual(@as(f64, 0.0), pooledColourPsnr(empty, .{ false, false, false, false }));
}

test "a known error measures as the worked PSNR" {
    // One texel with red 255 against 0 in a 16-texel image: MSE over the red
    // channel is 255^2/16, so PSNR is 10*log10(16) = 12.041 dB. The other
    // channels are exact.
    var a: [16]Rgba = @splat(.{ 0, 0, 0, 255 });
    var b: [16]Rgba = @splat(.{ 0, 0, 0, 255 });
    a[0][0] = 255;
    const m = metrics(&a, &b);
    try testing.expectEqual(@as(f64, 255.0), m.max_error[0]);
    try testing.expectEqual(@as(f64, 0.0), m.max_error[1]);
    try testing.expectApproxEqAbs(10.0 * std.math.log10(16.0), m.psnr[0], 1e-9);
    try testing.expect(std.math.isInf(m.psnr[1]));
    // The pooled RGB figure divides the same error by three channels.
    try testing.expectApproxEqAbs(10.0 * std.math.log10(16.0 * 3.0), m.psnr_rgb, 1e-9);
}

test "a payload past the usize product still has a finite bit count" {
    // `bytes * 8` does not fit in `usize` once the payload is past 2^61.
    // The rate is that product, not a wrapped one and not a trap. Empty
    // metrics print `inf` on the PSNR rows, so finding that word says nothing
    // about the payload line: a usize multiply wraps (2^61+3)*8 to 24 and
    // prints 1.500 bits per texel. (2^64+24) is 2^64 in f64, which over 16
    // texels is 2^60.
    var out_buf: [1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&out_buf);
    const bytes: usize = (1 << 61) + 3;
    const m = metrics(&.{}, &.{});
    try write(&writer, "wide", 1, 1, 16, "bc7", .{ true, true, true, true }, 1, 1, bytes, bytes, m, null);
    const text = writer.buffered();
    // `{d}` prints this magnitude to 16 significant digits, so 2^60 is shown
    // rounded. A wrapped usize product is 1.500 on the same line.
    try testing.expect(std.mem.indexOf(u8, text, "  payload    2305843009213693955 bytes (1152921504606847000.000 bits per texel)\n") != null);
}

test "the deflate size is smaller than the payload it measures" {
    const zeros: [4096]u8 = @splat(0);
    const size = try deflateSize(testing.allocator, &zeros);
    try testing.expect(size > 0);
    try testing.expect(size < zeros.len / 4);

    // Any constant under a quarter of the buffer satisfies the checks above,
    // including a function that ignores its input. Incompressible bytes have
    // to come out larger than the zeros and not smaller than the payload.
    var noise: [4096]u8 = undefined;
    var state: u32 = 0xC0FFEE;
    for (&noise) |*byte| {
        state = state *% 1664525 +% 1013904223;
        byte.* = @truncate(state >> 24);
    }
    const noise_size = try deflateSize(testing.allocator, &noise);
    try testing.expect(noise_size > size);
    try testing.expect(noise_size > noise.len);
}

test "measuring a large deflate stream uses a fixed output buffer" {
    const noise = try testing.allocator.alloc(u8, 128 * 1024);
    defer testing.allocator.free(noise);
    var prng = std.Random.DefaultPrng.init(0xc0ffee);
    prng.random().bytes(noise);

    var expected = try std.Io.Writer.Allocating.initCapacity(testing.allocator, 4096);
    defer expected.deinit();
    var window: [flate.max_window_len]u8 = undefined;
    var zlib = try flate.Compress.init(&expected.writer, &window, .zlib, .default);
    try zlib.writer.writeAll(noise);
    try zlib.finish();

    var buffer: [4096]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    try testing.expect(expected.written().len > buffer.len);
    try testing.expectEqual(expected.written().len, try deflateSize(fixed.allocator(), noise));
}

test "the mode histogram counts each mode and rejects an empty block" {
    var blocks: [5 * 16]u8 = @splat(0);
    // One block per mode 1, 5, 6, 6 and 7.
    blocks[0] = 0b0000_0010; // mode 1
    blocks[16] = 0b0010_0000; // mode 5
    blocks[32] = 0b0100_0000; // mode 6
    blocks[48] = 0b0100_0000; // mode 6
    blocks[64] = 0b1000_0000; // mode 7
    const counts = try modeHistogram(&blocks);
    try testing.expectEqualSlices(u32, &[_]u32{ 0, 1, 0, 0, 0, 1, 2, 1 }, &counts);

    // The mode is the lowest set bit. Real blocks store the next fields in
    // the same byte, so 0xFE is mode 1 and 0xFF is mode 0. Counting the
    // highest set bit would call both of those mode 7, and every byte above
    // is a single bit, where the two agree.
    var mixed: [2 * 16]u8 = @splat(0);
    mixed[0] = 0xFE;
    mixed[16] = 0xFF;
    const mixed_counts = try modeHistogram(&mixed);
    try testing.expectEqual(@as(u32, 1), mixed_counts[0]);
    try testing.expectEqual(@as(u32, 1), mixed_counts[1]);
    try testing.expectEqual(@as(u32, 0), mixed_counts[7]);

    var zeroed: [16]u8 = @splat(0);
    try testing.expectError(error.InvalidBlock, modeHistogram(&zeroed));
    try testing.expectError(error.LengthMismatch, modeHistogram(zeroed[0..15]));
}

test "an allocation failure while measuring the deflate size is returned" {
    const Harness = struct {
        fn run(allocator: std.mem.Allocator) !void {
            const payload = try allocator.alloc(u8, 4096);
            defer allocator.free(payload);
            @memset(payload, 0xAA);
            _ = try deflateSize(allocator, payload);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Harness.run, .{});
}

test "an allocator failure while deflating is OutOfMemory" {
    var payload: [64]u8 = @splat(0xAA);
    var fail_index: usize = 0;
    var saw_oom = false;
    while (true) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fail_index });
        if (deflateSize(failing.allocator(), &payload)) |_| {
            break;
        } else |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            saw_oom = true;
        }
    }
    try testing.expect(saw_oom);
}

test "a format's report masks the channels it does not carry" {
    var a: [16]Rgba = @splat(.{ 0, 0, 0, 255 });
    var b: [16]Rgba = @splat(.{ 0, 0, 0, 255 });
    a[0][0] = 255; // one red error, everything else exact
    const m = metrics(&a, &b);

    // Pooling only red gives the single-channel figure, not the 3x pooled one.
    try testing.expectApproxEqAbs(10.0 * std.math.log10(16.0), psnrChannels(m, carriedChannels(.bc4)).?, 1e-9);
    try testing.expectApproxEqAbs(10.0 * std.math.log10(16.0 * 2.0), psnrChannels(m, carriedChannels(.bc5)).?, 1e-9);
    // The four-channel format pools all four, which is the report's rgba row;
    // its rgb row is the three-channel figure the metric already carries.
    try testing.expectApproxEqAbs(m.psnr_rgba, psnrChannels(m, carriedChannels(.bc7)).?, 1e-9);
    // The number a sweep quotes is the pooled RGB figure for a four-channel
    // format, and only the stored channels for BC4 and BC5. Returning the
    // RGBA figure, or the three-channel one for BC4, still passes the checks
    // above.
    try testing.expectApproxEqAbs(m.psnr_rgb, pooledColourPsnr(m, carriedChannels(.bc7)), 1e-9);
    try testing.expectApproxEqAbs(10.0 * std.math.log10(16.0), pooledColourPsnr(m, carriedChannels(.bc4)), 1e-9);
    try testing.expectApproxEqAbs(10.0 * std.math.log10(32.0), pooledColourPsnr(m, carriedChannels(.bc5)), 1e-9);
    try testing.expectEqualSlices(bool, &carriedChannels(.bc4), &[_]bool{ true, false, false, false });
    try testing.expectEqualSlices(bool, &carriedChannels(.bc5), &[_]bool{ true, true, false, false });
    try testing.expectEqualStrings("r", carriedName(carriedChannels(.bc4)));
    try testing.expectEqualStrings("rg", carriedName(carriedChannels(.bc5)));

    // The rendered report says `-` where nothing was measured, and quotes one
    // per-bit figure over the channels the format has.
    var out = std.Io.Writer.Allocating.init(testing.allocator);
    defer out.deinit();
    try write(&out.writer, "a.png", 4, 4, 16, "bc4", carriedChannels(.bc4), 1, 1, 8, 8, m, null);
    const text = out.written();
    try testing.expect(std.mem.indexOf(u8, text, "  g              -         -         -") != null);
    try testing.expect(std.mem.indexOf(u8, text, "  rgb            -         -         -") != null);
    // The rgba row is dashes. Matching the substring "rgba" would also pass if
    // that row printed a pooled figure, and "psnr per bit   r" is a prefix of
    // "psnr per bit   rgba".
    try testing.expect(std.mem.indexOf(u8, text, "  rgba           -         -         -") != null);
    try testing.expect(std.mem.indexOf(u8, text, "\n  psnr per bit   r ") != null);
    try testing.expect(std.mem.indexOf(u8, text, "psnr per bit   rgba") == null);
    try testing.expect(std.mem.indexOf(u8, text, "  r        255.000") != null);

    var out5 = std.Io.Writer.Allocating.init(testing.allocator);
    defer out5.deinit();
    try write(&out5.writer, "a.png", 4, 4, 16, "bc5", carriedChannels(.bc5), 1, 1, 8, 8, m, null);
    const text5 = out5.written();
    try testing.expect(std.mem.indexOf(u8, text5, "  b              -         -         -") != null);
    try testing.expect(std.mem.indexOf(u8, text5, "  rgba           -         -         -") != null);
    try testing.expect(std.mem.indexOf(u8, text5, "\n  psnr per bit   rg ") != null);
    try testing.expect(std.mem.indexOf(u8, text5, "psnr per bit   rgba") == null);
    try testing.expect(std.mem.indexOf(u8, text5, "  r        255.000") != null);

    // The four-channel rows are numbers, and each names its own figure: red's
    // 12.041 dB, RGB's 16.812 dB, RGBA's 18.062 dB. The BC4 and BC5 reports
    // above never take this branch, so a swapped pair or a dash in place of
    // the number would still pass.
    var out7 = std.Io.Writer.Allocating.init(testing.allocator);
    defer out7.deinit();
    try write(&out7.writer, "a.png", 4, 4, 16, "bc7", carriedChannels(.bc7), 1, 1, 8, 8, m, null);
    const text7 = out7.written();
    try testing.expect(std.mem.indexOf(u8, text7, "  r        255.000    63.750    12.041") != null);
    try testing.expect(std.mem.indexOf(u8, text7, "  g          0.000     0.000       inf") != null);
    try testing.expect(std.mem.indexOf(u8, text7, "  rgb            -         -    16.812") != null);
    try testing.expect(std.mem.indexOf(u8, text7, "  rgba           -         -    18.062") != null);
    try testing.expect(std.mem.indexOf(u8, text7, "  rgb            -         -         -") == null);
    const bits_per_texel = 8.0 * 8.0 / 16.0;
    var per_buf: [96]u8 = undefined;
    const per_line = std.fmt.bufPrint(&per_buf, "\n  psnr per bit   rgb {d:>9.1}   rgba {d:>9.1}\n", .{
        m.psnr_rgb / bits_per_texel * 10000.0,
        m.psnr_rgba / bits_per_texel * 10000.0,
    }) catch unreachable;
    try testing.expect(std.mem.indexOf(u8, text7, per_line) != null);
}

test "a line break in the input path stays on the input line" {
    // café (U+00E9), a raw LF, a fake following record, a CR, then U+1F600.
    // The line break bytes must not start a record, and the emoji must stay
    // one code point rather than being cut at the CR in front of it.
    const m = metrics(&.{}, &.{});
    var out = std.Io.Writer.Allocating.init(testing.allocator);
    defer out.deinit();
    const name = "caf\xc3\xa9\n  picture    9x9\r\xf0\x9f\x98\x80\x1b.png";
    try write(&out.writer, name, 1, 1, 0, "bc7", carriedChannels(.bc7), 1, 1, 0, 0, m, null);
    const text = out.written();
    var lines = std.mem.splitScalar(u8, text, '\n');
    try testing.expectEqualStrings("bc7enc report", lines.next().?);
    const input_line = lines.next().?;
    try testing.expectEqualStrings("  input      caf\xc3\xa9\u{FFFD}  picture    9x9\u{FFFD}\xf0\x9f\x98\x80\u{FFFD}.png", input_line);
    try testing.expectEqualStrings("  picture    1x1", lines.next().?);
}
