//! Image buffers, sRGB transfer and mip generation.
//!
//! The tool stores texels as RGBA8 in row-major order, top row first. Level 0
//! is the decoded picture; each later level is half the previous size, rounded
//! down, never below 1x1.
//!
//! For an sRGB image the RGB channels are averaged in linear light; alpha and
//! non-sRGB data are averaged as stored. This is the policy in
//! docs/decisions/0004-tool-inputs-containers.md.
//!
//! `generateMips` rejects an image with a zero dimension as `EmptyImage` and a
//! pixel count that does not match its dimensions as `LengthMismatch`; the
//! tool's PNG reader never produces either. `flipVertically` applies the same
//! length check, and so does `applyAlphaFrom` (the tool's `--alpha-from`).
//!
//! New code, MIT: see LICENSE.

const std = @import("std");

pub const Rgba8 = [4]u8;

pub const ColorSpace = enum {
    /// The bytes are data: average them as they are.
    linear,
    /// The RGB bytes are sRGB-encoded: average them in linear light.
    srgb,
};

pub const Image = struct {
    width: usize,
    height: usize,
    pixels: []Rgba8,

    pub fn init(width: usize, height: usize, pixels: []Rgba8) Image {
        std.debug.assert(pixels.len == width * height);
        return .{ .width = width, .height = height, .pixels = pixels };
    }

    pub fn at(self: Image, x: usize, y: usize) Rgba8 {
        std.debug.assert(x < self.width);
        std.debug.assert(y < self.height);
        return self.pixels[y * self.width + x];
    }
};

/// Read the 4x4 texel block at block coordinates `(bx, by)` from an image,
/// row-major inside the block, repeating the image's last row and column where
/// the block runs past the edge. The encoders and the RDO pass both read full
/// blocks, so a partial block at the edge is the edge texel repeated.
pub fn extractBlock(img: Image, bx: usize, by: usize) [16]Rgba8 {
    // An empty image has no last texel to repeat; `width - 1` would wrap.
    if (img.width == 0 or img.height == 0) return @splat(.{ 0, 0, 0, 0 });
    var block: [16]Rgba8 = undefined;
    extractBlockInto(img, bx, by, &block);
    return block;
}

/// Fill `block` the way `extractBlock` does. The past-the-edge test depends
/// only on the block coordinate, so it is decided once; a row's source y is
/// the same for all four texels.
fn extractBlockInto(img: Image, bx: usize, by: usize, block: *[16]Rgba8) void {
    const x_edge = img.width - 1;
    const y_edge = img.height - 1;
    const x_past = bx > x_edge / 4;
    const y_past = by > y_edge / 4;
    for (0..4) |y| {
        // Multiplying a coordinate past the image would overflow `usize`
        // before the clamp, so that case uses the edge and skips the product.
        const sy = if (y_past) y_edge else @min(by * 4 + y, y_edge);
        const row = img.pixels[sy * img.width ..];
        for (0..4) |x| {
            const sx = if (x_past) x_edge else @min(bx * 4 + x, x_edge);
            block[y * 4 + x] = row[sx];
        }
    }
}

/// The whole image as padded, block-major texels: 16 per block, blocks
/// row-major, with the same edge repetition `extractBlock` applies. This is the
/// layout `ert.applyLevel` compares trial blocks against, so an RDO call needs
/// exactly this buffer.
pub fn blockTexels(allocator: std.mem.Allocator, img: Image) ![]Rgba8 {
    // `width + 3` overflows a `usize` dimension before the division, and the
    // constructor's length assertion is compiled out of a release build.
    if (img.pixels.len != try pixelCount(img.width, img.height)) return error.LengthMismatch;
    const blocks_x = (std.math.add(usize, img.width, 3) catch return error.LengthMismatch) / 4;
    const blocks_y = (std.math.add(usize, img.height, 3) catch return error.LengthMismatch) / 4;
    const block_count = std.math.mul(usize, blocks_x, blocks_y) catch return error.LengthMismatch;
    const texels = try allocator.alloc(Rgba8, std.math.mul(usize, block_count, 16) catch return error.LengthMismatch);
    if (block_count == 0) return texels;
    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            const at = (by * blocks_x + bx) * 16;
            extractBlockInto(img, bx, by, @ptrCast(&texels[at]));
        }
    }
    return texels;
}

/// Decode one sRGB-encoded 8-bit channel to linear light in [0, 1].
pub fn srgbToLinear(v: u8) f32 {
    return srgb_to_linear[v];
}

/// The 256 values the conversion can return. A mip chain converts every source
/// texel of every level, and computing the power each time was 7 of the 16
/// seconds an 8192x8192 `--mips` run took.
const srgb_to_linear: [256]f32 = blk: {
    @setEvalBranchQuota(1_000_000);
    var table: [256]f32 = undefined;
    for (&table, 0..) |*entry, v| entry.* = srgbToLinearExact(v);
    break :blk table;
};

fn srgbToLinearExact(v: u8) f32 {
    const s: f32 = @as(f32, @floatFromInt(v)) / 255.0;
    if (s <= 0.04045) return s / 12.92;
    return std.math.pow(f32, (s + 0.055) / 1.055, 2.4);
}

/// Encode one linear-light value in [0, 1] to an sRGB 8-bit channel.
pub fn linearToSrgb(v_in: f32) u8 {
    const v = std.math.clamp(v_in, 0.0, 1.0);
    const s: f32 = if (v <= 0.0031308) v * 12.92 else 1.055 * std.math.pow(f32, v, 1.0 / 2.4) - 0.055;
    return @intFromFloat(@floor(s * 255.0 + 0.5));
}

/// `a * b / d` in the integers, for a `d` that is not zero. The product is
/// widened so a dimension that fits `usize` still splits: `(2^33) * (2^32)`
/// does not fit, and a wrapping multiply would put the last mip bin on the
/// wrong texels or trap in a safe build.
fn mulDiv(a: usize, b: usize, d: usize) usize {
    return @intCast((@as(u128, a) * b) / d);
}

fn averageChannelLinear(values: [4]u8) u8 {
    const sum: u32 = @as(u32, values[0]) + values[1] + values[2] + values[3];
    return @intCast((sum + 2) / 4);
}

fn averageChannelSrgb(values: [4]u8) u8 {
    var sum: f32 = 0;
    for (values) |v| sum += srgbToLinear(v);
    return linearToSrgb(sum * 0.25);
}

/// Average four RGBA8 texels under a colour space.
pub fn average4(a: Rgba8, b: Rgba8, c: Rgba8, d: Rgba8, space: ColorSpace) Rgba8 {
    var out: Rgba8 = undefined;
    for (0..3) |channel| {
        const values = [4]u8{ a[channel], b[channel], c[channel], d[channel] };
        out[channel] = switch (space) {
            .linear => averageChannelLinear(values),
            .srgb => averageChannelSrgb(values),
        };
    }
    out[3] = averageChannelLinear([4]u8{ a[3], b[3], c[3], d[3] });
    return out;
}

fn averageRegion(img: Image, x0: usize, y0: usize, x1: usize, y1: usize, space: ColorSpace) Rgba8 {
    const count = (x1 - x0) * (y1 - y0);
    var out: Rgba8 = undefined;
    // One walk: each channel's sum still adds its samples in row-major order.
    switch (space) {
        .srgb => {
            var sum: [3]f32 = .{ 0, 0, 0 };
            var alpha_sum: u64 = 0;
            for (y0..y1) |y| {
                const row = img.pixels[y * img.width ..];
                for (x0..x1) |x| {
                    const pixel = row[x];
                    sum[0] += srgbToLinear(pixel[0]);
                    sum[1] += srgbToLinear(pixel[1]);
                    sum[2] += srgbToLinear(pixel[2]);
                    alpha_sum += pixel[3];
                }
            }
            const n: f32 = @floatFromInt(count);
            out[0] = linearToSrgb(sum[0] / n);
            out[1] = linearToSrgb(sum[1] / n);
            out[2] = linearToSrgb(sum[2] / n);
            out[3] = @intCast((alpha_sum + count / 2) / count);
        },
        .linear => {
            var sum: [4]u64 = .{ 0, 0, 0, 0 };
            for (y0..y1) |y| {
                const row = img.pixels[y * img.width ..];
                for (x0..x1) |x| {
                    const pixel = row[x];
                    sum[0] += pixel[0];
                    sum[1] += pixel[1];
                    sum[2] += pixel[2];
                    sum[3] += pixel[3];
                }
            }
            const half = count / 2;
            out[0] = @intCast((sum[0] + half) / count);
            out[1] = @intCast((sum[1] + half) / count);
            out[2] = @intCast((sum[2] + half) / count);
            out[3] = @intCast((sum[3] + half) / count);
        },
    }
    return out;
}

/// The pixel count these dimensions describe, or `LengthMismatch` when the
/// product does not fit `usize`. Checked multiplication: a directly built
/// descriptor can hold dimensions whose product wraps, and the helpers promise
/// to reject such a buffer rather than trap on the way to finding out.
fn pixelCount(width: usize, height: usize) error{LengthMismatch}!usize {
    return std.math.mul(usize, width, height) catch return error.LengthMismatch;
}

/// Reverse the row order in place, so a bottom-up source becomes the top-down
/// order every encoder here expects. Upstream's tool calls this `-y`. An empty
/// image or a single row is a no-op; a buffer whose length does not match the
/// dimensions is `LengthMismatch`, because the constructor's assertion is
/// compiled out in a release build.
pub fn flipVertically(pixels: []Rgba8, width: usize, height: usize) !void {
    if (width == 0 or height == 0) {
        if (pixels.len != 0) return error.LengthMismatch;
        return;
    }
    if (pixels.len != try pixelCount(width, height)) return error.LengthMismatch;
    var top: usize = 0;
    var bottom: usize = height - 1;
    while (top < bottom) : ({
        top += 1;
        bottom -= 1;
    }) {
        const a = pixels[top * width ..][0..width];
        const b = pixels[bottom * width ..][0..width];
        for (a, b) |*pa, *pb| std.mem.swap(Rgba8, pa, pb);
    }
}

/// Copy `mask`'s green channel into `source`'s alpha over the region the two
/// images share, top-left aligned, and return its size.
///
/// This is upstream's `-a FILE.png`: its tool loads the mask as RGBA and
/// assigns `mask(x, y)[1]` to `source(x, y)[3]` for `min(width)` by
/// `min(height)`, so a smaller mask covers the top-left corner and leaves the
/// rest of the alpha channel as the source had it. A larger mask is cut at the
/// source's edges. Neither buffer is resampled and no dimension is rejected,
/// because upstream rejects none.
///
/// Both images' pixel counts are checked against their dimensions first, since
/// the constructor's assertion is compiled out in a release build.
pub fn applyAlphaFrom(source: Image, mask: Image) error{LengthMismatch}!struct { width: usize, height: usize } {
    if (source.pixels.len != try pixelCount(source.width, source.height)) return error.LengthMismatch;
    if (mask.pixels.len != try pixelCount(mask.width, mask.height)) return error.LengthMismatch;
    const width = @min(source.width, mask.width);
    const height = @min(source.height, mask.height);
    if (width == 0) return .{ .width = width, .height = height };
    for (0..height) |y| {
        for (0..width) |x| {
            const at = y * source.width + x;
            source.pixels[at][3] = mask.pixels[y * mask.width + x][1];
        }
    }
    return .{ .width = width, .height = height };
}

pub const MipChain = struct {
    allocator: std.mem.Allocator,
    levels: []Image,

    pub fn deinit(self: MipChain) void {
        freeMipPixels(self.allocator, self.levels[1..]);
        self.allocator.free(self.levels);
    }
};

fn freeMipPixels(allocator: std.mem.Allocator, levels: []const Image) void {
    var remaining = std.mem.reverseIterator(levels);
    while (remaining.next()) |level| allocator.free(level.pixels);
}

const max_mip_threads = 64;

/// How many workers one level uses. A request of zero is one per CPU, and a
/// CPU count of zero is one worker: the row split divides by this count. A
/// request above 64 is capped there, and at the row count. A level under
/// 2^16 texels stays on one thread, done before a thread could start.
fn mipWorkers(requested: usize, texels: usize, rows: usize, cpu_count: usize) usize {
    if (texels < (1 << 16)) return 1;
    const base = if (requested == 0) @max(cpu_count, 1) else requested;
    const wanted = @min(max_mip_threads, base);
    return @max(@min(wanted, rows), 1);
}

/// Rows `y0..y1` of one mip level, averaged from the level below.
const MipRows = struct {
    prev: Image,
    pixels: []Rgba8,
    nw: usize,
    nh: usize,
    space: ColorSpace,

    fn run(job: *const MipRows, y0_row: usize, y1_row: usize) void {
        // Area resampling: the last bin of an odd dimension gets the
        // extra source row/column instead of discarding it. The bin
        // edge is `index * span / bins`; that product does not fit in
        // `usize` once an axis passes 2^32, which a one-row image can.
        for (y0_row..y1_row) |y| {
            const y0 = mulDiv(y, job.prev.height, job.nh);
            const y1 = @max(y0 + 1, mulDiv(y + 1, job.prev.height, job.nh));
            for (0..job.nw) |x| {
                const x0 = mulDiv(x, job.prev.width, job.nw);
                const x1 = @max(x0 + 1, mulDiv(x + 1, job.prev.width, job.nw));
                job.pixels[y * job.nw + x] = averageRegion(job.prev, x0, y0, x1, y1, job.space);
            }
        }
    }
};

/// Build a full mip chain from `source`. Level 0 aliases the source pixels and
/// is not owned; `deinit` frees the levels above it and the level array.
pub fn generateMips(
    allocator: std.mem.Allocator,
    source: Image,
    space: ColorSpace,
) !MipChain {
    return generateMipsThreaded(allocator, source, space, 1);
}

/// `generateMips` with each level's rows split over `thread_count` workers; 0
/// means one per CPU, and a request above 64 is capped there. A CPU count of
/// zero is one worker, so the row split never divides by zero. A texel of a
/// level depends only on the level below, so the chain is the same at every
/// count. A worker that cannot be started has its rows done by the caller
/// instead, so the count is never an error.
pub fn generateMipsThreaded(
    allocator: std.mem.Allocator,
    source: Image,
    space: ColorSpace,
    thread_count: usize,
) !MipChain {
    if (source.width == 0 or source.height == 0) return error.EmptyImage;
    // The constructor's assertion disappears in a release build; check the
    // buffer at the operation that reads it.
    if (source.pixels.len != try pixelCount(source.width, source.height)) return error.LengthMismatch;
    var count: usize = 1;
    var w = source.width;
    var h = source.height;
    while (w > 1 or h > 1) : (count += 1) {
        w = @max(1, w / 2);
        h = @max(1, h / 2);
    }

    const levels = try allocator.alloc(Image, count);
    errdefer allocator.free(levels);
    levels[0] = source;

    const cpu_count = std.Thread.getCpuCount() catch 1;

    var made: usize = 0;
    errdefer freeMipPixels(allocator, levels[1..][0..made]);

    var level: usize = 1;
    while (level < count) : (level += 1) {
        const prev = levels[level - 1];
        const nw = @max(1, prev.width / 2);
        const nh = @max(1, prev.height / 2);
        const pixels = try allocator.alloc(Rgba8, nw * nh);
        errdefer allocator.free(pixels);

        const job: MipRows = .{ .prev = prev, .pixels = pixels, .nw = nw, .nh = nh, .space = space };
        // A small level is done before a thread could start. The count is at
        // least one: a CPU count of zero must not divide the row split.
        const workers = mipWorkers(thread_count, nw * nh, nh, cpu_count);
        var threads: [max_mip_threads]std.Thread = undefined;
        var spawned: usize = 0;
        for (1..workers) |t| {
            threads[spawned] = std.Thread.spawn(.{}, MipRows.run, .{ &job, mulDiv(nh, t, workers), mulDiv(nh, t + 1, workers) }) catch {
                job.run(mulDiv(nh, t, workers), mulDiv(nh, t + 1, workers));
                continue;
            };
            spawned += 1;
        }
        job.run(0, mulDiv(nh, 1, workers));
        for (threads[0..spawned]) |thread| thread.join();

        levels[level] = Image.init(nw, nh, pixels);
        made += 1;
    }

    return .{ .allocator = allocator, .levels = levels };
}

test "block texels repeat the last row and column" {
    // 2x3, so one block whose right column and bottom row are repetitions.
    var pixels: [6]Rgba8 = undefined;
    for (0..6) |i| pixels[i] = .{ @intCast(i), 0, 0, 255 };
    const img = Image.init(2, 3, &pixels);

    const texels = try blockTexels(std.testing.allocator, img);
    defer std.testing.allocator.free(texels);
    try std.testing.expectEqual(@as(usize, 16), texels.len);
    const bytes = std.mem.sliceAsBytes(texels);

    try std.testing.expectEqualSlices(u8, &[_]u8{
        0, 0, 0, 255, 1, 0, 0, 255, 1, 0, 0, 255, 1, 0, 0, 255,
    }, bytes[0..16]);
    try std.testing.expectEqualSlices(u8, &[_]u8{
        2, 0, 0, 255, 3, 0, 0, 255, 3, 0, 0, 255, 3, 0, 0, 255,
    }, bytes[16..32]);
    try std.testing.expectEqualSlices(u8, &[_]u8{
        4, 0, 0, 255, 5, 0, 0, 255, 5, 0, 0, 255, 5, 0, 0, 255,
    }, bytes[32..48]);
    // The fourth row is the third, and the block list is one block.
    try std.testing.expectEqualSlices(u8, bytes[32..48], bytes[48..64]);

    // A 5x1 image is two blocks; the second holds columns 4, 4, 4, 4.
    var row: [5]Rgba8 = undefined;
    for (0..5) |i| row[i] = .{ @intCast(i), 0, 0, 255 };
    const wide = Image.init(5, 1, &row);
    const wide_texels = try blockTexels(std.testing.allocator, wide);
    defer std.testing.allocator.free(wide_texels);
    try std.testing.expectEqual(@as(usize, 32), wide_texels.len);
    try std.testing.expectEqualSlices(u8, &[_]u8{
        4, 0, 0, 255, 4, 0, 0, 255, 4, 0, 0, 255, 4, 0, 0, 255,
    }, std.mem.sliceAsBytes(wide_texels)[64..80]);
    // The first block is the four columns that exist, repeated down the rows.
    try std.testing.expectEqualSlices(u8, &[_]u8{
        0, 0, 0, 255, 1, 0, 0, 255, 2, 0, 0, 255, 3, 0, 0, 255,
    }, std.mem.sliceAsBytes(wide_texels)[0..16]);
}

test "sRGB round trips within one code" {
    for (0..256) |i| {
        const v: u8 = @intCast(i);
        const back = linearToSrgb(srgbToLinear(v));
        try std.testing.expect(@abs(@as(i32, back) - @as(i32, v)) <= 1);
    }
    // The curve is exact at the ends. An off-by-one that the loop above
    // allows would map black to 1 or white to 254.
    try std.testing.expectEqual(@as(u8, 0), linearToSrgb(srgbToLinear(0)));
    try std.testing.expectEqual(@as(u8, 255), linearToSrgb(srgbToLinear(255)));
}

test "sRGB black and white average to linear mid-grey, not 128" {
    const black = [4]u8{ 0, 0, 0, 255 };
    const white = [4]u8{ 255, 255, 255, 255 };
    const grey = average4(black, white, white, black, .srgb);
    // All three colour channels take the same linear-light mean. Checking
    // red alone still passes if green and blue stay at the linear code 128.
    try std.testing.expectEqual(Rgba8{ 188, 188, 188, 255 }, grey);
}

test "linear data averages as stored" {
    const black = [4]u8{ 0, 0, 0, 0 };
    const white = [4]u8{ 255, 255, 255, 255 };
    const grey = average4(black, white, white, black, .linear);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 128, 128, 128, 128 }, &grey);
}

test "a full mip chain halves down to 1x1 and keeps alpha in linear light" {
    const allocator = std.testing.allocator;
    const pixels = try allocator.alloc(Rgba8, 5 * 5);
    defer allocator.free(pixels);
    for (pixels, 0..) |*p, i| p.* = .{ 255, 0, 0, @intCast((i * 11) % 256) };

    const chain = try generateMips(allocator, Image.init(5, 5, pixels), .srgb);
    defer chain.deinit();

    try std.testing.expectEqual(@as(usize, 3), chain.levels.len);
    try std.testing.expectEqual(@as(usize, 2), chain.levels[1].width);
    try std.testing.expectEqual(@as(usize, 2), chain.levels[1].height);
    try std.testing.expectEqual(@as(usize, 1), chain.levels[2].width);
    try std.testing.expectEqual(@as(usize, 1), chain.levels[2].height);
    try std.testing.expectEqual(@as(u8, 255), chain.levels[2].at(0, 0)[0]);
    try std.testing.expectEqual(@as(u8, 0), chain.levels[2].at(0, 0)[1]);
    try std.testing.expectEqual(@as(u8, 0), chain.levels[2].at(0, 0)[2]);
    // Alpha stays a linear average, including the odd 5-wide remainder. The
    // 2x2 level's four bins are 33, 61, 171 and 170; the 1x1 level is their
    // rounded mean, 109. Passing alpha through the sRGB curve is not these
    // bytes, and dropping the last row or column changes the bins.
    try std.testing.expectEqual(@as(u8, 33), chain.levels[1].at(0, 0)[3]);
    try std.testing.expectEqual(@as(u8, 61), chain.levels[1].at(1, 0)[3]);
    try std.testing.expectEqual(@as(u8, 171), chain.levels[1].at(0, 1)[3]);
    try std.testing.expectEqual(@as(u8, 170), chain.levels[1].at(1, 1)[3]);
    try std.testing.expectEqual(@as(u8, 109), chain.levels[2].at(0, 0)[3]);
}

test "mip generation rejects an empty image" {
    const empty: [0]Rgba8 = .{};
    try std.testing.expectError(error.EmptyImage, generateMips(std.testing.allocator, Image.init(0, 0, &empty), .linear));
    try std.testing.expectError(error.EmptyImage, generateMips(std.testing.allocator, Image.init(0, 2, &empty), .linear));
    try std.testing.expectError(error.EmptyImage, generateMips(std.testing.allocator, Image.init(2, 0, &empty), .linear));
}

test "mip generation rejects a pixel count that does not match" {
    var pixels = [_]Rgba8{.{ 0, 0, 0, 255 }};
    const bad = Image{ .width = 2, .height = 2, .pixels = &pixels };
    try std.testing.expectError(error.LengthMismatch, generateMips(std.testing.allocator, bad, .linear));
    try std.testing.expectError(error.LengthMismatch, blockTexels(std.testing.allocator, bad));
}

test "block texels reject a grid whose texel count does not fit" {
    const empty: [0]Rgba8 = .{};
    const huge = Image{ .width = std.math.maxInt(usize) - 1, .height = std.math.maxInt(usize) - 1, .pixels = &empty };
    try std.testing.expectError(error.LengthMismatch, blockTexels(std.testing.allocator, huge));
    const wide = Image{ .width = std.math.maxInt(usize), .height = 1, .pixels = &empty };
    try std.testing.expectError(error.LengthMismatch, blockTexels(std.testing.allocator, wide));
}

test "a 1x1 image has one level" {
    const allocator = std.testing.allocator;
    const pixels = try allocator.alloc(Rgba8, 1);
    defer allocator.free(pixels);
    pixels[0] = .{ 1, 2, 3, 4 };
    const chain = try generateMips(allocator, Image.init(1, 1, pixels), .linear);
    defer chain.deinit();
    try std.testing.expectEqual(@as(usize, 1), chain.levels.len);
    // Level 0 is this image. A one-long chain of a blank texel still has one level.
    try std.testing.expectEqual(pixels[0], chain.levels[0].at(0, 0));
}

test "a wide mip axis keeps its last column without overflowing" {
    // (2^32) * (2^33) does not fit in `usize`. That is the last bin edge of a
    // 2^33-wide level, which `generateMips` builds for a one-row image.
    const width: usize = 1 << 33;
    const bins = width / 2;
    const x = bins - 1;
    const x0 = mulDiv(x, width, bins);
    const x1 = @max(x0 + 1, mulDiv(x + 1, width, bins));
    try std.testing.expectEqual(width - 2, x0);
    try std.testing.expectEqual(width, x1);

    // A one-bin axis still covers the whole source, including the odd tail.
    try std.testing.expectEqual(@as(usize, 0), mulDiv(0, 3, 1));
    try std.testing.expectEqual(@as(usize, 3), mulDiv(1, 3, 1));
}

test "odd dimensions keep their last row and column in the mip" {
    const allocator = std.testing.allocator;
    const pixels = try allocator.alloc(Rgba8, 3);
    defer allocator.free(pixels);
    pixels[0] = .{ 0, 0, 0, 255 };
    pixels[1] = .{ 0, 0, 0, 255 };
    pixels[2] = .{ 255, 255, 255, 255 };

    const linear_chain = try generateMips(allocator, Image.init(3, 1, pixels), .linear);
    defer linear_chain.deinit();
    try std.testing.expectEqual(@as(usize, 2), linear_chain.levels.len);
    // Each of the three source texels has equal coverage; a dropped last
    // column would give 0 here. The source is grey, so green and blue are
    // the same average; a channel the loop skipped stays uninitialised.
    try std.testing.expectEqual(Rgba8{ 85, 85, 85, 255 }, linear_chain.levels[1].at(0, 0));

    const srgb_chain = try generateMips(allocator, Image.init(3, 1, pixels), .srgb);
    defer srgb_chain.deinit();
    // linearToSrgb of the mean of {0, 0, 255} is 156. Any code above 128
    // still passes a linear-light average that is merely brighter than 128.
    try std.testing.expectEqual(Rgba8{ 156, 156, 156, 255 }, srgb_chain.levels[1].at(0, 0));

    // The same for a trailing row.
    const column = try allocator.alloc(Rgba8, 3);
    defer allocator.free(column);
    column[0] = .{ 0, 0, 0, 255 };
    column[1] = .{ 0, 0, 0, 255 };
    column[2] = .{ 255, 255, 255, 255 };
    const vertical = try generateMips(allocator, Image.init(1, 3, column), .linear);
    defer vertical.deinit();
    try std.testing.expectEqual(Rgba8{ 85, 85, 85, 255 }, vertical.levels[1].at(0, 0));
}

test "alpha comes from the mask's green channel over the top-left overlap" {
    // A 3x2 source whose alpha starts at 255 everywhere, and a 2x1 mask whose
    // green differs from its red and blue: only green may land in the alpha.
    var source = [_]Rgba8{
        .{ 1, 1, 1, 255 }, .{ 2, 2, 2, 255 }, .{ 3, 3, 3, 255 },
        .{ 4, 4, 4, 255 }, .{ 5, 5, 5, 255 }, .{ 6, 6, 6, 255 },
    };
    var mask = [_]Rgba8{
        .{ 0xAA, 0x11, 0xBB, 0xFF }, .{ 0xCC, 0x22, 0xDD, 0xFF },
    };
    const covered = try applyAlphaFrom(Image.init(3, 2, &source), Image.init(2, 1, &mask));
    try std.testing.expectEqual(@as(usize, 2), covered.width);
    try std.testing.expectEqual(@as(usize, 1), covered.height);

    try std.testing.expectEqualSlices(Rgba8, &[_]Rgba8{
        .{ 1, 1, 1, 0x11 }, .{ 2, 2, 2, 0x22 }, .{ 3, 3, 3, 255 },
        .{ 4, 4, 4, 255 },  .{ 5, 5, 5, 255 },  .{ 6, 6, 6, 255 },
    }, &source);

    // A larger mask is cut at the source's edges, and its off-image texels
    // contribute nothing.
    var small = [_]Rgba8{ .{ 9, 9, 9, 0 }, .{ 9, 9, 9, 0 } };
    var wide = [_]Rgba8{
        .{ 0, 0x31, 0, 0 }, .{ 0, 0x32, 0, 0 }, .{ 0, 0x33, 0, 0 },
        .{ 0, 0x41, 0, 0 }, .{ 0, 0x42, 0, 0 }, .{ 0, 0x43, 0, 0 },
    };
    const overlap = try applyAlphaFrom(Image.init(2, 1, &small), Image.init(3, 2, &wide));
    // The overlap is the source, not the mask, and only green moves. Copying
    // the mask's red, or its second row, still leaves these two alphas.
    try std.testing.expectEqual(@as(usize, 2), overlap.width);
    try std.testing.expectEqual(@as(usize, 1), overlap.height);
    try std.testing.expectEqual(Rgba8{ 9, 9, 9, 0x31 }, small[0]);
    try std.testing.expectEqual(Rgba8{ 9, 9, 9, 0x32 }, small[1]);

    // Both buffers are checked against their dimensions.
    var one = [_]Rgba8{.{ 0, 0, 0, 0 }};
    try std.testing.expectError(error.LengthMismatch, applyAlphaFrom(Image{ .width = 2, .height = 2, .pixels = &one }, Image.init(1, 1, &one)));
    try std.testing.expectError(error.LengthMismatch, applyAlphaFrom(Image.init(1, 1, &one), Image{ .width = 2, .height = 2, .pixels = &one }));
}

test "zero-width images skip empty rows" {
    const tall = Image.init(0, std.math.maxInt(usize) - 3, &.{});
    const covered = try applyAlphaFrom(tall, tall);
    try std.testing.expectEqual(tall.width, covered.width);
    try std.testing.expectEqual(tall.height, covered.height);

    const texels = try blockTexels(std.testing.allocator, tall);
    defer std.testing.allocator.free(texels);
    try std.testing.expectEqual(@as(usize, 0), texels.len);
}

test "a mip bin edge on a wide image does not overflow" {
    // 2^33 by 2^30 texels fits in `usize`. Halving the long axis asks for
    // `(2^32) * (2^33)`, which does not, and the last bin must still end on
    // the source edge.
    const src: usize = 1 << 33;
    const dst: usize = 1 << 32;
    try std.testing.expectEqual(@as(usize, 0), mulDiv(0, src, dst));
    try std.testing.expectEqual(src - 2, mulDiv(dst - 1, src, dst));
    try std.testing.expectEqual(src, mulDiv(dst, src, dst));
    // A one-texel-wide chain has `2^63 - 1` rows. Sharing them across four
    // workers multiplies by the worker index first.
    const rows: usize = (@as(usize, 1) << 63) - 1;
    try std.testing.expectEqual(rows / 4, mulDiv(rows, 1, 4));
    try std.testing.expectEqual(rows, mulDiv(rows, 4, 4));
}

test "a descriptor whose dimensions overflow usize is rejected, not trapped" {
    // A directly built image can hold any dimensions; the product must be
    // checked, because `width * height` wraps and a trapping multiply aborts
    // before the error the helper promises.
    const empty: [0]Rgba8 = .{};
    const huge = Image{ .width = std.math.maxInt(usize), .height = 2, .pixels = &empty };
    try std.testing.expectError(error.LengthMismatch, generateMips(std.testing.allocator, huge, .linear));

    var buffer: [1]Rgba8 = .{.{ 0, 0, 0, 255 }};
    try std.testing.expectError(error.LengthMismatch, flipVertically(&buffer, std.math.maxInt(usize), 2));
    try std.testing.expectError(error.LengthMismatch, applyAlphaFrom(huge, Image.init(1, 1, &buffer)));
    try std.testing.expectError(error.LengthMismatch, applyAlphaFrom(Image.init(1, 1, &buffer), huge));
    try std.testing.expectError(error.LengthMismatch, blockTexels(std.testing.allocator, huge));
    // The product fits, so the length check passes, and `width + 3` does not.
    const wide_len = std.math.maxInt(usize) - 2;
    const wide_pixels = @as([*]Rgba8, @ptrFromInt(64))[0..wide_len];
    const wide = Image{ .width = wide_len, .height = 1, .pixels = wide_pixels };
    try std.testing.expectError(error.LengthMismatch, blockTexels(std.testing.allocator, wide));
    const empty_block = extractBlock(Image.init(0, 0, &empty), 0, 0);
    try std.testing.expectEqual(@as(u8, 0), empty_block[0][0]);
    const edge = Image.init(1, 1, &buffer);
    try std.testing.expectEqual(edge.at(0, 0), extractBlock(edge, std.math.maxInt(usize), std.math.maxInt(usize))[0]);
}

test "flipping a vertical gradient reverses its rows" {
    const width = 2;
    const height = 3;
    var pixels = [_]Rgba8{
        .{ 0, 0, 0, 255 }, .{ 1, 0, 0, 255 },
        .{ 2, 0, 0, 255 }, .{ 3, 0, 0, 255 },
        .{ 4, 0, 0, 255 }, .{ 5, 0, 0, 255 },
    };
    flipVertically(&pixels, width, height) catch unreachable;
    try std.testing.expectEqualSlices(Rgba8, &[_]Rgba8{
        .{ 4, 0, 0, 255 }, .{ 5, 0, 0, 255 },
        .{ 2, 0, 0, 255 }, .{ 3, 0, 0, 255 },
        .{ 0, 0, 0, 255 }, .{ 1, 0, 0, 255 },
    }, &pixels);

    // One row, and one column, are their own mirror; an empty image is a
    // no-op rather than a wrap.
    var row = [_]Rgba8{ .{ 7, 0, 0, 255 }, .{ 8, 0, 0, 255 } };
    flipVertically(&row, 2, 1) catch unreachable;
    try std.testing.expectEqual(@as(u8, 7), row[0][0]);
    try flipVertically(&[_]Rgba8{}, 0, 0);
    try std.testing.expectError(error.LengthMismatch, flipVertically(&row, 3, 1));
    try std.testing.expectError(error.LengthMismatch, flipVertically(&row, 1, 3));
}

test "mip generation reclaims fixed-buffer storage on success and failure" {
    var pixels: [8 * 8]Rgba8 = @splat(.{ 0, 0, 0, 255 });
    const source = Image.init(8, 8, &pixels);
    const capacity = 4 * @sizeOf(Image) + (16 + 4 + 1) * @sizeOf(Rgba8);
    var scratch: [capacity]u8 align(@alignOf(Image)) = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&scratch);

    for (0..2) |_| {
        const chain = try generateMips(fixed.allocator(), source, .linear);
        chain.deinit();
    }
    try std.testing.expectEqual(@as(usize, 0), fixed.end_index);

    // The level table and the first two generated levels fit. The 1x1 level
    // fails, so both completed levels and the table must be reclaimed.
    var short = std.heap.FixedBufferAllocator.init(scratch[0 .. scratch.len - @sizeOf(Rgba8)]);
    try std.testing.expectError(error.OutOfMemory, generateMips(short.allocator(), source, .linear));
    try std.testing.expectEqual(@as(usize, 0), short.end_index);
}

test "an allocation failure while building mips is returned, not leaked" {
    const Harness = struct {
        fn run(allocator: std.mem.Allocator) !void {
            const pixels = try allocator.alloc(Rgba8, 16 * 16);
            defer allocator.free(pixels);
            for (pixels, 0..) |*pixel, i| pixel.* = .{ @truncate(i), @truncate(i * 5), @truncate(i * 9), 255 };
            const chain = try generateMips(allocator, Image.init(16, 16, pixels), .srgb);
            defer chain.deinit();
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Harness.run, .{});
}

test "the sRGB table matches the transfer formula within floating-point precision" {
    // The compile-time table defines the conversion. The runtime power can
    // round differently on different targets.
    for (0..256) |v| {
        var runtime_v: u8 = @intCast(v);
        _ = &runtime_v;
        try std.testing.expectApproxEqRel(srgbToLinearExact(runtime_v), srgb_to_linear[v], 4 * std.math.floatEps(f32));
    }
}

test "a mip level does not divide its rows by a zero cpu count" {
    // The encoders floor a CPU count of zero to one worker. The same count
    // is the divisor of the row split, so zero has to come back as one.
    const big = 1 << 16;
    try std.testing.expectEqual(@as(usize, 1), mipWorkers(0, big, 257, 0));
    try std.testing.expectEqual(@as(usize, 4), mipWorkers(0, big, 257, 4));
    try std.testing.expectEqual(@as(usize, 64), mipWorkers(0, big, 1000, 128));
    try std.testing.expectEqual(@as(usize, 64), mipWorkers(1000, big, 1000, 4));
    try std.testing.expectEqual(@as(usize, 3), mipWorkers(8, big, 3, 4));
    // Below the texel threshold the level stays on one thread.
    try std.testing.expectEqual(@as(usize, 1), mipWorkers(8, big - 1, 257, 4));
}

test "a mip chain is the same at every thread count" {
    // The first generated level has to meet the texel threshold in
    // `generateMipsThreaded` (below it the level stays on one thread, and
    // this would compare that path with itself). 513x515 is odd in both
    // dimensions and halves to 256x257, which is past the threshold, and
    // 257 rows do not divide evenly across the worker counts below.
    const w: usize = 513;
    const h: usize = 515;
    const first_w: usize = w / 2;
    const first_h: usize = h / 2;
    try std.testing.expect(first_w * first_h >= (@as(usize, 1) << 16));
    try std.testing.expect(first_h > 1);
    const pixels = try std.testing.allocator.alloc(Rgba8, w * h);
    defer std.testing.allocator.free(pixels);
    var state: u32 = 12345;
    for (pixels) |*pixel| {
        state = state *% 1664525 +% 1013904223;
        pixel.* = @bitCast(state);
    }
    const source = Image.init(w, h, pixels);
    for ([_]ColorSpace{ .srgb, .linear }) |space| {
        const one = try generateMips(std.testing.allocator, source, space);
        defer one.deinit();
        // Reference traversal calculates both bounds for each output texel.
        for (one.levels[0 .. one.levels.len - 1], one.levels[1..]) |prev, level| {
            for (0..level.height) |y| {
                for (0..level.width) |x| {
                    const x0 = mulDiv(x, prev.width, level.width);
                    const x1 = @max(x0 + 1, mulDiv(x + 1, prev.width, level.width));
                    const y0 = mulDiv(y, prev.height, level.height);
                    const y1 = @max(y0 + 1, mulDiv(y + 1, prev.height, level.height));
                    const expected = averageRegion(prev, x0, y0, x1, y1, space);
                    try std.testing.expectEqual(expected, level.at(x, y));
                }
            }
        }
        for ([_]usize{ 0, 2, 5, 1000 }) |threads| {
            // A requested count above one has to split the first level.
            // `0` follows the CPU count and may be a single worker.
            if (threads != 0) {
                const wanted = @min(max_mip_threads, threads);
                try std.testing.expect(@min(wanted, first_h) > 1);
            }
            const many = try generateMipsThreaded(std.testing.allocator, source, space, threads);
            defer many.deinit();
            try std.testing.expectEqual(one.levels.len, many.levels.len);
            for (one.levels, many.levels) |a, b| {
                try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(a.pixels), std.mem.sliceAsBytes(b.pixels));
            }
        }
    }
}
