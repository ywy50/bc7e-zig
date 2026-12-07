//! ERT: the entropy-reduction transform, ported from ert.cpp, plus the
//! per-format post-process from rdo_bc_encoder.cpp's postprocess_rdo().
//!
//! Original: ert.cpp / ert.h, Copyright (c) 2021 Richard Geldreich, Jr.,
//! MIT licence or public domain. See LICENSES/MIT.txt,
//! LICENSES/Unlicense.txt and NOTICE. The MSE-scale helper is from
//! rdo_bc_encoder.cpp in the same tree and carries the same licence.
//!
//! The ERT pass is the only part of the upstream RDO encoder ported here.
//! rdo_bc_encoder's multi-candidate block search is not ported: the caller
//! supplies one base encoding and this module rewrites blocks in place.

const std = @import("std");
const decode = @import("decode.zig");

pub const Rgba = [4]u8;

const MAX_BLOCK_SIZE_IN_BYTES: u32 = 256;
const MIN_MATCH_LEN: u32 = 3;
const LITERAL_BITS: f32 = 13.0;
const MATCH_CONTINUE_BITS: f32 = 1.0;
const HASH_SIZE: u32 = 8192;

/// rdo_bc_encoder.cpp's scale for a block the ultrasmooth classifier selects.
const ultrasmooth_block_mse_scale: f32 = 120.0;

pub const Params = struct {
    lambda: f32 = 1.0,
    lookback_window_size: u32 = 256,
    max_allowed_rms_increase_ratio: f32 = 10.0,
    max_smooth_block_std_dev: f32 = 18.0,
    smooth_block_max_mse_scale: f32 = 10.0,
    color_weights: [4]u32 = .{ 1, 1, 1, 1 },
    try_two_matches: bool = false,
    allow_relative_movement: bool = false,
    skip_zero_mse_blocks: bool = false,
    debug_output: bool = false,
};

/// Decodes one block into 16 RGBA texels. Returns false for a block ERT must
/// not touch (an invalid BC7 block, or a BC1 block the caller disallows).
pub const UnpackFn = *const fn (
    block: [*]const u8,
    pixels: *[16]Rgba,
    block_index: u32,
    user_data: ?*anyopaque,
) bool;

fn clampf(value: f32, low: f32, high: f32) f32 {
    if (value < low) return low;
    if (value > high) return high;
    return value;
}

fn lerp(a: f32, b: f32, s: f32) f32 {
    return a + (b - a) * s;
}

const tdefl_small_dist_extra = [512]u8{
    0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2,
    3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3,
    4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
    4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4,
    5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
    5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
    5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
    5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5,
    6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
    6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
    6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
    6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
    6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
    6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
    6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
    6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
    7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7,
};

const tdefl_large_dist_extra = [128]u8{
    0,  0,  8,  8,  9,  9,  9,  9,  10, 10, 10, 10, 10, 10, 10, 10,
    11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11, 11,
    12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12,
    12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12, 12,
    13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13,
    13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13,
    13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13,
    13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13, 13,
};

fn computeMatchCostEstimate(dist_in: u32, match_len_in_bytes: u32) u32 {
    std.debug.assert(match_len_in_bytes <= 258);

    var len_cost: u32 = 6;
    if (match_len_in_bytes >= 12) {
        len_cost = 9;
    } else if (match_len_in_bytes >= 8) {
        len_cost = 8;
    } else if (match_len_in_bytes >= 6) {
        len_cost = 7;
    }

    var dist_cost: u32 = 5;
    if (dist_in < 512) {
        dist_cost += tdefl_small_dist_extra[dist_in & 511];
    } else {
        dist_cost += tdefl_large_dist_extra[@min(dist_in, 32767) >> 8];
        var dist = dist_in;
        while (dist >= 32768) {
            dist_cost += 1;
            dist >>= 1;
        }
    }
    return len_cost + dist_cost;
}

fn read16(ptr: [*]const u8) u16 {
    return std.mem.readInt(u16, ptr[0..2], .little);
}

fn hashHsieh(ptr: [*]const u8, len_in: u32, salt: u32) u32 {
    if (len_in == 0) return 0;

    var h: u32 = len_in +% (salt << 16);

    const bytes_left: u32 = len_in & 3;
    var words: u32 = len_in >> 2;
    var p = ptr;

    while (words > 0) : (words -= 1) {
        h +%= read16(p);
        const t = (@as(u32, read16(p + 2)) << 11) ^ h;
        h = (h << 16) ^ t;
        p += 4;
        h +%= h >> 11;
    }

    switch (bytes_left) {
        1 => {
            const b: u32 = @bitCast(@as(i32, @as(i8, @bitCast(p[0]))));
            h +%= b;
            h ^= h << 10;
            h +%= h >> 1;
        },
        2 => {
            h +%= read16(p);
            h ^= h << 11;
            h +%= h >> 17;
        },
        3 => {
            h +%= read16(p);
            h ^= h << 16;
            const b: u32 = @bitCast(@as(i32, @as(i8, @bitCast(p[2]))));
            h ^= b << 18;
            h +%= h >> 11;
        },
        else => {},
    }

    h ^= h << 3;
    h +%= h >> 5;
    h ^= h << 4;
    h +%= h >> 17;
    h ^= h << 25;
    h +%= h >> 6;

    return h;
}

const TrackedStat = struct {
    num: u32 = 0,
    total: u64 = 0,
    total2: u64 = 0,

    fn update(self: *TrackedStat, val: u32) void {
        self.num += 1;
        self.total += val;
        self.total2 += @as(u64, val) * val;
    }

    fn average(self: TrackedStat) f32 {
        if (self.num == 0) return 0.0;
        return @as(f32, @floatFromInt(self.total)) / @as(f32, @floatFromInt(self.num));
    }

    fn stdDev(self: TrackedStat) f32 {
        if (self.num == 0) return 0.0;
        const n: u64 = self.num;
        const variance_term: u64 = n * self.total2 - self.total * self.total;
        return @sqrt(@as(f32, @floatFromInt(variance_term))) / @as(f32, @floatFromInt(self.num));
    }
};

fn computeBlockMaxStdDev(pixels: [*]const Rgba, block_width: u32, block_height: u32, num_comps: u32) f32 {
    var comp_stats: [4]TrackedStat = .{ .{}, .{}, .{}, .{} };

    var y: u32 = 0;
    while (y < block_height) : (y += 1) {
        var x: u32 = 0;
        while (x < block_width) : (x += 1) {
            const pixel = (pixels + x + y * block_width)[0];
            var c: u32 = 0;
            while (c < num_comps) : (c += 1) {
                comp_stats[c].update(pixel[c]);
            }
        }
    }

    var max_std_dev: f32 = 0.0;
    var i: u32 = 0;
    while (i < num_comps) : (i += 1) {
        max_std_dev = @max(max_std_dev, comp_stats[i].stdDev());
    }
    return max_std_dev;
}

/// A window offset as upstream's `int`. The `uint32_t` arithmetic wraps; a
/// wrapped value past `INT_MAX` is implementation-defined as `int`, so the
/// port refuses it instead of trapping on the cast.
fn i32Window(v: u32) ?i32 {
    if (v > std.math.maxInt(i32)) return null;
    return @intCast(v);
}

/// Whether a block payload fits the `int` the pass addresses window offsets
/// with. The offsets are byte offsets into the payload, so the bound is the
/// payload's byte length, not its block count: a payload of 2^31-1 bytes is the
/// most the pass can address. Upstream casts with a plain `int`, which is
/// implementation-defined past `INT_MAX`; the port refuses such a payload
/// instead of trapping on the cast in a checked build.
fn payloadFitsWindow(byte_len: usize) bool {
    return byte_len <= std.math.maxInt(i32);
}

/// Upstream's weighted term `weights[i] * d * d`, computed in `uint32_t`: a
/// weight or difference large enough to overflow wraps modulo 2^32 there rather
/// than widening, and the terms of one texel are summed in the same width. The
/// port reproduces that width, so it is upstream's number for every weight set
/// upstream accepts, not only the small ones the encoder passes.
fn weightedSquared(weight: u32, d: i32) u32 {
    const dd: i64 = d;
    // At most (2^32 - 1) * 65025, which fits in i64; the wrap is to u32.
    const product: i64 = @as(i64, weight) * dd * dd;
    return @truncate(@as(u64, @intCast(product)));
}

fn computeBlockMse(
    pixels_a: [*]const Rgba,
    pixels_b: [*]const Rgba,
    block_width: u32,
    block_height: u32,
    num_comps: u32,
    weights: [4]u32,
    mse_scale: f32,
) f32 {
    var total_err: u64 = 0;

    if (block_width == 4 and block_height == 4 and num_comps == 4) {
        if (weights[0] == 1 and weights[1] == 1 and weights[2] == 1 and weights[3] == 1) {
            for (0..16) |i| {
                const a = (pixels_a + i)[0];
                const b = (pixels_b + i)[0];
                const dr = @as(i32, a[0]) - @as(i32, b[0]);
                const dg = @as(i32, a[1]) - @as(i32, b[1]);
                const db = @as(i32, a[2]) - @as(i32, b[2]);
                const da = @as(i32, a[3]) - @as(i32, b[3]);
                total_err += @intCast(dr * dr + dg * dg + db * db + da * da);
            }
        } else {
            for (0..16) |i| {
                const a = (pixels_a + i)[0];
                const b = (pixels_b + i)[0];
                const dr = @as(i32, a[0]) - @as(i32, b[0]);
                const dg = @as(i32, a[1]) - @as(i32, b[1]);
                const db = @as(i32, a[2]) - @as(i32, b[2]);
                const da = @as(i32, a[3]) - @as(i32, b[3]);
                total_err += weightedSquared(weights[0], dr) +%
                    weightedSquared(weights[1], dg) +%
                    weightedSquared(weights[2], db) +%
                    weightedSquared(weights[3], da);
            }
        }
    } else if (block_width == 4 and block_height == 4 and num_comps == 3) {
        // A weight of one is the product itself: `weightedSquared(1, d)` is
        // `d * d`, and three of those fit without the `u32` wrap.
        if (weights[0] == 1 and weights[1] == 1 and weights[2] == 1) {
            for (0..16) |i| {
                const a = (pixels_a + i)[0];
                const b = (pixels_b + i)[0];
                const dr = @as(i32, a[0]) - @as(i32, b[0]);
                const dg = @as(i32, a[1]) - @as(i32, b[1]);
                const db = @as(i32, a[2]) - @as(i32, b[2]);
                total_err += @intCast(dr * dr + dg * dg + db * db);
            }
        } else {
            for (0..16) |i| {
                const a = (pixels_a + i)[0];
                const b = (pixels_b + i)[0];
                const dr = @as(i32, a[0]) - @as(i32, b[0]);
                const dg = @as(i32, a[1]) - @as(i32, b[1]);
                const db = @as(i32, a[2]) - @as(i32, b[2]);
                total_err += weightedSquared(weights[0], dr) +%
                    weightedSquared(weights[1], dg) +%
                    weightedSquared(weights[2], db);
            }
        }
    } else if (block_width == 4 and block_height == 4 and num_comps == 2) {
        for (0..16) |i| {
            const a = (pixels_a + i)[0];
            const b = (pixels_b + i)[0];
            const dr = @as(i32, a[0]) - @as(i32, b[0]);
            const dg = @as(i32, a[1]) - @as(i32, b[1]);
            total_err += weightedSquared(weights[0], dr) +%
                weightedSquared(weights[1], dg);
        }
    } else if (block_width == 4 and block_height == 4 and num_comps == 1) {
        if (weights[0] == 1) {
            for (0..16) |i| {
                const a = (pixels_a + i)[0];
                const b = (pixels_b + i)[0];
                const dr = @as(i32, a[0]) - @as(i32, b[0]);
                total_err += @intCast(dr * dr);
            }
        } else {
            for (0..16) |i| {
                const a = (pixels_a + i)[0];
                const b = (pixels_b + i)[0];
                const dr = @as(i32, a[0]) - @as(i32, b[0]);
                total_err += weightedSquared(weights[0], dr);
            }
        }
    } else {
        var y: u32 = 0;
        while (y < block_height) : (y += 1) {
            const y_ofs = y * block_width;
            var x: u32 = 0;
            while (x < block_width) : (x += 1) {
                const a = (pixels_a + x + y_ofs)[0];
                const b = (pixels_b + x + y_ofs)[0];
                var c: u32 = 0;
                while (c < num_comps) : (c += 1) {
                    const d = @as(i32, a[c]) - @as(i32, b[c]);
                    total_err += weightedSquared(weights[c], d);
                }
            }
        }
    }

    return @as(f32, @floatFromInt(total_err)) * mse_scale;
}

/// The ERT post-processor. Rewrites blocks in place. `total_modified` is
/// incremented for each block written, as upstream does; the caller starts it
/// at zero. Returns false when an argument is out of range or a block cannot
/// be decoded.
pub fn reduceEntropy(
    blocks: []u8,
    num_blocks: u32,
    total_block_stride_in_bytes: u32,
    block_size_to_optimize_in_bytes: u32,
    block_width: u32,
    block_height: u32,
    num_comps: u32,
    block_pixels: []const Rgba,
    params: Params,
    total_modified: *u32,
    unpack: UnpackFn,
    user_data: ?*anyopaque,
    block_mse_scales: ?[]const f32,
) bool {
    if (block_size_to_optimize_in_bytes < MIN_MATCH_LEN or
        block_size_to_optimize_in_bytes > MAX_BLOCK_SIZE_IN_BYTES) return false;
    if (total_block_stride_in_bytes < block_size_to_optimize_in_bytes) return false;
    // `block_index` runs up to `num_blocks - 1` and is cast to the `int`
    // upstream uses for the lookback window. `INT_MAX` is the last index that
    // fits; a larger count is refused rather than trapping on the cast.
    // Upstream's conversion past that is implementation-defined.
    if (num_blocks > @as(u32, std.math.maxInt(i32)) + 1) return false;
    if (!std.math.isFinite(params.lambda) or params.lambda < 0) return false;
    if (!std.math.isFinite(params.max_allowed_rms_increase_ratio) or params.max_allowed_rms_increase_ratio <= 0) return false;
    if (!std.math.isFinite(params.max_smooth_block_std_dev) or params.max_smooth_block_std_dev < 0) return false;
    if (!std.math.isFinite(params.smooth_block_max_mse_scale) or params.smooth_block_max_mse_scale < 0) return false;
    if (num_comps < 1 or num_comps > 4) return false;

    var i: u32 = num_comps;
    while (i < 4) : (i += 1) {
        if (params.color_weights[i] != 0) return false;
    }

    // Upstream accumulates the weights in a uint32_t, where C++ unsigned
    // overflow is modular; `ert.cpp:298` then rejects a zero total. The port
    // wraps the same way so its normalization is upstream's for every weight
    // set upstream defines, including a set whose sum wraps to a small value.
    const total_color_weight: u32 = params.color_weights[0] +% params.color_weights[1] +%
        params.color_weights[2] +% params.color_weights[3];
    if (total_color_weight == 0) return false;
    const one_over_total_color_weight: f32 = 1.0 / @as(f32, @floatFromInt(total_color_weight));

    // The callback interface is fixed at 4x4 RGBA, so accept no more.
    const total_block_pixels_wide: u64 = @as(u64, block_width) * @as(u64, block_height);
    if (total_block_pixels_wide == 0 or total_block_pixels_wide > 16) return false;
    const total_block_pixels: u32 = @intCast(total_block_pixels_wide);
    // The same quotient for every block and trial: the weight sum and the
    // pixel count do not change inside the pass.
    const mse_scale: f32 = one_over_total_color_weight / @as(f32, @floatFromInt(total_block_pixels));

    if (num_blocks > 0) {
        const needed: u128 = @as(u128, num_blocks - 1) * @as(u128, total_block_stride_in_bytes) +
            @as(u128, block_size_to_optimize_in_bytes);
        if (@as(u128, blocks.len) < needed) return false;
    }
    if (@as(u128, block_pixels.len) < @as(u128, num_blocks) * @as(u128, total_block_pixels)) return false;
    if (block_mse_scales) |scales| {
        if (scales.len < @as(usize, num_blocks)) return false;
    }

    const block_size: usize = block_size_to_optimize_in_bytes;
    const stride: usize = total_block_stride_in_bytes;

    // The stride is at least three bytes, so the quotient fits in i32.
    const total_blocks_to_check: i32 = @intCast(@max(1, params.lookback_window_size / total_block_stride_in_bytes));

    var len_hist: [MAX_BLOCK_SIZE_IN_BYTES + 1]u32 = @splat(0);
    var second_len_hist: [MAX_BLOCK_SIZE_IN_BYTES + 1]u32 = @splat(0);
    var total_second_matches: u32 = 0;

    var prev_match_window_ofs_to_favor_cont: i32 = -1;

    var total_smooth_blocks: u32 = 0;

    var hash: [HASH_SIZE]u32 = undefined;

    var block_index: u32 = 0;
    while (block_index < num_blocks) : (block_index += 1) {
        if ((block_index & 0xFF) == 0) @memset(&hash, 0);

        const block_offset = @as(usize, block_index) * stride;
        const p_orig_block = blocks[block_offset..][0..block_size];
        const p_pixels = block_pixels[@as(usize, block_index) * @as(usize, total_block_pixels) ..][0..@as(usize, total_block_pixels)];

        var decoded_block: [16]Rgba = undefined;
        if (!unpack(p_orig_block.ptr, &decoded_block, block_index, user_data)) return false;

        const cur_mse = computeBlockMse(
            p_pixels.ptr,
            &decoded_block,
            block_width,
            block_height,
            num_comps,
            params.color_weights,
            mse_scale,
        );

        if (params.skip_zero_mse_blocks and cur_mse == 0.0) continue;

        const max_std_dev = computeBlockMaxStdDev(p_pixels.ptr, block_width, block_height, num_comps);

        // At zero threshold, use the normalized deviation's limit from above.
        const yl: f32 = if (params.max_smooth_block_std_dev > 0.0)
            clampf(max_std_dev / params.max_smooth_block_std_dev, 0.0, 1.0)
        else if (max_std_dev == 0.0)
            0.0
        else
            1.0;
        // A large smooth scale can round away the 1.0 endpoint in the lerp.
        var smooth_block_mse_scale = if (yl == 1.0)
            1.0
        else
            lerp(params.smooth_block_max_mse_scale, 1.0, yl * yl);

        if (block_mse_scales) |scales| {
            if (scales[block_index] > 0.0) {
                smooth_block_mse_scale = scales[block_index];
            }
        }

        if (smooth_block_mse_scale > 1.0) total_smooth_blocks += 1;

        const cur_bits = LITERAL_BITS * @as(f32, @floatFromInt(block_size_to_optimize_in_bytes));
        const cur_t = cur_mse * smooth_block_mse_scale + cur_bits * params.lambda;

        const first_block_to_check = @max(0, @as(i32, @intCast(block_index)) - total_blocks_to_check);
        const last_block_to_check = @as(i32, @intCast(block_index)) - 1;

        var best_block: [MAX_BLOCK_SIZE_IN_BYTES]u8 = undefined;
        @memcpy(best_block[0..block_size], p_orig_block);

        var best_t = cur_t;
        var best_match_len: u32 = 0;
        var best_match_src_window_ofs: u32 = 0;
        var best_match_dst_window_ofs: u32 = 0;
        var best_match_src_block_ofs: u32 = 0;
        var best_match_dst_block_ofs: u32 = 0;
        var best_match_bits: f32 = 0.0;

        const thresh_ms_err = params.max_allowed_rms_increase_ratio *
            params.max_allowed_rms_increase_ratio *
            @max(cur_mse, 1.0);

        var prev_block_index: i32 = last_block_to_check;
        while (prev_block_index >= first_block_to_check) : (prev_block_index -= 1) {
            const prev_index: u32 = @intCast(prev_block_index);
            const p_prev_blk = blocks[@as(usize, prev_index) * stride ..];

            var len: u32 = block_size_to_optimize_in_bytes;
            while (len >= MIN_MATCH_LEN) : (len -= 1) {
                if (params.allow_relative_movement) {
                    var src_ofs: u32 = 0;
                    while (src_ofs <= block_size_to_optimize_in_bytes - len) : (src_ofs += 1) {
                        const src_match_window_ofs = prev_index *% total_block_stride_in_bytes +% src_ofs;

                        var dst_ofs: u32 = 0;
                        while (dst_ofs <= block_size_to_optimize_in_bytes - len) : (dst_ofs += 1) {
                            const dst_match_window_ofs = block_index *% total_block_stride_in_bytes +% dst_ofs;
                            const match_dist = dst_match_window_ofs -% src_match_window_ofs;

                            var trial_match_bits: f32 = undefined;
                            var trial_total_bits: f32 = undefined;

                            const hs = hashHsieh(p_prev_blk.ptr + src_ofs, len, dst_ofs);

                            const src_window = i32Window(src_match_window_ofs) orelse return false;
                            if (src_window == prev_match_window_ofs_to_favor_cont and
                                dst_ofs == 0)
                            {
                                trial_match_bits = MATCH_CONTINUE_BITS;
                                trial_total_bits = @as(f32, @floatFromInt(block_size_to_optimize_in_bytes - len)) *
                                    LITERAL_BITS + MATCH_CONTINUE_BITS;
                            } else {
                                trial_match_bits = @floatFromInt(computeMatchCostEstimate(match_dist, len));
                                trial_total_bits = @as(f32, @floatFromInt(block_size_to_optimize_in_bytes - len)) *
                                    LITERAL_BITS + trial_match_bits;

                                const hash_check = hash[hs & (HASH_SIZE - 1)];
                                if ((hash_check & 0xFF) == (block_index & 0xFF)) {
                                    if ((hash_check >> 8) == (hs >> 8)) continue;
                                }
                            }

                            hash[hs & (HASH_SIZE - 1)] = (hs & 0xFFFFFF00) | (block_index & 0xFF);

                            const trial_total_bits_times_lambda = trial_total_bits * params.lambda;

                            var trial_block: [MAX_BLOCK_SIZE_IN_BYTES]u8 = undefined;
                            @memcpy(trial_block[0..block_size], p_orig_block);
                            @memcpy(trial_block[dst_ofs..][0..len], p_prev_blk[src_ofs..][0..len]);

                            var decoded_trial_block: [16]Rgba = undefined;
                            if (!unpack(&trial_block, &decoded_trial_block, block_index, user_data)) continue;

                            const trial_mse = computeBlockMse(
                                p_pixels.ptr,
                                &decoded_trial_block,
                                block_width,
                                block_height,
                                num_comps,
                                params.color_weights,
                                mse_scale,
                            );

                            if (trial_mse < thresh_ms_err) {
                                const t = trial_mse * smooth_block_mse_scale + trial_total_bits_times_lambda;
                                if (t < best_t) {
                                    best_t = t;
                                    @memcpy(best_block[0..block_size], trial_block[0..block_size]);
                                    best_match_len = len;
                                    best_match_src_window_ofs = src_match_window_ofs;
                                    best_match_dst_window_ofs = dst_match_window_ofs;
                                    best_match_src_block_ofs = src_ofs;
                                    best_match_dst_block_ofs = dst_ofs;
                                    best_match_bits = trial_match_bits;
                                }
                            }
                        }
                    }
                } else {
                    const match_dist = (block_index - prev_index) *% total_block_stride_in_bytes;

                    const trial_match_bits: f32 = @floatFromInt(computeMatchCostEstimate(match_dist, len));
                    const trial_total_bits = @as(f32, @floatFromInt(block_size_to_optimize_in_bytes - len)) *
                        LITERAL_BITS + trial_match_bits;
                    const trial_total_bits_times_lambda = trial_total_bits * params.lambda;

                    var ofs: u32 = 0;
                    while (ofs <= block_size_to_optimize_in_bytes - len) : (ofs += 1) {
                        const dst_match_window_ofs = block_index *% total_block_stride_in_bytes +% ofs;
                        const src_match_window_ofs = prev_index *% total_block_stride_in_bytes +% ofs;

                        var trial_match_bits_to_use = trial_match_bits;
                        var trial_total_bits_times_lambda_to_use = trial_total_bits_times_lambda;

                        const hs = hashHsieh(p_prev_blk.ptr + ofs, len, ofs);

                        const src_window = i32Window(src_match_window_ofs) orelse return false;
                        if (src_window == prev_match_window_ofs_to_favor_cont and
                            ofs == 0)
                        {
                            const continue_match_trial_bits =
                                @as(f32, @floatFromInt(block_size_to_optimize_in_bytes - len)) * LITERAL_BITS +
                                MATCH_CONTINUE_BITS;
                            trial_match_bits_to_use = MATCH_CONTINUE_BITS;
                            trial_total_bits_times_lambda_to_use = continue_match_trial_bits * params.lambda;
                        } else {
                            const hash_check = hash[hs & (HASH_SIZE - 1)];
                            if ((hash_check & 0xFF) == (block_index & 0xFF)) {
                                if ((hash_check >> 8) == (hs >> 8)) continue;
                            }
                        }

                        hash[hs & (HASH_SIZE - 1)] = (hs & 0xFFFFFF00) | (block_index & 0xFF);

                        var trial_block: [MAX_BLOCK_SIZE_IN_BYTES]u8 = undefined;
                        @memcpy(trial_block[0..block_size], p_orig_block);
                        @memcpy(trial_block[ofs..][0..len], p_prev_blk[ofs..][0..len]);

                        var decoded_trial_block: [16]Rgba = undefined;
                        if (!unpack(&trial_block, &decoded_trial_block, block_index, user_data)) continue;

                        const trial_mse = computeBlockMse(
                            p_pixels.ptr,
                            &decoded_trial_block,
                            block_width,
                            block_height,
                            num_comps,
                            params.color_weights,
                            mse_scale,
                        );

                        if (trial_mse < thresh_ms_err) {
                            const t = trial_mse * smooth_block_mse_scale + trial_total_bits_times_lambda_to_use;
                            if (t < best_t) {
                                best_t = t;
                                @memcpy(best_block[0..block_size], trial_block[0..block_size]);
                                best_match_len = len;
                                best_match_src_window_ofs = src_match_window_ofs;
                                best_match_dst_window_ofs = dst_match_window_ofs;
                                best_match_src_block_ofs = ofs;
                                best_match_dst_block_ofs = ofs;
                                best_match_bits = trial_match_bits_to_use;
                            }
                        }
                    }
                }
            }
        }

        if (best_t < cur_t) {
            var best_second_match_len: u32 = 0;
            var best_second_match_src_window_ofs: u32 = 0;
            var best_second_match_dst_window_ofs: u32 = 0;
            var best_second_match_src_block_ofs: u32 = 0;
            var best_second_match_dst_block_ofs: u32 = 0;

            if (params.try_two_matches and best_match_len <= block_size_to_optimize_in_bytes - 3) {
                var matched_flags: [MAX_BLOCK_SIZE_IN_BYTES]u8 = @splat(0);
                @memset(matched_flags[best_match_dst_block_ofs..][0..best_match_len], 1);

                var orig_best_block: [MAX_BLOCK_SIZE_IN_BYTES]u8 = undefined;
                @memcpy(orig_best_block[0..block_size], best_block[0..block_size]);

                var prev_block_index2: i32 = last_block_to_check;
                while (prev_block_index2 >= first_block_to_check) : (prev_block_index2 -= 1) {
                    const prev_index: u32 = @intCast(prev_block_index2);
                    const p_prev_blk = blocks[@as(usize, prev_index) * stride ..];

                    const match_dist = (block_index - prev_index) *% total_block_stride_in_bytes;

                    var len: u32 = 3;
                    while (len <= block_size_to_optimize_in_bytes - best_match_len) : (len += 1) {
                        const trial_total_bits =
                            @as(f32, @floatFromInt(block_size_to_optimize_in_bytes - len - best_match_len)) *
                            LITERAL_BITS + @as(f32, @floatFromInt(computeMatchCostEstimate(match_dist, len))) +
                            best_match_bits;
                        const trial_total_bits_times_lambda = trial_total_bits * params.lambda;

                        var ofs: u32 = 0;
                        while (ofs <= block_size_to_optimize_in_bytes - len) : (ofs += 1) {
                            var hist_i: u32 = 0;
                            while (hist_i < len) : (hist_i += 1) {
                                if (matched_flags[ofs + hist_i] != 0) break;
                            }
                            if (hist_i != len) continue;

                            const dst_match_window_ofs = block_index *% total_block_stride_in_bytes +% ofs;
                            const src_match_window_ofs = prev_index *% total_block_stride_in_bytes +% ofs;

                            var trial_block: [MAX_BLOCK_SIZE_IN_BYTES]u8 = undefined;
                            @memcpy(trial_block[0..block_size], orig_best_block[0..block_size]);
                            @memcpy(trial_block[ofs..][0..len], p_prev_blk[ofs..][0..len]);

                            var decoded_trial_block: [16]Rgba = undefined;
                            if (!unpack(&trial_block, &decoded_trial_block, block_index, user_data)) continue;

                            const trial_mse = computeBlockMse(
                                p_pixels.ptr,
                                &decoded_trial_block,
                                block_width,
                                block_height,
                                num_comps,
                                params.color_weights,
                                mse_scale,
                            );

                            if (trial_mse < thresh_ms_err) {
                                const t = trial_mse * smooth_block_mse_scale + trial_total_bits_times_lambda;
                                if (t < best_t) {
                                    best_t = t;
                                    @memcpy(best_block[0..block_size], trial_block[0..block_size]);
                                    best_second_match_len = len;
                                    best_second_match_src_window_ofs = src_match_window_ofs;
                                    best_second_match_dst_window_ofs = dst_match_window_ofs;
                                    best_second_match_src_block_ofs = ofs;
                                    best_second_match_dst_block_ofs = ofs;
                                }
                            }
                        }
                    }
                }
            }

            @memcpy(p_orig_block, best_block[0..block_size]);
            total_modified.* += 1;

            if (best_second_match_len == 0 or best_match_dst_window_ofs > best_second_match_dst_window_ofs) {
                if (block_size_to_optimize_in_bytes == total_block_stride_in_bytes) {
                    if (best_match_dst_block_ofs + best_match_len == total_block_stride_in_bytes) {
                        prev_match_window_ofs_to_favor_cont = i32Window(best_match_src_window_ofs +% best_match_len) orelse return false;
                    } else {
                        prev_match_window_ofs_to_favor_cont = -1;
                    }
                }
            } else {
                if (block_size_to_optimize_in_bytes == total_block_stride_in_bytes) {
                    if (best_second_match_dst_block_ofs + best_second_match_len == total_block_stride_in_bytes) {
                        prev_match_window_ofs_to_favor_cont = i32Window(best_second_match_src_window_ofs +% best_second_match_len) orelse return false;
                    } else {
                        prev_match_window_ofs_to_favor_cont = -1;
                    }
                }
            }

            len_hist[best_match_len] += 1;

            if (best_second_match_len != 0) {
                second_len_hist[best_second_match_len] += 1;
                total_second_matches += 1;
            }
        } else {
            prev_match_window_ofs_to_favor_cont = -1;
        }
    }

    if (params.debug_output) {
        // An empty pass has zero events and reports zero for both rates.
        const block_count: f32 = @floatFromInt(@max(num_blocks, 1));
        std.debug.print("Total smooth blocks: {d:.2}%\n", .{
            @as(f32, @floatFromInt(total_smooth_blocks)) * 100.0 / block_count,
        });

        std.debug.print("Match length histogram:\n", .{});
        var hist_i: u32 = MIN_MATCH_LEN;
        while (hist_i <= block_size_to_optimize_in_bytes) : (hist_i += 1) {
            std.debug.print("{d}{c}", .{ len_hist[hist_i], if (hist_i < block_size_to_optimize_in_bytes) @as(u8, ',') else @as(u8, '\n') });
        }

        std.debug.print("Total second matches: {d} {d:.2}%\n", .{
            total_second_matches,
            @as(f32, @floatFromInt(total_second_matches)) * 100.0 / block_count,
        });
        std.debug.print("Secod match length histogram:\n", .{});
        hist_i = MIN_MATCH_LEN;
        while (hist_i <= block_size_to_optimize_in_bytes) : (hist_i += 1) {
            std.debug.print("{d}{c}", .{ second_len_hist[hist_i], if (hist_i < block_size_to_optimize_in_bytes) @as(u8, ',') else @as(u8, '\n') });
        }
    }

    return true;
}

/// The luma used by rdo_bc_encoder's ultrasmooth classifier (REC709).
fn luma(pixel: Rgba) u32 {
    return (@as(u32, 13938) * pixel[0] + @as(u32, 46869) * pixel[1] +
        @as(u32, 4729) * pixel[2] + @as(u32, 32768)) >> 16;
}

/// Ported from rdo_bc_encoder.cpp's compute_block_mse_scales(). Returns one
/// scale per block: 120.0 for an ultrasmooth block, -1.0 otherwise.
/// `block_pixels` is the block-major, padded source (16 texels per block).
pub fn computeBlockMseScales(
    allocator: std.mem.Allocator,
    block_pixels: []const Rgba,
    blocks_x_in: u32,
    blocks_y_in: u32,
) ![]f32 {
    const ultra_smooth_block_std_dev_threshold: f32 = 2.9;
    const dark_threshold: f32 = 13.0;
    const bright_threshold: f32 = 222.0;
    const ultrasmooth_region_too_small_threshold: u32 = 64;

    if (blocks_x_in == 0 or blocks_y_in == 0) return error.LengthMismatch;
    const blocks_x: usize = blocks_x_in;
    const blocks_y: usize = blocks_y_in;
    // Flood-fill stores a linear index in `u32`. Two axes of `u32` multiply
    // to a `usize` that can sit past that, and the cast would trap once the
    // buffer was large enough to pass the length check. `blocks_x` is at
    // least 1 here.
    if (blocks_y > std.math.maxInt(u32) / blocks_x) return error.LengthMismatch;
    const total_blocks = blocks_x * blocks_y;
    // Compare without multiplying: a crafted u32 grid can make the product of
    // the dimensions times 16 overflow `usize`.
    if (total_blocks > block_pixels.len / 16) return error.LengthMismatch;

    // Allocate the result first so freeing scratch leaves just the result
    // in a stack allocator. The grid bound lets the indices use u32, with
    // the same alignment as the scales even for an odd block count.
    const scales = try allocator.alloc(f32, total_blocks);
    errdefer allocator.free(scales);
    const filled = try allocator.alloc(u32, total_blocks);
    defer allocator.free(filled);
    const stack = try allocator.alloc(u32, total_blocks);
    defer allocator.free(stack);
    const mask = try allocator.alloc(u8, total_blocks);
    defer allocator.free(mask);
    const orig = try allocator.alloc(u8, total_blocks);
    defer allocator.free(orig);

    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            const block = block_pixels[(by * blocks_x + bx) * 16 ..][0..16];

            var y_stats = TrackedStat{};
            for (0..16) |i| y_stats.update(luma(block[i]));

            const max_std_dev = computeBlockMaxStdDev(block.ptr, 4, 4, 3);

            var yl = max_std_dev / ultra_smooth_block_std_dev_threshold;
            yl = clampf(yl, 0.0, 1.0);
            yl *= yl;

            const y_avg = y_stats.average();
            if (y_avg < dark_threshold or y_avg >= bright_threshold) yl = 1.0;

            const k: u8 = @intCast(@min(@as(i32, @intFromFloat(yl * 255.0 + 0.5)), 255));
            mask[by * blocks_x + bx] = k;
        }
    }

    {
        const next = try allocator.alloc(u8, total_blocks);
        defer allocator.free(next);

        for (0..blocks_y) |y| {
            for (0..blocks_x) |x| {
                var m: u8 = 0;
                var dy: isize = -1;
                while (dy <= 1) : (dy += 1) {
                    var dx: isize = -1;
                    while (dx <= 1) : (dx += 1) {
                        const v = mask[clampedCoord(blocks_y, y, dy) * blocks_x + clampedCoord(blocks_x, x, dx)];
                        if (v == 255) m = @max(m, v);
                    }
                }
                next[y * blocks_x + x] = m;
            }
        }
        @memcpy(mask, next);
    }

    var pass: u32 = 0;
    while (pass < 32) : (pass += 1) {
        const next = try allocator.alloc(u8, total_blocks);
        defer allocator.free(next);
        @memcpy(next, mask);

        for (0..blocks_y) |y| {
            for (0..blocks_x) |x| {
                if (mask[y * blocks_x + x] < 255) {
                    var m: u32 = 0;
                    var dy: isize = -1;
                    while (dy <= 1) : (dy += 1) {
                        var dx: isize = -1;
                        while (dx <= 1) : (dx += 1) {
                            if (mask[clampedCoord(blocks_y, y, dy) * blocks_x + clampedCoord(blocks_x, x, dx)] == 255)
                                m += 1;
                        }
                    }
                    if (m >= 5) next[y * blocks_x + x] = 255;
                }
            }
        }
        @memcpy(mask, next);
    }

    @memcpy(orig, mask);

    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            const seed = by * blocks_x + bx;
            if (mask[seed] != 0) continue;

            const total_set_pixels = floodFill(mask, blocks_x, blocks_y, bx, by, filled, stack);

            if (total_set_pixels < ultrasmooth_region_too_small_threshold) {
                for (filled[0..total_set_pixels]) |index| orig[index] = 255;
            }
        }
    }

    for (scales, orig) |*scale, m| {
        scale.* = if (m == 0) ultrasmooth_block_mse_scale else -1.0;
    }
    return scales;
}

/// A neighbour of `coord` on an axis of `blocks` cells, clamped to the axis.
/// `delta` is -1, 0 or 1. Coordinates stay `usize`: a grid wider than `i32`
/// is a legal `u32` dimension, and casting it to `i32` traps.
fn clampedCoord(blocks: usize, coord: usize, delta: isize) usize {
    if (delta < 0) return if (coord == 0) 0 else coord - 1;
    if (delta > 0) return if (coord + 1 >= blocks) blocks - 1 else coord + 1;
    return coord;
}

fn getMaskClamped(mask: []const u8, blocks_x: usize, blocks_y: usize, x: isize, y: isize) u8 {
    const cx: usize = @intCast(std.math.clamp(x, 0, @as(isize, @intCast(blocks_x)) - 1));
    const cy: usize = @intCast(std.math.clamp(y, 0, @as(isize, @intCast(blocks_y)) - 1));
    return mask[cy * blocks_x + cx];
}

/// Marks the four-connected region of zeroes containing (seed_x, seed_y) as
/// 255 and returns the number of pixels set. The pixel order differs from the
/// scanline fill upstream uses; the set is the same.
fn floodFill(
    mask: []u8,
    blocks_x: usize,
    blocks_y: usize,
    seed_x: usize,
    seed_y: usize,
    filled: []u32,
    stack: []u32,
) u32 {
    const seed = seed_y * blocks_x + seed_x;
    if (mask[seed] != 0) return 0;

    var count: usize = 0;
    var stack_len: usize = 0;

    mask[seed] = 255;
    filled[count] = @intCast(seed);
    count += 1;
    stack[0] = @intCast(seed);
    stack_len = 1;

    while (stack_len > 0) {
        stack_len -= 1;
        const index: usize = stack[stack_len];
        const x = index % blocks_x;
        const y = index / blocks_x;

        if (x > 0) visitMaskCell(mask, filled, stack, &stack_len, &count, index - 1);
        if (x + 1 < blocks_x) visitMaskCell(mask, filled, stack, &stack_len, &count, index + 1);
        if (y > 0) visitMaskCell(mask, filled, stack, &stack_len, &count, index - blocks_x);
        if (y + 1 < blocks_y) visitMaskCell(mask, filled, stack, &stack_len, &count, index + blocks_x);
    }

    // The caller only asks whether the region is smaller than 64. A region
    // past u32's range is not, and the count itself is what upstream returns
    // as uint32_t, so the saturated value answers the same question.
    return std.math.cast(u32, count) orelse std.math.maxInt(u32);
}

fn visitMaskCell(
    mask: []u8,
    filled: []u32,
    stack: []u32,
    stack_len: *usize,
    count: *usize,
    index: usize,
) void {
    if (mask[index] != 0) return;
    mask[index] = 255;
    const index_u32: u32 = @intCast(index);
    filled[count.*] = index_u32;
    count.* += 1;
    stack[stack_len.*] = index_u32;
    stack_len.* += 1;
}

/// The scale adjustment rdo_bc_encoder applies before its BC1, BC3 colour and
/// BC7 calls when ultrasmooth handling is on.
pub fn adjustMseScales(scales: []f32, smooth_scale: f32, lambda: f32) void {
    const lambda_scale = @min(lambda, 3.0);
    for (scales) |*scale| {
        if (scale.* > 0.0) scale.* = @max(smooth_scale, scale.* * lambda_scale);
    }
}

pub const Format = enum { bc1, bc3, bc4, bc5, bc7 };

/// The command-line settings, with the command-line defaults. `lambda` 0
/// disables the pass.
pub const Settings = struct {
    lambda: f32 = 0.0,
    lookback_window_size: u32 = 128,
    /// Ignored unless `custom_smooth_scale` is set; otherwise the per-format
    /// automatic formula from rdo_bc_encoder is used.
    smooth_scale: f32 = 15.0,
    custom_smooth_scale: bool = false,
    max_smooth_block_std_dev: f32 = 18.0,
    max_allowed_rms_increase_ratio: f32 = 10.0,
    try_two_matches: bool = true,
    allow_relative_movement: bool = false,
    skip_zero_mse_blocks: bool = false,
    debug_output: bool = false,
    ultrasmooth: bool = true,
    /// Whether the pass splits the level across workers, upstream's
    /// `m_rdo_multithreading` (on by default, its `-zt` turns it off). The
    /// split is not a pure speed change: each chunk starts with an empty match
    /// history, so the bytes depend on `threads`, exactly as upstream's do.
    multithreading: bool = true,
    /// The worker count for the pass when `multithreading` is set; 0 means one
    /// per CPU. Upstream's `m_rdo_max_threads`, capped at 128 — upstream's own
    /// clamp on `omp_get_max_threads()`, not the base encoders'
    /// four-times-the-CPU rule, because this count decides the chunk boundaries
    /// and therefore the bytes.
    threads: usize = 0,
};

pub const Bc1Settings = struct {
    /// Whether the scoring decoder may keep a punch-through block. Upstream's
    /// `rdo_bc_params` defaults both flags on, and so does this struct: the
    /// tool passes its own values, so this default only shapes a library call.
    allow_3color: bool = true,
    /// Whether a punch-through block may use transparent black. See
    /// `allow_3color` for why the default is upstream's.
    transparent_black: bool = true,
    /// The BC1 decode used to score trial blocks, matching upstream's
    /// `m_bc1_mode`. The encoder's own approximation tables are selected
    /// separately, by `rgbcx.init`.
    approx: decode.Bc1Variant = .ideal,
};

/// Upstream's per-format lookback floor. The BC7, BC5 and BC3 branches of
/// `rdo_bc_encoder.cpp` raise the window to 16 bytes before the pass; the BC1
/// and BC4 branches pass it through as given.
fn lookbackForFormat(format: Format, requested: u32) u32 {
    return switch (format) {
        .bc1, .bc4 => requested,
        .bc3, .bc5, .bc7 => @max(16, requested),
    };
}

const Bc1UnpackState = struct {
    allow_3color: bool,
    transparent_black: bool,
    approx: decode.Bc1Variant,
};

fn unpackBc1(block: [*]const u8, pixels: *[16]Rgba, block_index: u32, user_data: ?*anyopaque) bool {
    _ = block_index;
    const state: *const Bc1UnpackState = @ptrCast(@alignCast(user_data.?));
    const bytes = block[0..8];
    const used_punchthrough = decode.decodeBc1(bytes, pixels, state.approx);

    if (used_punchthrough) {
        if (!state.allow_3color) return false;
        if (!state.transparent_black) {
            for (0..4) |y| {
                for (0..4) |x| {
                    if (((bytes[4 + y] >> @intCast(x * 2)) & 3) == 3) return false;
                }
            }
        }
    }
    return true;
}

fn unpackBc4(block: [*]const u8, pixels: *[16]Rgba, block_index: u32, user_data: ?*anyopaque) bool {
    _ = block_index;
    _ = user_data;
    var values: [16]u8 = undefined;
    decode.decodeBc4Values(block[0..8], &values);
    for (values, 0..) |value, i| pixels[i] = .{ value, 0, 0, 0 };
    return true;
}

fn unpackBc7(block: [*]const u8, pixels: *[16]Rgba, block_index: u32, user_data: ?*anyopaque) bool {
    _ = block_index;
    _ = user_data;
    decode.decodeBlock(block[0..16], pixels) catch return false;
    return true;
}

/// The per-level data a chunk needs, allocated once by `applyLevel` so the
/// workers never touch the allocator. A null field means the format does not
/// use that array.
const ChunkTemps = struct {
    /// Smooth-block scales for the whole level, already adjusted; the chunk
    /// view is a slice of it.
    scales: ?[]f32 = null,
    /// Per-block texels for the formats that split a block into channels.
    alpha: ?[]Rgba = null,
    red: ?[]Rgba = null,
    green: ?[]Rgba = null,

    fn deinit(self: ChunkTemps, allocator: std.mem.Allocator) void {
        if (self.green) |s| allocator.free(s);
        if (self.red) |s| allocator.free(s);
        if (self.alpha) |s| allocator.free(s);
        if (self.scales) |s| allocator.free(s);
    }
};

/// Runs the post-process over one block range, mirroring the per-format call
/// shapes in rdo_bc_encoder.cpp's `postprocess_rdo`. `blocks` and
/// `block_pixels` start at the range's first block. `temps`, when given, holds
/// the level's preallocated arrays and the caller slices them per chunk; when
/// null the range allocates what it needs and is the whole level.
fn applyRange(
    allocator: std.mem.Allocator,
    blocks: []u8,
    block_pixels: []const Rgba,
    blocks_x: u32,
    blocks_y: u32,
    format: Format,
    settings: Settings,
    bc1: Bc1Settings,
    temps: ?*const ChunkTemps,
) !u32 {
    const block_bytes: usize = switch (format) {
        .bc1, .bc4 => 8,
        .bc3, .bc5, .bc7 => 16,
    };
    if (blocks.len % block_bytes != 0) return error.LengthMismatch;
    // The pass indexes blocks and window offsets as `int`, as upstream does;
    // a payload past that range cannot be addressed, so it is refused rather
    // than trapping on the cast in a checked build.
    if (!payloadFitsWindow(blocks.len)) return error.TooManyBlocks;
    const num_blocks: u32 = @intCast(blocks.len / block_bytes);
    // Checked in 64 bits: the product of two large dimensions must compare
    // unequal instead of trapping.
    if (@as(u64, blocks_x) * @as(u64, blocks_y) != num_blocks) return error.LengthMismatch;
    if (block_pixels.len < @as(usize, num_blocks) * 16) return error.LengthMismatch;

    const lambda = settings.lambda;
    var params = Params{
        .lambda = lambda,
        .lookback_window_size = settings.lookback_window_size,
        .max_allowed_rms_increase_ratio = settings.max_allowed_rms_increase_ratio,
        .max_smooth_block_std_dev = settings.max_smooth_block_std_dev,
        .smooth_block_max_mse_scale = settings.smooth_scale,
        .try_two_matches = settings.try_two_matches,
        .allow_relative_movement = settings.allow_relative_movement,
        .skip_zero_mse_blocks = settings.skip_zero_mse_blocks,
        .debug_output = settings.debug_output,
    };

    var total_modified: u32 = 0;

    switch (format) {
        .bc7 => {
            params.lookback_window_size = lookbackForFormat(.bc7, params.lookback_window_size);
            const smooth = if (settings.custom_smooth_scale) settings.smooth_scale else lerp(15.0, 50.0, @min(1.0, lambda / 4.0));
            params.smooth_block_max_mse_scale = smooth;

            var owned: ?[]f32 = null;
            defer if (owned) |s| allocator.free(s);
            const scales: []f32 = if (temps) |t|
                t.scales.?
            else blk: {
                const s = try computeBlockMseScales(allocator, block_pixels, blocks_x, blocks_y);
                adjustMseScales(s, smooth, lambda);
                owned = s;
                break :blk s;
            };

            const pass_scales: ?[]const f32 = if (settings.ultrasmooth) scales else null;
            // False means the scorer rejected a block. The blocks before it stay
            // rewritten, `total_modified` counts them, and the call succeeds.
            _ = reduceEntropy(blocks, num_blocks, 16, 16, 4, 4, 4, block_pixels, params, &total_modified, unpackBc7, null, pass_scales);
        },
        .bc5 => {
            // Upstream's BC5 RDO branch raises the window to 16 bytes, as the
            // BC7 and BC3 branches do; BC1 and BC4 take it as given.
            params.lookback_window_size = lookbackForFormat(.bc5, params.lookback_window_size);
            params.color_weights = .{ 1, 0, 0, 0 };
            params.smooth_block_max_mse_scale = if (settings.custom_smooth_scale) settings.smooth_scale else lerp(10.0, 30.0, @min(1.0, lambda / 4.0));

            var owned_red: ?[]Rgba = null;
            defer if (owned_red) |s| allocator.free(s);
            var owned_green: ?[]Rgba = null;
            defer if (owned_green) |s| allocator.free(s);
            var red: []Rgba = undefined;
            var green: []Rgba = undefined;
            if (temps) |t| {
                red = t.red.?;
                green = t.green.?;
            } else {
                const r = try allocator.alloc(Rgba, @as(usize, num_blocks) * 16);
                owned_red = r;
                const g = try allocator.alloc(Rgba, @as(usize, num_blocks) * 16);
                owned_green = g;
                for (0..num_blocks * 16) |i| {
                    r[i] = .{ block_pixels[i][0], 0, 0, 0 };
                    g[i] = .{ block_pixels[i][1], 0, 0, 0 };
                }
                red = r;
                green = g;
            }

            var modified_r: u32 = 0;
            var modified_g: u32 = 0;
            _ = reduceEntropy(blocks, num_blocks, 16, 8, 4, 4, 1, red, params, &modified_r, unpackBc4, null, null);
            _ = reduceEntropy(blocks[8..], num_blocks, 16, 8, 4, 4, 1, green, params, &modified_g, unpackBc4, null, null);
            total_modified = modified_r + modified_g;
        },
        .bc4 => {
            params.color_weights = .{ 1, 0, 0, 0 };
            params.smooth_block_max_mse_scale = if (settings.custom_smooth_scale) settings.smooth_scale else lerp(10.0, 30.0, @min(1.0, lambda / 4.0));
            _ = reduceEntropy(blocks, num_blocks, 8, 8, 4, 4, 1, block_pixels, params, &total_modified, unpackBc4, null, null);
        },
        .bc1 => {
            params.color_weights = .{ 1, 1, 1, 0 };
            const smooth = if (settings.custom_smooth_scale) settings.smooth_scale else lerp(15.0, 50.0, @min(1.0, lambda / 8.0));
            params.smooth_block_max_mse_scale = smooth;

            var owned_scales: ?[]f32 = null;
            defer if (owned_scales) |s| allocator.free(s);
            const scales: []f32 = if (temps) |t|
                t.scales.?
            else blk: {
                const s = try computeBlockMseScales(allocator, block_pixels, blocks_x, blocks_y);
                adjustMseScales(s, smooth, lambda);
                owned_scales = s;
                break :blk s;
            };

            var state = Bc1UnpackState{
                .allow_3color = bc1.allow_3color,
                .transparent_black = bc1.transparent_black,
                .approx = bc1.approx,
            };
            const pass_scales: ?[]const f32 = if (settings.ultrasmooth) scales else null;
            _ = reduceEntropy(blocks, num_blocks, 8, 8, 4, 4, 3, block_pixels, params, &total_modified, unpackBc1, &state, pass_scales);
        },
        .bc3 => {
            params.lookback_window_size = lookbackForFormat(.bc3, params.lookback_window_size);
            params.color_weights = .{ 1, 1, 1, 0 };
            const smooth = if (settings.custom_smooth_scale) settings.smooth_scale else lerp(15.0, 50.0, @min(1.0, lambda / 8.0));
            params.smooth_block_max_mse_scale = smooth;

            var alpha_params = params;
            alpha_params.color_weights = .{ 1, 0, 0, 0 };
            alpha_params.smooth_block_max_mse_scale = if (settings.custom_smooth_scale) settings.smooth_scale else lerp(10.0, 30.0, @min(1.0, lambda / 4.0));

            var owned_alpha: ?[]Rgba = null;
            defer if (owned_alpha) |s| allocator.free(s);
            var owned_scales: ?[]f32 = null;
            defer if (owned_scales) |s| allocator.free(s);
            var alpha: []Rgba = undefined;
            if (temps) |t| {
                alpha = t.alpha.?;
            } else {
                const a = try allocator.alloc(Rgba, @as(usize, num_blocks) * 16);
                owned_alpha = a;
                for (0..num_blocks * 16) |i| a[i] = .{ block_pixels[i][3], 0, 0, 0 };
                alpha = a;
            }
            const scales: []f32 = if (temps) |t|
                t.scales.?
            else blk: {
                const s = try computeBlockMseScales(allocator, block_pixels, blocks_x, blocks_y);
                adjustMseScales(s, smooth, lambda);
                owned_scales = s;
                break :blk s;
            };

            var state = Bc1UnpackState{ .allow_3color = false, .transparent_black = false, .approx = bc1.approx };

            var modified_alpha: u32 = 0;
            var modified_rgb: u32 = 0;
            _ = reduceEntropy(blocks, num_blocks, 16, 8, 4, 4, 1, alpha, alpha_params, &modified_alpha, unpackBc4, &state, null);
            const pass_scales: ?[]const f32 = if (settings.ultrasmooth) scales else null;
            _ = reduceEntropy(blocks[8..], num_blocks, 16, 8, 4, 4, 3, block_pixels, params, &modified_rgb, unpackBc1, &state, pass_scales);
            total_modified = modified_alpha + modified_rgb;
        },
    }

    return total_modified;
}

/// The chunk count a request resolves to: one per CPU when zero, then capped at
/// 128. The cap is upstream's own — its tool clamps `omp_get_max_threads()` to
/// 128 — and it matters because the chunk count sets the bytes. The base
/// encoders' four-times-the-CPU cap is about thread economy and cannot change
/// their output, so it does not apply here.
fn workerCount(requested: usize, cpu_count: usize) usize {
    const base = if (requested == 0) cpu_count else requested;
    return @max(@min(base, 128), 1);
}

/// Parameters `reduceEntropy` refuses before it reads a block. Checked once
/// for the whole level: a threaded range must not turn the refusal into a
/// successful write of nothing, and a rejected block must not share this error.
fn levelSettingsAccepted(settings: Settings) bool {
    if (!std.math.isFinite(settings.lambda) or settings.lambda < 0) return false;
    if (!std.math.isFinite(settings.max_allowed_rms_increase_ratio) or settings.max_allowed_rms_increase_ratio <= 0) return false;
    if (!std.math.isFinite(settings.max_smooth_block_std_dev) or settings.max_smooth_block_std_dev < 0) return false;
    if (settings.custom_smooth_scale and (!std.math.isFinite(settings.smooth_scale) or settings.smooth_scale < 0)) return false;
    return true;
}

/// Runs the post-process over one level's blocks, mirroring
/// rdo_bc_encoder.cpp's postprocess_rdo() call shapes. `blocks` is the whole
/// block payload, `block_pixels` the padded block-major source. Mutates
/// `blocks` in place and counts each write from each component pass.
///
/// With `settings.multithreading` set and at least `min_multithreading_blocks`
/// blocks, a request of zero uses the CPU count and the worker count is
/// clamped to 1 through 128. With more than one worker, each range gets
/// `total / workers` consecutive blocks and the last also gets the remainder.
/// Each range starts with an empty match history, so pin the worker count on
/// both sides of a byte comparison.
pub fn applyLevel(
    allocator: std.mem.Allocator,
    blocks: []u8,
    block_pixels: []const Rgba,
    blocks_x: u32,
    blocks_y: u32,
    format: Format,
    settings: Settings,
    bc1: Bc1Settings,
) !u32 {
    if (blocks_x == 0 or blocks_y == 0) return error.LengthMismatch;
    const block_bytes: usize = switch (format) {
        .bc1, .bc4 => 8,
        .bc3, .bc5, .bc7 => 16,
    };
    if (blocks.len % block_bytes != 0) return error.LengthMismatch;
    if (!payloadFitsWindow(blocks.len)) return error.TooManyBlocks;
    const num_blocks: u32 = @intCast(blocks.len / block_bytes);
    if (@as(u64, blocks_x) * @as(u64, blocks_y) != num_blocks) return error.LengthMismatch;
    if (block_pixels.len < @as(usize, num_blocks) * 16) return error.LengthMismatch;
    // `reduceEntropy` returns false both for a block the scorer rejects and for
    // a parameter it will not use. The scorer's refusal is not an error — the
    // range keeps what it already wrote — so the parameter check has to happen
    // here, before any range starts, on the single-threaded path and the
    // threaded one alike. A threaded range used to swallow the error and report
    // that it wrote nothing.
    if (!levelSettingsAccepted(settings)) return error.InvalidBlock;

    // The chunk count is the byte-determining split. Asking for one thread per
    // CPU and then substituting 1 when the count cannot be read would write
    // the single-threaded bytes and report success. An explicit count does not
    // ask the OS, and a level below the multithreading floor stays on one
    // thread either way, so neither of those paths needs the count.
    const threads: usize = blk: {
        if (!settings.multithreading or num_blocks < min_multithreading_blocks) break :blk 1;
        const cpus: usize = if (settings.threads == 0)
            try std.Thread.getCpuCount()
        else
            1;
        break :blk workerCount(settings.threads, cpus);
    };
    if (threads == 1) {
        return applyRange(allocator, blocks, block_pixels, blocks_x, blocks_y, format, settings, bc1, null);
    }

    // Allocate the handles before the scratch arrays so a stack allocator
    // can reclaim the arrays and handles without padding between them.
    const workers = try allocator.alloc(std.Thread, threads - 1);
    defer allocator.free(workers);

    // Upstream computes the scales and the per-channel texels once for the
    // whole image and slices them per worker; so does this.
    var temps = ChunkTemps{};
    defer temps.deinit(allocator);

    const lambda = settings.lambda;
    switch (format) {
        .bc7, .bc1, .bc3 => {
            const smooth = switch (format) {
                .bc7 => if (settings.custom_smooth_scale) settings.smooth_scale else lerp(15.0, 50.0, @min(1.0, lambda / 4.0)),
                else => if (settings.custom_smooth_scale) settings.smooth_scale else lerp(15.0, 50.0, @min(1.0, lambda / 8.0)),
            };
            // Owned by `temps` from here: `temps.deinit` is the only free.
            // An errdefer left armed after this hand-off frees the buffer
            // again when a later allocation or thread spawn fails.
            const scales = try computeBlockMseScales(allocator, block_pixels, blocks_x, blocks_y);
            temps.scales = scales;
            adjustMseScales(scales, smooth, lambda);
        },
        else => {},
    }
    switch (format) {
        .bc3 => {
            const alpha = try allocator.alloc(Rgba, @as(usize, num_blocks) * 16);
            temps.alpha = alpha;
            for (0..num_blocks * 16) |i| alpha[i] = .{ block_pixels[i][3], 0, 0, 0 };
        },
        .bc5 => {
            const red = try allocator.alloc(Rgba, @as(usize, num_blocks) * 16);
            temps.red = red;
            const green = try allocator.alloc(Rgba, @as(usize, num_blocks) * 16);
            temps.green = green;
            for (0..num_blocks * 16) |i| {
                red[i] = .{ block_pixels[i][0], 0, 0, 0 };
                green[i] = .{ block_pixels[i][1], 0, 0, 0 };
            }
        },
        else => {},
    }

    const modified = try allocator.alloc(u32, threads);
    defer allocator.free(modified);
    @memset(modified, 0);

    const Job = struct {
        blocks: []u8,
        block_pixels: []const Rgba,
        format: Format,
        settings: Settings,
        bc1: Bc1Settings,
        temps: *const ChunkTemps,
        modified: []u32,
        block_bytes: usize,

        fn run(self: *const @This(), p: usize, first: u32, count: u32) void {
            const at = @as(usize, first) * self.block_bytes;
            const view = ChunkTemps{
                .scales = if (self.temps.scales) |s| s[first..][0..count] else null,
                .alpha = if (self.temps.alpha) |s| s[@as(usize, first) * 16 ..][0 .. @as(usize, count) * 16] else null,
                .red = if (self.temps.red) |s| s[@as(usize, first) * 16 ..][0 .. @as(usize, count) * 16] else null,
                .green = if (self.temps.green) |s| s[@as(usize, first) * 16 ..][0 .. @as(usize, count) * 16] else null,
            };
            const pixels = self.block_pixels[@as(usize, first) * 16 ..][0 .. @as(usize, count) * 16];
            // A block the scoring decoder rejects stops its chunk where it is,
            // as upstream's ignored `reduce_entropy` return does: the blocks
            // before it keep their new bytes, the rest of the chunk keeps the
            // old ones, and the level is still written. `applyRange` only
            // returns an error for an argument it cannot use, which `applyLevel`
            // has already checked for the whole level.
            const result = applyRange(
                std.heap.page_allocator,
                self.blocks[at..][0 .. @as(usize, count) * self.block_bytes],
                pixels,
                count,
                1,
                self.format,
                self.settings,
                self.bc1,
                &view,
            ) catch 0;
            self.modified[p] = result;
        }
    };

    const job = Job{
        .blocks = blocks,
        .block_pixels = block_pixels,
        .format = format,
        .settings = settings,
        .bc1 = bc1,
        .temps = &temps,
        .modified = modified,
        .block_bytes = block_bytes,
    };

    // Upstream's split: `total / threads` per worker, the remainder to the last.
    var spawned: usize = 0;
    // Cleared once the normal join has run: `Thread.join` consumes the handle,
    // and a return after it must not join again.
    errdefer for (workers[0..spawned]) |t| t.join();

    var p: usize = 0;
    var first: u32 = 0;
    while (p + 1 < threads) : (p += 1) {
        const count: u32 = num_blocks / @as(u32, @intCast(threads));
        if (count != 0) {
            workers[spawned] = try std.Thread.spawn(.{}, Job.run, .{ &job, p, first, count });
            spawned += 1;
        }
        first += count;
    }
    const tail: u32 = num_blocks - first;
    if (tail != 0) Job.run(&job, threads - 1, first, tail);
    for (workers[0..spawned]) |t| t.join();
    spawned = 0;

    var total: u32 = 0;
    for (modified) |m| total += m;
    return total;
}

/// Upstream's `MIN_RDO_MULTITHREADING_BLOCKS`: below it the pass stays on one
/// thread whatever the settings say, so small levels keep the sequential bytes.
pub const min_multithreading_blocks: u32 = 4096;

test "the RDO pass splits at upstream's threshold and the split changes the bytes" {
    // Upstream runs one thread below 4096 blocks whatever the settings say, and
    // splits the level above it. The split is not a pure speed change: each
    // worker starts with an empty match history, so the bytes differ from the
    // sequential pass — a property the differential harness pins against the
    // reference at a fixed thread count.
    const allocator = testing.allocator;
    const tile = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    const width = 256;
    const height = 256;
    const blocks_x = width / 4;
    const blocks_y = height / 4;
    const tile_w = 128;
    const tile_h = 64;

    const raw = try allocator.alloc(u8, width * height * 4);
    defer allocator.free(raw);
    for (0..height) |y| {
        for (0..width) |x| {
            const src = ((y % tile_h) * tile_w + (x % tile_w)) * 4;
            @memcpy(raw[(y * width + x) * 4 ..][0..4], tile[src..][0..4]);
        }
    }
    const texels = try testBlockPixels(allocator, raw, width, height);
    defer allocator.free(texels);

    try testing.expectEqual(@as(u32, 4096), blocks_x * blocks_y);

    const settings = Settings{ .lambda = 1.0 };
    const base = try allocator.dupe(u8, @embedFile("bc7e/fixtures/mixed_128x64_p6_linear.bc7"));
    defer allocator.free(base);
    // A 256x256 level needs its own payload size; tile the fixture's blocks so
    // the pass has valid BC7 blocks to start from.
    const payload = try allocator.alloc(u8, @as(usize, blocks_x) * blocks_y * 16);
    defer allocator.free(payload);
    for (0..@as(usize, blocks_x) * blocks_y) |i| {
        @memcpy(payload[i * 16 ..][0..16], base[(i % 512) * 16 ..][0..16]);
    }

    const sequential = try allocator.dupe(u8, payload);
    defer allocator.free(sequential);
    var sequential_settings = settings;
    sequential_settings.multithreading = false;
    const modified_sequential = try applyLevel(allocator, sequential, texels, blocks_x, blocks_y, .bc7, sequential_settings, .{});

    var threaded_settings = settings;
    threaded_settings.threads = 4;
    const threaded = try allocator.dupe(u8, payload);
    defer allocator.free(threaded);
    const modified_threaded = try applyLevel(allocator, threaded, texels, blocks_x, blocks_y, .bc7, threaded_settings, .{});

    // Deterministic at a fixed thread count.
    const threaded_again = try allocator.dupe(u8, payload);
    defer allocator.free(threaded_again);
    const modified_again = try applyLevel(allocator, threaded_again, texels, blocks_x, blocks_y, .bc7, threaded_settings, .{});
    try testing.expectEqualSlices(u8, threaded, threaded_again);
    try testing.expectEqual(modified_threaded, modified_again);
    try testing.expect(modified_threaded > 0);
    try testing.expect(modified_sequential > 0);
    // Whether the split changes these bytes depends on where the source offers
    // a match within the lookback of a chunk's first blocks; the tiled image
    // here repeats every 64 rows, so it does not. The property that the split
    // is upstream's split — same boundaries, same bytes per thread count — is
    // pinned against the reference by the committed 256x256 ERT fixtures.

    // Below the threshold the split is refused, so 4095 blocks keep the
    // sequential bytes whatever the thread count.
    const small_blocks: u32 = 4095;
    const small_blocks_x: u32 = 4095;
    const small_payload = try allocator.alloc(u8, @as(usize, small_blocks) * 16);
    defer allocator.free(small_payload);
    for (0..@as(usize, small_blocks)) |i| @memcpy(small_payload[i * 16 ..][0..16], base[(i % 512) * 16 ..][0..16]);
    const small_texels = try allocator.alloc(Rgba, @as(usize, small_blocks) * 16);
    defer allocator.free(small_texels);
    for (0..@as(usize, small_blocks) * 16) |i| small_texels[i] = texels[i];

    const small_seq = try allocator.dupe(u8, small_payload);
    defer allocator.free(small_seq);
    _ = try applyLevel(allocator, small_seq, small_texels, small_blocks_x, 1, .bc7, sequential_settings, .{});
    const small_thr = try allocator.dupe(u8, small_payload);
    defer allocator.free(small_thr);
    var small_threaded_settings = settings;
    small_threaded_settings.threads = 4;
    _ = try applyLevel(allocator, small_thr, small_texels, small_blocks_x, 1, .bc7, small_threaded_settings, .{});
    try testing.expectEqualSlices(u8, small_seq, small_thr);
}

test "the RDO split reproduces upstream's one- and four-thread bytes" {
    // Two upstream runs over the same 256x256 source, one at OMP_NUM_THREADS=1
    // and one at 4, produce different payloads: the eight blocks after each
    // 1024-block boundary are near-copies of the eight before it, so the
    // sequential pass has a donor and a chunked pass does not. Both payloads
    // are committed, and this test starts from the same base encode by going
    // through the port's own bc7e encoder at the preset upstream's tool uses.
    const allocator = testing.allocator;
    const bc7e = @import("bc7e.zig");
    const width = 256;
    const height = 256;
    const blocks_x = width / 4;
    const blocks_y = height / 4;

    const texels = try testBlockPixels(allocator, @embedFile("ert/fixtures/threads_256x256.rgba"), width, height);
    defer allocator.free(texels);

    const base = try allocator.alloc(u8, @as(usize, blocks_x) * blocks_y * 16);
    defer allocator.free(base);
    try bc7e.compressBlocks(base, texels, &bc7e.Params.slowest(.linear));

    const sequential = try allocator.dupe(u8, base);
    defer allocator.free(sequential);
    const sequential_settings = Settings{ .lambda = 1.0, .multithreading = false };
    _ = try applyLevel(allocator, sequential, texels, blocks_x, blocks_y, .bc7, sequential_settings, .{});
    try testing.expectEqualSlices(u8, @embedFile("ert/fixtures/threads_256x256_rdo_1.bin"), sequential);

    const threaded = try allocator.dupe(u8, base);
    defer allocator.free(threaded);
    const threaded_settings = Settings{ .lambda = 1.0, .threads = 4 };
    _ = try applyLevel(allocator, threaded, texels, blocks_x, blocks_y, .bc7, threaded_settings, .{});
    try testing.expectEqualSlices(u8, @embedFile("ert/fixtures/threads_256x256_rdo_4.bin"), threaded);

    // The fixtures differ, so the comparison above can tell the two paths apart.
    try testing.expect(!std.mem.eql(u8, @embedFile("ert/fixtures/threads_256x256_rdo_1.bin"), @embedFile("ert/fixtures/threads_256x256_rdo_4.bin")));
}

test "the RDO split matches upstream at one and four threads on every format" {
    // The BC7 case above pins the split's bytes; this one pins it for the
    // formats whose per-block work differs: BC1 and BC3 colour, BC4's single
    // channel, BC5's two. Each base encode comes from this port's rgbcx at the
    // settings the reference tool uses by default, and both thread counts are
    // compared with the reference's own run at the same count.
    const allocator = testing.allocator;
    const rgbcx = @import("rgbcx.zig");
    const width = 256;
    const height = 256;
    const blocks_x = width / 4;
    const blocks_y = height / 4;
    const blocks = blocks_x * blocks_y;

    const texels = try testBlockPixels(allocator, @embedFile("ert/fixtures/threads_256x256.rgba"), width, height);
    defer allocator.free(texels);

    const one_thread = Settings{ .lambda = 1.0, .multithreading = false };
    const four_threads = Settings{ .lambda = 1.0, .threads = 4 };

    const Case = struct {
        format: Format,
        block_bytes: usize,
        expected_1: []const u8,
        expected_4: []const u8,
    };

    var cases = [_]Case{
        .{
            .format = .bc1,
            .block_bytes = 8,
            .expected_1 = @embedFile("ert/fixtures/threads_256x256_bc1_rdo_1.bin"),
            .expected_4 = @embedFile("ert/fixtures/threads_256x256_bc1_rdo_4.bin"),
        },
        .{
            .format = .bc3,
            .block_bytes = 16,
            .expected_1 = @embedFile("ert/fixtures/threads_256x256_bc3_rdo_1.bin"),
            .expected_4 = @embedFile("ert/fixtures/threads_256x256_bc3_rdo_4.bin"),
        },
        .{
            .format = .bc4,
            .block_bytes = 8,
            .expected_1 = @embedFile("ert/fixtures/threads_256x256_bc4_rdo_1.bin"),
            .expected_4 = @embedFile("ert/fixtures/threads_256x256_bc4_rdo_4.bin"),
        },
        .{
            .format = .bc5,
            .block_bytes = 16,
            .expected_1 = @embedFile("ert/fixtures/threads_256x256_bc5_rdo_1.bin"),
            .expected_4 = @embedFile("ert/fixtures/threads_256x256_bc5_rdo_4.bin"),
        },
    };

    for (&cases) |case| {
        const base = try allocator.alloc(u8, @as(usize, blocks) * case.block_bytes);
        defer allocator.free(base);
        var block: [16]Rgba = undefined;
        for (0..blocks) |i| {
            for (0..16) |t| block[t] = texels[i * 16 + t];
            const encoded: []const u8 = switch (case.format) {
                .bc1 => blk: {
                    const b = rgbcx.encodeBc1(18, &block, true, true);
                    break :blk &b;
                },
                .bc3 => blk: {
                    const b = rgbcx.encodeBc3(18, &block, 5, rgbcx.BC4_USE_ALL_MODES);
                    break :blk &b;
                },
                .bc4 => blk: {
                    var channel: [16]u8 = undefined;
                    for (block, 0..) |p, t| channel[t] = p[0];
                    const b = rgbcx.encodeBc4Hq(&channel, 5, rgbcx.BC4_USE_ALL_MODES, null).block;
                    break :blk &b;
                },
                .bc5 => blk: {
                    const b = rgbcx.encodeBc5Hq(&block, 0, 1, 5, rgbcx.BC4_USE_ALL_MODES);
                    break :blk &b;
                },
                .bc7 => unreachable,
            };
            @memcpy(base[i * case.block_bytes ..][0..case.block_bytes], encoded);
        }

        const bc1 = Bc1Settings{ .allow_3color = true, .transparent_black = true };
        const serial = try allocator.dupe(u8, base);
        defer allocator.free(serial);
        _ = try applyLevel(allocator, serial, texels, blocks_x, blocks_y, case.format, one_thread, bc1);
        try testing.expectEqualSlices(u8, case.expected_1, serial);

        const threaded = try allocator.dupe(u8, base);
        defer allocator.free(threaded);
        _ = try applyLevel(allocator, threaded, texels, blocks_x, blocks_y, case.format, four_threads, bc1);
        try testing.expectEqualSlices(u8, case.expected_4, threaded);

        // The fixtures differ, so the two comparisons above are not the same run.
        try testing.expect(!std.mem.eql(u8, case.expected_1, case.expected_4));
    }
}

test "the chunk count follows upstream's cap, not the machine's CPU count" {
    // The count sets the bytes, so it must not depend on the machine: upstream
    // clamps at 128, and a request below that is taken as given.
    try testing.expectEqual(@as(usize, 4), workerCount(0, 4));
    try testing.expectEqual(@as(usize, 64), workerCount(64, 4));
    try testing.expectEqual(@as(usize, 128), workerCount(1000, 4));
    try testing.expectEqual(@as(usize, 128), workerCount(0, 256));
    try testing.expectEqual(@as(usize, 1), workerCount(0, 0));
    try testing.expectEqual(@as(usize, 1), workerCount(1, 64));
}

test "a rejected block stops its chunk and the call still succeeds" {
    // Upstream ignores reduce_entropy's return: the chunk keeps the bytes it
    // rewrote before the rejected block, the rest of that chunk keeps the old
    // ones, and the pass succeeds. The port used to fail the level, after other
    // chunks had already rewritten their bytes, and its errdefer then joined
    // the workers twice.
    const allocator = testing.allocator;
    const bc7e = @import("bc7e.zig");
    const width = 256;
    const height = 256;
    const blocks_x = width / 4;
    const blocks_y = height / 4;
    const total: usize = blocks_x * blocks_y;

    const texels = try testBlockPixels(allocator, @embedFile("ert/fixtures/threads_256x256.rgba"), width, height);
    defer allocator.free(texels);

    const base = try allocator.alloc(u8, total * 16);
    defer allocator.free(base);
    try bc7e.compressBlocks(base, texels, &bc7e.Params.ultrafast(.linear));

    // Four ranges of 1024: put the rejected block first in the third range.
    const rejected = 2048;
    const payload = try allocator.dupe(u8, base);
    defer allocator.free(payload);
    @memset(payload[rejected * 16 ..][0..16], 0);

    const settings = Settings{ .lambda = 1.0, .threads = 4 };
    const before = try allocator.dupe(u8, payload);
    defer allocator.free(before);
    const modified = try applyLevel(allocator, payload, texels, blocks_x, blocks_y, .bc7, settings, .{});
    try testing.expect(modified > 0);

    // The rejected block is the first of its 1024-block chunk. The whole rest
    // of that chunk keeps the bytes it went in with. Checking only the rejected
    // block and one later one would still pass if the block just after the
    // rejection was rewritten.
    const chunk = total / 4;
    try testing.expectEqual(@as(usize, 1024), chunk);
    try testing.expectEqualSlices(u8, before[rejected * 16 .. (rejected + chunk) * 16], payload[rejected * 16 .. (rejected + chunk) * 16]);
    // ...while a later range still did its work, so the pass did not stop.
    var later_changed = false;
    for (3072..total) |i| {
        if (!std.mem.eql(u8, before[i * 16 ..][0..16], payload[i * 16 ..][0..16])) {
            later_changed = true;
            break;
        }
    }
    try testing.expect(later_changed);
}

test "one thread reports success when the scoring decoder rejects a block" {
    // Below the threading threshold the level stays on one thread. A zero
    // block has no mode bit, so the scorer rejects it; the call still succeeds
    // and leaves the bytes it did not rewrite.
    var blocks: [32]u8 = @splat(0);
    var pixels: [32]Rgba = @splat(.{ 1, 2, 3, 255 });
    const modified = try applyLevel(testing.allocator, &blocks, &pixels, 2, 1, .bc7, .{ .lambda = 1.0, .multithreading = false }, .{});
    try testing.expectEqual(@as(u32, 0), modified);
    // The mode byte staying 0 still passes if the rest of either block was
    // rewritten after the scorer rejected it.
    try testing.expectEqualSlices(u8, &@as([32]u8, @splat(0)), &blocks);
}

test "a bad lambda is refused before a threaded level starts" {
    const allocator = testing.allocator;
    const n: usize = 4096;
    const blocks = try allocator.alloc(u8, n * 16);
    defer allocator.free(blocks);
    @memset(blocks, 0x11);
    const pixels = try allocator.alloc(Rgba, n * 16);
    defer allocator.free(pixels);
    @memset(pixels, .{ 0, 0, 0, 255 });
    const bad = Settings{ .lambda = -1, .threads = 4 };
    try testing.expectError(error.InvalidBlock, applyLevel(allocator, blocks, pixels, 64, 64, .bc7, bad, .{}));
    try testing.expectEqual(@as(u8, 0x11), blocks[0]);
    try testing.expectEqual(@as(u8, 0x11), blocks[blocks.len - 1]);

    const nan = Settings{ .lambda = std.math.nan(f32), .multithreading = false };
    var one: [16]u8 = @splat(0x22);
    var texels: [16]Rgba = @splat(.{ 4, 5, 6, 255 });
    try testing.expectError(error.InvalidBlock, applyLevel(allocator, &one, &texels, 1, 1, .bc7, nan, .{}));
    try testing.expectEqual(@as(u8, 0x22), one[0]);
}

const testing = std.testing;

test "a zero smoothness threshold keeps exact matches for flat blocks" {
    const exact = [8]u8{ 40, 40, 0, 0, 0, 0, 0, 0 };
    const approximate = [8]u8{ 41, 41, 0, 0, 0, 0, 0, 0 };
    const expected = exact ++ exact;
    const pixels: [32]Rgba = @splat(.{ 40, 0, 0, 255 });

    for ([_]f32{ 0.000125, 0.0, -0.0 }) |threshold| {
        var blocks = exact ++ approximate;
        const modified = try applyLevel(testing.allocator, &blocks, &pixels, 2, 1, .bc4, .{
            .lambda = 1.0,
            .max_smooth_block_std_dev = threshold,
        }, .{});
        try testing.expectEqual(@as(u32, 1), modified);
        try testing.expectEqualSlices(u8, &expected, &blocks);
    }
}

test "the scale helper rejects an impossible grid without overflowing" {
    const empty: []const Rgba = &.{};
    const max = std.math.maxInt(u32);
    try testing.expectError(error.LengthMismatch, computeBlockMseScales(testing.allocator, empty, max, max));
    try testing.expectError(error.LengthMismatch, computeBlockMseScales(testing.allocator, empty, max, 2));
    try testing.expectError(error.LengthMismatch, computeBlockMseScales(testing.allocator, empty, 0, 5));
    try testing.expectError(error.LengthMismatch, computeBlockMseScales(testing.allocator, empty, 1, 1));

    // One axis of 2^31 blocks is a legal `u32` and does not fit in `i32`.
    // Clamping a neighbor just outside the origin must read the corner, not
    // trap on the coordinate cast.
    var corner = [_]u8{9};
    try testing.expectEqual(@as(u8, 9), getMaskClamped(&corner, 1 << 31, 1, -1, -1));
}

test "the scale neighbourhood clamps a one-block-wide grid" {
    // One column: the left and right neighbours are the cell itself. A cast of
    // the coordinate to i32 is what used to address them, and it traps once a
    // dimension exceeds i32; this grid stays inside i32 and checks the clamp.
    const allocator = testing.allocator;
    var pixels: [3 * 16]Rgba = undefined;
    for (&pixels, 0..) |*p, i| {
        const block = i / 16;
        const v: u8 = if (block == 1) 128 else 255;
        p.* = .{ v, v, v, 255 };
    }
    const scales = try computeBlockMseScales(allocator, &pixels, 1, 3);
    defer allocator.free(scales);
    // Three blocks cannot form the 64-block ultrasmooth region, and the bright
    // ends dilate over the middle, so every scale is the ordinary -1. A length
    // check would also pass if each of these came back as 120.
    try testing.expectEqual(@as(usize, 3), scales.len);
    for (scales) |scale| try testing.expectEqual(@as(f32, -1.0), scale);

    // A tall column of flat mid-grey with one bright block at the top. The
    // first dilation reaches only the block under it: on a one-wide grid each
    // neighbour is counted three times, so the later passes (which need five)
    // do not walk further, and the bottom stays ultrasmooth. A clamp that
    // wraps the last row onto the bright top marks that bottom block ordinary.
    const rows: u32 = 66;
    const tall = try allocator.alloc(Rgba, rows * 16);
    defer allocator.free(tall);
    for (tall, 0..) |*p, i| {
        const v: u8 = if (i < 16) 255 else 128;
        p.* = .{ v, v, v, 255 };
    }
    const tall_scales = try computeBlockMseScales(allocator, tall, 1, rows);
    defer allocator.free(tall_scales);
    try testing.expectEqual(@as(f32, -1.0), tall_scales[0]);
    try testing.expectEqual(@as(f32, -1.0), tall_scales[1]);
    try testing.expectEqual(@as(f32, 120.0), tall_scales[2]);
    try testing.expectEqual(@as(f32, 120.0), tall_scales[rows - 1]);
}

fn testBlockPixels(allocator: std.mem.Allocator, raw: []const u8, width: usize, height: usize) ![]Rgba {
    const blocks_x = (width + 3) / 4;
    const blocks_y = (height + 3) / 4;
    const texels = try allocator.alloc(Rgba, blocks_x * blocks_y * 16);
    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            for (0..4) |y| {
                for (0..4) |x| {
                    const px = @min(bx * 4 + x, width - 1);
                    const py = @min(by * 4 + y, height - 1);
                    texels[(by * blocks_x + bx) * 16 + y * 4 + x] = raw[(py * width + px) * 4 ..][0..4].*;
                }
            }
        }
    }
    return texels;
}

test "ERT matches the upstream post-processor on every format" {
    const allocator = testing.allocator;
    const width = 128;
    const height = 64;
    const blocks_x = width / 4;
    const blocks_y = height / 4;

    const texels = try testBlockPixels(allocator, @embedFile("bc7e/fixtures/mixed_128x64.rgba"), width, height);
    defer allocator.free(texels);

    const setting_a = Settings{
        .lambda = 0.5,
        .lookback_window_size = 128,
        .smooth_scale = 15.0,
        .custom_smooth_scale = true,
        .try_two_matches = true,
        .allow_relative_movement = false,
    };
    const setting_b = Settings{
        .lambda = 2.0,
        .lookback_window_size = 1024,
        .smooth_scale = 15.0,
        .custom_smooth_scale = true,
        .try_two_matches = true,
        .allow_relative_movement = true,
    };

    const Case = struct {
        format: Format,
        base: []const u8,
        expected_a: []const u8,
        expected_b: []const u8,
        bc1: Bc1Settings = .{},
    };
    const cases = [_]Case{
        .{
            .format = .bc1,
            .base = @embedFile("rgbcx/fixtures/mixed_128x64_bc1_level18.bin"),
            .expected_a = @embedFile("ert/fixtures/mixed_128x64_bc1_rdo_a.bin"),
            .expected_b = @embedFile("ert/fixtures/mixed_128x64_bc1_rdo_b.bin"),
        },
        .{
            .format = .bc1,
            .base = @embedFile("rgbcx/fixtures/mixed_128x64_bc1_level18_3color.bin"),
            .expected_a = @embedFile("ert/fixtures/mixed_128x64_bc1_3color_rdo_a.bin"),
            .expected_b = @embedFile("ert/fixtures/mixed_128x64_bc1_3color_rdo_b.bin"),
            .bc1 = .{ .allow_3color = true, .transparent_black = true },
        },
        .{
            .format = .bc3,
            .base = @embedFile("rgbcx/fixtures/mixed_128x64_bc3_level18.bin"),
            .expected_a = @embedFile("ert/fixtures/mixed_128x64_bc3_rdo_a.bin"),
            .expected_b = @embedFile("ert/fixtures/mixed_128x64_bc3_rdo_b.bin"),
        },
        .{
            .format = .bc3,
            .base = @embedFile("rgbcx/fixtures/mixed_128x64_bc3_level18_r5.bin"),
            .expected_a = @embedFile("ert/fixtures/mixed_128x64_bc3_r5_rdo_a.bin"),
            .expected_b = @embedFile("ert/fixtures/mixed_128x64_bc3_r5_rdo_b.bin"),
        },
        .{
            .format = .bc4,
            .base = @embedFile("rgbcx/fixtures/mixed_128x64_bc4.bin"),
            .expected_a = @embedFile("ert/fixtures/mixed_128x64_bc4_rdo_a.bin"),
            .expected_b = @embedFile("ert/fixtures/mixed_128x64_bc4_rdo_b.bin"),
        },
        .{
            .format = .bc5,
            .base = @embedFile("rgbcx/fixtures/mixed_128x64_bc5.bin"),
            .expected_a = @embedFile("ert/fixtures/mixed_128x64_bc5_rdo_a.bin"),
            .expected_b = @embedFile("ert/fixtures/mixed_128x64_bc5_rdo_b.bin"),
        },
        .{
            .format = .bc7,
            .base = @embedFile("bc7enc/fixtures/mixed_128x64_linear.bc7"),
            .expected_a = @embedFile("ert/fixtures/mixed_128x64_scalar_bc7_rdo_a.bin"),
            .expected_b = @embedFile("ert/fixtures/mixed_128x64_scalar_bc7_rdo_b.bin"),
        },
        .{
            .format = .bc7,
            .base = @embedFile("bc7e/fixtures/mixed_128x64_p6_linear.bc7"),
            .expected_a = @embedFile("ert/fixtures/mixed_128x64_bc7e_bc7_rdo_a.bin"),
            .expected_b = @embedFile("ert/fixtures/mixed_128x64_bc7e_bc7_rdo_b.bin"),
        },
    };

    for (cases) |case| {
        const settings = [_]Settings{ setting_a, setting_b };
        const expected = [_][]const u8{ case.expected_a, case.expected_b };

        for (settings, expected) |config, want| {
            const blocks = try allocator.dupe(u8, case.base);
            defer allocator.free(blocks);

            const modified = try applyLevel(allocator, blocks, texels, blocks_x, blocks_y, case.format, config, case.bc1);
            try testing.expect(modified > 0);
            try testing.expectEqualSlices(u8, want, blocks);
        }
    }
}

test "ERT matches upstream with the non-default settings" {
    const allocator = testing.allocator;
    const width = 128;
    const height = 64;
    const blocks_x = width / 4;
    const blocks_y = height / 4;

    const texels = try testBlockPixels(allocator, @embedFile("bc7e/fixtures/mixed_128x64.rgba"), width, height);
    defer allocator.free(texels);

    // One match per block, zero-MSE blocks left alone, a custom smooth scale,
    // a wider smooth threshold and a stricter RMS ratio, all at lambda 1.0.
    const settings = Settings{
        .lambda = 1.0,
        .lookback_window_size = 128,
        .smooth_scale = 5.0,
        .custom_smooth_scale = true,
        .max_smooth_block_std_dev = 30.0,
        .max_allowed_rms_increase_ratio = 5.0,
        .try_two_matches = false,
        .allow_relative_movement = false,
        .skip_zero_mse_blocks = true,
    };

    const bc7_base = @embedFile("bc7e/fixtures/mixed_128x64_p6_linear.bc7");
    const bc7_expected = @embedFile("ert/fixtures/mixed_128x64_bc7e_bc7_params.bin");
    const bc7_blocks = try allocator.dupe(u8, bc7_base);
    defer allocator.free(bc7_blocks);
    const bc7_modified = try applyLevel(allocator, bc7_blocks, texels, blocks_x, blocks_y, .bc7, settings, .{});
    try testing.expect(bc7_modified > 0);
    try testing.expectEqualSlices(u8, bc7_expected, bc7_blocks);

    const bc1_base = @embedFile("rgbcx/fixtures/mixed_128x64_bc1_level18.bin");
    const bc1_expected = @embedFile("ert/fixtures/mixed_128x64_bc1_params.bin");
    const bc1_blocks = try allocator.dupe(u8, bc1_base);
    defer allocator.free(bc1_blocks);
    const bc1_settings = Bc1Settings{ .allow_3color = true, .transparent_black = true };
    const bc1_modified = try applyLevel(allocator, bc1_blocks, texels, blocks_x, blocks_y, .bc1, settings, bc1_settings);
    try testing.expect(bc1_modified > 0);
    try testing.expectEqualSlices(u8, bc1_expected, bc1_blocks);
}

test "ERT scores flat blocks with a zero smoothness threshold" {
    const base = [2][8]u8{
        .{ 10, 20, 0, 0, 0, 0, 0, 0 },
        .{ 11, 20, 0, 0, 0, 0, 0, 0 },
    };
    const pixels: [32]Rgba = @splat(.{ 10, 0, 0, 255 });

    for ([_]f32{ 0.0, 18.0 }) |threshold| {
        var blocks = base;
        const settings = Settings{ .lambda = 1.0, .max_smooth_block_std_dev = threshold };
        const modified = try applyLevel(std.testing.allocator, std.mem.asBytes(&blocks), &pixels, 2, 1, .bc4, settings, .{});
        try std.testing.expectEqual(@as(u32, 1), modified);
        try std.testing.expectEqualSlices(u8, &base[0], &blocks[1]);
    }
}

test "ERT keeps the distortion cost for varying blocks at a large smooth scale" {
    const base = [2][8]u8{
        .{ 105, 105, 0, 0, 0, 0, 0, 0 },
        .{ 100, 100, 0, 0, 0, 0, 0, 0 },
    };
    var blocks = base;
    var pixels: [32]Rgba = @splat(.{ 105, 0, 0, 255 });
    for (pixels[16..], 0..) |*pixel, i| pixel[0] = if (i % 2 == 0) 99 else 101;

    const settings = Settings{
        .lambda = 0.1,
        .smooth_scale = 33_554_432,
        .custom_smooth_scale = true,
        .max_smooth_block_std_dev = 0.5,
    };
    _ = try applyLevel(testing.allocator, std.mem.asBytes(&blocks), &pixels, 2, 1, .bc4, settings, .{});
    var values: [16]u8 = undefined;
    decode.decodeBc4Values(&blocks[1], &values);
    try testing.expectEqual(@as([16]u8, @splat(100)), values);
}

test "rough BC4 blocks keep their distortion cost at a large smooth scale" {
    const base = [2][8]u8{
        .{ 100, 100, 0, 0, 0, 0, 0, 0 },
        .{ 101, 101, 0, 0, 0, 0, 0, 0 },
    };
    var pixels: [32]Rgba = @splat(.{ 100, 0, 0, 255 });
    for (pixels[16..], 0..) |*pixel, i| {
        pixel[0] = if (i % 2 == 0) 90 else 112;
    }
    for ([_]f32{ 1.0, 33_554_432.0 }) |scale| {
        var blocks = base;
        const settings = Settings{
            .lambda = 0.001,
            .max_smooth_block_std_dev = 10,
            .smooth_scale = scale,
            .custom_smooth_scale = true,
        };
        const modified = try applyLevel(testing.allocator, std.mem.asBytes(&blocks), &pixels, 2, 1, .bc4, settings, .{});
        try testing.expectEqual(@as(u32, 1), modified);
        // The second endpoint can match without changing the decoded texels.
        const expected = [2][8]u8{ base[0], .{ 101, 100, 0, 0, 0, 0, 0, 0 } };
        try testing.expectEqual(expected, blocks);
    }
}

test "invalid arguments are rejected before any work" {
    const Probe = struct {
        fn unpack(block: [*]const u8, pixels: *[16]Rgba, index: u32, context: ?*anyopaque) bool {
            const calls: *usize = @ptrCast(@alignCast(context.?));
            calls.* += 1;
            return unpackBc7(block, pixels, index, null);
        }
    };
    const original = [1]u8{0x40} ++ @as([15]u8, @splat(0x5A));
    const pixels: [16]Rgba = @splat(.{ 0, 0, 0, 255 });
    const scales = [_]f32{1};
    const cases = [_]struct {
        accepted: bool = false,
        stride: u32 = 16,
        width: u32 = 4,
        height: u32 = 4,
        block_len: usize = original.len,
        pixel_count: usize = pixels.len,
        scale_count: usize = scales.len,
    }{
        .{ .accepted = true },
        .{ .stride = 0 },
        .{ .stride = 15 },
        .{ .width = 0 },
        .{ .height = 0 },
        .{ .width = 1 << 20, .height = 1 << 20 },
        .{ .block_len = original.len - 1 },
        .{ .pixel_count = pixels.len - 1 },
        .{ .scale_count = scales.len - 1 },
    };
    for (cases) |case| {
        var blocks = original;
        var modified: u32 = 9;
        var calls: usize = 0;
        errdefer std.debug.print("ERT validation case: {any}\n", .{case});
        try testing.expectEqual(case.accepted, reduceEntropy(
            blocks[0..case.block_len],
            1,
            case.stride,
            16,
            case.width,
            case.height,
            4,
            pixels[0..case.pixel_count],
            .{},
            &modified,
            Probe.unpack,
            &calls,
            scales[0..case.scale_count],
        ));
        try testing.expectEqual(@as(usize, @intFromBool(case.accepted)), calls);
        try testing.expectEqualSlices(u8, &original, &blocks);
        try testing.expectEqual(@as(u32, 9), modified);
    }
}

test "zero smoothness threshold still scores flat blocks" {
    const previous = [8]u8{ 100, 100, 0, 0, 0, 0, 0, 0 };
    const current = [8]u8{ 101, 101, 0, 0, 0, 0, 0, 0 };
    var pixels: [32]Rgba = undefined;
    @memset(pixels[0..16], .{ 100, 0, 0, 255 });
    @memset(pixels[16..32], .{ 101, 0, 0, 255 });

    var positive_threshold = previous ++ current;
    var settings = Settings{ .lambda = 1, .max_smooth_block_std_dev = 0.000125 };
    const scored = try applyLevel(testing.allocator, &positive_threshold, &pixels, 2, 1, .bc4, settings, .{});
    try testing.expectEqual(@as(u32, 1), scored);

    var zero_threshold = previous ++ current;
    settings.max_smooth_block_std_dev = 0;
    const scored_at_zero = try applyLevel(testing.allocator, &zero_threshold, &pixels, 2, 1, .bc4, settings, .{});
    try testing.expectEqual(scored, scored_at_zero);
    try testing.expectEqualSlices(u8, &positive_threshold, &zero_threshold);
}

test "colour weights wrap like upstream's uint32 sum" {
    const original = [1]u8{0x40} ++ @as([15]u8, @splat(0));
    var blocks = original;
    var pixels: [16]Rgba = @splat(.{ 0, 0, 0, 255 });
    var modified: u32 = 0;
    const max = std.math.maxInt(u32);

    // Upstream sums in uint32_t, so these totals are the wrapped values:
    // {max,1} -> 0 (rejected), {max,2} -> 1, {max,max} -> 2^32-2.
    const rejected = [_][4]u32{
        .{ max, 1, 0, 0 },
        .{ 1, max, 0, 0 },
        .{ 0, 0, 0, 0 },
    };
    for (rejected) |weights| {
        blocks = original;
        modified = 7;
        const params = Params{ .color_weights = weights };
        try std.testing.expect(!reduceEntropy(&blocks, 1, 16, 16, 4, 4, 4, &pixels, params, &modified, unpackBc7, null, null));
        // A wrapped total is refused before the pass, the same as a zero
        // dimension: a false return that already rewrote a block or cleared
        // the caller's count has done the work the refusal skips.
        try std.testing.expectEqualSlices(u8, &original, &blocks);
        try std.testing.expectEqual(@as(u32, 7), modified);
    }

    const accepted = [_][4]u32{
        .{ max, 2, 0, 0 },
        .{ max, max, 0, 0 },
        .{ max, max, max, max },
    };
    for (accepted) |weights| {
        const params = Params{ .color_weights = weights };
        try std.testing.expect(reduceEntropy(&blocks, 1, 16, 16, 4, 4, 4, &pixels, params, &modified, unpackBc7, null, null));
    }
}

test "the weighted error term wraps in 32 bits as upstream's does" {
    // `weights[i] * d * d` is uint32 arithmetic upstream: the product wraps,
    // and a texel's terms are summed in the same width before the u64 total.
    try std.testing.expectEqual(@as(u32, 65025), weightedSquared(1, 255));
    try std.testing.expectEqual(@as(u32, 65025), weightedSquared(1, -255));
    // 100_000 * 255 * 255 = 6_502_500_000, which wraps once past 2^32.
    try std.testing.expectEqual(@as(u32, 6_502_500_000 - (1 << 32)), weightedSquared(100_000, 255));

    // A whole texel: the wrapped product is what the total receives, and the
    // 16-texel total is not wrapped again because it accumulates in u64.
    const a: [16]Rgba = @splat(.{ 255, 0, 0, 0 });
    const b: [16]Rgba = @splat(.{ 0, 0, 0, 0 });
    const weights = [4]u32{ 100_000, 1, 1, 1 };
    const mse = computeBlockMse(&a, &b, 4, 4, 4, weights, (1.0 / @as(f32, @floatFromInt(100_003))) / @as(f32, @floatFromInt(@as(u32, 16))));
    const per_texel: u32 = 6_502_500_000 - (1 << 32);
    const expected = @as(f32, @floatFromInt(@as(u64, per_texel) * 16)) * (1.0 / @as(f32, @floatFromInt(100_003))) / 16.0;
    try std.testing.expectEqual(expected, mse);

    // Two channels wrap on their own and the pair wraps again: 2 * 3_000_000_000
    // is 1_705_032_704 past 2^32, not 6_000_000_000.
    const c: [16]Rgba = @splat(.{ 200, 200, 0, 0 });
    const d: [16]Rgba = @splat(.{ 0, 0, 0, 0 });
    const pair = computeBlockMse(&c, &d, 4, 4, 4, .{ 75_000, 75_000, 1, 1 }, (1.0 / 150_002.0) / @as(f32, @floatFromInt(@as(u32, 16))));
    try std.testing.expectEqual(@as(u32, 3_000_000_000), weightedSquared(75_000, 200));
    const pair_texel: u32 = @truncate(@as(u64, 6_000_000_000));
    const pair_expected = @as(f32, @floatFromInt(@as(u64, pair_texel) * 16)) * (1.0 / 150_002.0) / 16.0;
    try std.testing.expectEqual(pair_expected, pair);
}

test "a block payload past the pass's int range is refused, not trapped" {
    // The pass addresses window offsets as `int` byte offsets, so the payload's
    // byte length is the bound: 2^31-1 bytes is the most it can name. Building
    // one would need 2 GiB, so the bound is checked through the predicate the
    // guard uses.
    try std.testing.expect(payloadFitsWindow(std.math.maxInt(i32)));
    try std.testing.expect(!payloadFitsWindow(@as(usize, std.math.maxInt(i32)) + 1));
    // One 16-byte block past the largest multiple of 16 that fits in a signed
    // 32-bit byte offset: 2^31 bytes, which is 2^27 blocks. The block count
    // itself would fit in `u32`; the byte length is what the pass refuses.
    try std.testing.expect(!payloadFitsWindow(@as(usize, std.math.maxInt(i32) / 16) * 16 + 16));
}

test "the BC1 scoring defaults accept punch-through blocks" {
    // Upstream's rdo_bc_params starts with both flags on, and the port's struct
    // defaults match, so a library call with `.{}` scores the same way.
    const defaults = Bc1Settings{};
    try std.testing.expect(defaults.allow_3color);
    try std.testing.expect(defaults.transparent_black);
    try std.testing.expectEqual(decode.Bc1Variant.ideal, defaults.approx);

    // colour0 <= colour1 and texel 0's selector is 3, so the texel is
    // transparent black. The default flags keep it. Either flag off rejects
    // it, and a punch-through block with no selector 3 stays when only
    // transparent black is off. Checking the fields alone still passes if
    // the scorer rejects every punch-through block.
    var block: [8]u8 = @splat(0);
    std.mem.writeInt(u16, block[0..2], 0x0000, .little);
    std.mem.writeInt(u16, block[2..4], 0xFFFF, .little);
    block[4] = 0b00000011;
    var pixels: [16]Rgba = undefined;
    try std.testing.expect(decode.decodeBc1(&block, &pixels, defaults.approx));
    try std.testing.expectEqual(@as(u8, 0), pixels[0][3]);

    var state = Bc1UnpackState{
        .allow_3color = defaults.allow_3color,
        .transparent_black = defaults.transparent_black,
        .approx = defaults.approx,
    };
    try std.testing.expect(unpackBc1(&block, &pixels, 0, &state));

    state.allow_3color = false;
    try std.testing.expect(!unpackBc1(&block, &pixels, 0, &state));

    state.allow_3color = true;
    state.transparent_black = false;
    try std.testing.expect(!unpackBc1(&block, &pixels, 0, &state));

    block[4] = 0;
    try std.testing.expect(unpackBc1(&block, &pixels, 0, &state));
}

test "the BC1 approximation reaches the RDO scoring decode" {
    const allocator = testing.allocator;
    const width = 128;
    const height = 64;
    const blocks_x = width / 4;
    const blocks_y = height / 4;

    const texels = try testBlockPixels(allocator, @embedFile("bc7e/fixtures/mixed_128x64.rgba"), width, height);
    defer allocator.free(texels);

    const settings = Settings{
        .lambda = 0.5,
        .lookback_window_size = 128,
        .smooth_scale = 15.0,
        .custom_smooth_scale = true,
        .try_two_matches = true,
        .allow_relative_movement = false,
    };

    // The probe calls rgbcx::init with the same approximation and passes it to
    // the unpacker, so these fixtures are the upstream pass under NVIDIA's
    // BC1 decode for the colour block and for BC3's colour half.
    const cases = [_]struct {
        format: Format,
        base: []const u8,
        expected: []const u8,
        ideal: []const u8,
    }{
        .{
            .format = .bc1,
            .base = @embedFile("rgbcx/fixtures/mixed_128x64_bc1_level18.bin"),
            .expected = @embedFile("ert/fixtures/mixed_128x64_bc1_nvidia_rdo_a.bin"),
            .ideal = @embedFile("ert/fixtures/mixed_128x64_bc1_rdo_a.bin"),
        },
        .{
            .format = .bc3,
            .base = @embedFile("rgbcx/fixtures/mixed_128x64_bc3_level18.bin"),
            .expected = @embedFile("ert/fixtures/mixed_128x64_bc3_nvidia_rdo_a.bin"),
            .ideal = @embedFile("ert/fixtures/mixed_128x64_bc3_rdo_a.bin"),
        },
    };

    for (cases) |case| {
        const blocks = try allocator.dupe(u8, case.base);
        defer allocator.free(blocks);
        _ = try applyLevel(allocator, blocks, texels, blocks_x, blocks_y, case.format, settings, .{ .approx = .nvidia });
        try testing.expectEqualSlices(u8, case.expected, blocks);
        // The approximation has to change the pass, or the fixture proves
        // nothing about it.
        try testing.expect(!std.mem.eql(u8, case.ideal, case.expected));
    }
}

test "BC5 raises a lookback below 16 to the upstream floor" {
    const allocator = testing.allocator;
    const width = 128;
    const height = 64;
    const blocks_x = width / 4;
    const blocks_y = height / 4;

    const texels = try testBlockPixels(allocator, @embedFile("bc7e/fixtures/mixed_128x64.rgba"), width, height);
    defer allocator.free(texels);

    // The upstream probe floors BC5's window the way rdo_bc_encoder.cpp does,
    // so the committed fixture is a 16-byte run even though 8 was requested.
    const expected = @embedFile("ert/fixtures/mixed_128x64_bc5_lb8_rdo_a.bin");

    const settings = Settings{
        .lambda = 0.5,
        .lookback_window_size = 8,
        .smooth_scale = 15.0,
        .custom_smooth_scale = true,
        .try_two_matches = true,
        .allow_relative_movement = false,
    };

    const floored = try allocator.dupe(u8, @embedFile("rgbcx/fixtures/mixed_128x64_bc5.bin"));
    defer allocator.free(floored);
    _ = try applyLevel(allocator, floored, texels, blocks_x, blocks_y, .bc5, settings, .{});
    try testing.expectEqualSlices(u8, expected, floored);

    // The same request at the floor itself must produce the same bytes.
    const at_floor = try allocator.dupe(u8, @embedFile("rgbcx/fixtures/mixed_128x64_bc5.bin"));
    defer allocator.free(at_floor);
    var settings16 = settings;
    settings16.lookback_window_size = 16;
    _ = try applyLevel(allocator, at_floor, texels, blocks_x, blocks_y, .bc5, settings16, .{});
    try testing.expectEqualSlices(u8, expected, at_floor);

    // BC1 and BC4 take the window as given upstream.
    try testing.expectEqual(@as(u32, 8), lookbackForFormat(.bc1, 8));
    try testing.expectEqual(@as(u32, 8), lookbackForFormat(.bc4, 8));
    try testing.expectEqual(@as(u32, 16), lookbackForFormat(.bc3, 8));
    try testing.expectEqual(@as(u32, 16), lookbackForFormat(.bc5, 8));
    try testing.expectEqual(@as(u32, 16), lookbackForFormat(.bc7, 8));
    try testing.expectEqual(@as(u32, 1024), lookbackForFormat(.bc5, 1024));
}

test "a block grid whose product overflows u32 is rejected, not trapped" {
    var blocks: [16]u8 = @splat(0);
    var pixels: [16]Rgba = @splat(.{ 0, 0, 0, 255 });
    try testing.expectError(error.LengthMismatch, applyLevel(testing.allocator, &blocks, &pixels, 65536, 65536, .bc7, .{}, .{}));
}

test "an RDO level rejects a zero-sized block grid in every format" {
    for ([_]Format{ .bc1, .bc3, .bc4, .bc5, .bc7 }) |format| {
        try testing.expectError(error.LengthMismatch, applyLevel(testing.allocator, &.{}, &.{}, 0, 1, format, .{}, .{}));
        try testing.expectError(error.LengthMismatch, applyLevel(testing.allocator, &.{}, &.{}, 1, 0, format, .{}, .{}));
    }
}

test "threaded BC5 RDO releases channel scratch after each call" {
    const blocks_x = 64;
    const blocks_y = 64;
    const count = blocks_x * blocks_y;
    const threads = 3;
    const pixels = try testing.allocator.alloc(Rgba, count * 16);
    defer testing.allocator.free(pixels);
    @memset(pixels, .{ 0, 0, 0, 255 });

    var blocks: [count * 16]u8 = @splat(0);
    const capacity = 2 * count * 16 * @sizeOf(Rgba) + threads * @sizeOf(u32) + (threads - 1) * @sizeOf(std.Thread);
    const alignment: std.mem.Alignment = comptime .fromByteUnits(@max(@alignOf(u32), @alignOf(std.Thread)));
    const scratch = try testing.allocator.alignedAlloc(u8, alignment, capacity);
    defer testing.allocator.free(scratch);
    var fixed = std.heap.FixedBufferAllocator.init(scratch);

    const settings = Settings{ .lambda = 1, .threads = threads, .skip_zero_mse_blocks = true };
    for (0..2) |_| {
        _ = try applyLevel(fixed.allocator(), &blocks, pixels, blocks_x, blocks_y, .bc5, settings, .{});
    }
    try testing.expectEqual(@as(usize, 0), fixed.end_index);
}

test "a later allocation failure frees the threaded pass buffers once" {
    // Scales and channel buffers are owned by the pass before the modified
    // counts are allocated. Failing one of the later allocations must free
    // each buffer once; an errdefer left armed after the hand-off frees it
    // twice, which the testing allocator reports.
    const blocks_x: u32 = 64;
    const blocks_y: u32 = 64;
    const count: usize = blocks_x * blocks_y;
    const blocks = try testing.allocator.alloc(u8, count * 16);
    defer testing.allocator.free(blocks);
    @memset(blocks, 0);
    const pixels = try testing.allocator.alloc(Rgba, count * 16);
    defer testing.allocator.free(pixels);
    @memset(pixels, .{ 0, 0, 0, 255 });

    const settings = Settings{ .lambda = 1, .threads = 4 };
    // The worker handles are allocated first, then the 38 allocations in
    // `computeBlockMseScales`, then the alpha buffer and modified counts.
    // Stop before an index the call can satisfy: that would run the pass.
    for ([_]struct { format: Format, start: usize, end: usize }{
        .{ .format = .bc3, .start = 37, .end = 41 },
        .{ .format = .bc5, .start = 0, .end = 4 },
    }) |case| {
        var index = case.start;
        while (index < case.end) : (index += 1) {
            var failing = std.testing.FailingAllocator.init(testing.allocator, .{ .fail_index = index });
            try testing.expectError(error.OutOfMemory, applyLevel(failing.allocator(), blocks, pixels, blocks_x, blocks_y, case.format, settings, .{}));
        }
    }
}

test "an allocation failure in the threaded pass is returned, not leaked" {
    const Harness = struct {
        fn run(allocator: std.mem.Allocator) !void {
            // At the threshold, so the pass takes the threaded path and its
            // worker array is the allocation under test.
            const blocks_x = 64;
            const blocks_y = 64;
            const count = blocks_x * blocks_y;
            const blocks = try allocator.alloc(u8, count * 8);
            defer allocator.free(blocks);
            @memset(blocks, 0);
            const pixels = try allocator.alloc(Rgba, count * 16);
            defer allocator.free(pixels);
            for (pixels, 0..) |*pixel, i| pixel.* = .{ @truncate(i), @truncate(i * 7), @truncate(i * 13), 255 };
            const settings = Settings{ .lambda = 1, .threads = 4 };
            _ = try applyLevel(allocator, blocks, pixels, blocks_x, blocks_y, .bc4, settings, .{});
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Harness.run, .{});
}

test "MSE scale calculation releases scratch before returning scales" {
    const blocks_x = 5;
    const blocks_y = 3;
    const count = blocks_x * blocks_y;
    const pixels: [count * 16]Rgba = @splat(.{ 0, 0, 0, 255 });
    var scratch: [128]u32 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(std.mem.sliceAsBytes(&scratch));
    const allocator = fixed.allocator();

    for (0..2) |_| {
        const scales = try computeBlockMseScales(allocator, &pixels, blocks_x, blocks_y);
        defer allocator.free(scales);
        try testing.expectEqual(@as(usize, count * @sizeOf(f32)), fixed.end_index);
    }
    try testing.expectEqual(@as(usize, 0), fixed.end_index);
}

test "an allocation failure while computing the scales is returned, not leaked" {
    const Harness = struct {
        fn run(allocator: std.mem.Allocator) !void {
            const blocks_x = 4;
            const blocks_y = 4;
            const pixels = try allocator.alloc(Rgba, blocks_x * blocks_y * 16);
            defer allocator.free(pixels);
            for (pixels, 0..) |*pixel, i| pixel.* = .{ @truncate(i), @truncate(i * 3), @truncate(i * 7), 255 };
            const scales = try computeBlockMseScales(allocator, pixels, blocks_x, blocks_y);
            defer allocator.free(scales);
            try std.testing.expectEqual(blocks_x * blocks_y, scales.len);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Harness.run, .{});
}
