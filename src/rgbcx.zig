//! BC1-BC5 block encoders, ported from rgbcx.cpp.
//!
//! Original: rgbcx.cpp, Copyright (c) 2020-2021 Richard Geldreich, Jr., MIT
//! licence or public domain. See LICENSES/MIT.txt, LICENSES/Unlicense.txt and
//! NOTICE.
//!
//! BC1 has the upstream level encoder (19 published levels), the three-colour
//! and transparent-black flags, and the level-independent flag entry point.
//! BC3 is BC4 alpha plus BC1 colour. BC4 has two encoders: a fast one that
//! always uses the 8-value endpoint order, and an HQ one that searches a
//! radius around the block's min/max in both the 6- and 8-value modes. The
//! tool's defaults are the upstream command-line tool's (search radius 5, both
//! modes); `--bc45-hq`, `--bc45-modes` and `--bc45-radius` vary them. BC5 is
//! two BC4 channels.

const std = @import("std");

// Upstream's values: bit 0 selects the 8-value endpoint order, bit 1 the
// 6-value order (rgbcx.h). `BC4_USE_MODE6_FLAG` is 2, not 1.
pub const BC4_USE_MODE8_FLAG: u32 = 1;
pub const BC4_USE_MODE6_FLAG: u32 = 2;
pub const BC4_USE_ALL_MODES: u32 = 3;
pub const BC4_DEFAULT_SEARCH_RAD: u32 = 3;

pub const Bc4Result = struct {
    block: [8]u8,
    err: u32,
};

fn squarei(v: i32) u32 {
    return @intCast(v * v);
}

fn blockValues(l: u32, h: u32, values: *[8]u8) void {
    if (l > h) {
        values[0] = @intCast(l);
        values[1] = @intCast(h);
        values[2] = @intCast((l * 6 + h) / 7);
        values[3] = @intCast((l * 5 + h * 2) / 7);
        values[4] = @intCast((l * 4 + h * 3) / 7);
        values[5] = @intCast((l * 3 + h * 4) / 7);
        values[6] = @intCast((l * 2 + h * 5) / 7);
        values[7] = @intCast((l + h * 6) / 7);
    } else {
        values[0] = @intCast(l);
        values[1] = @intCast(h);
        values[2] = @intCast((l * 4 + h) / 5);
        values[3] = @intCast((l * 3 + h * 2) / 5);
        values[4] = @intCast((l * 2 + h * 3) / 5);
        values[5] = @intCast((l + h * 4) / 5);
        values[6] = 0;
        values[7] = 255;
    }
}

fn setSelectors(block: *[8]u8, selectors: *const [16]u8) void {
    var bits: u64 = 0;
    for (selectors, 0..) |selector, i| bits |= @as(u64, selector) << @intCast(i * 3);
    for (0..6) |i| block[2 + i] = @intCast((bits >> @intCast(i * 8)) & 0xFF);
}

const tran0 = [8]u32{ 1, 7, 6, 5, 4, 3, 2, 0 };
const tran1 = [8]u32{ 1 << 3, 7 << 3, 6 << 3, 5 << 3, 4 << 3, 3 << 3, 2 << 3, 0 };
const tran2 = [8]u32{ 1 << 6, 7 << 6, 6 << 6, 5 << 6, 4 << 6, 3 << 6, 2 << 6, 0 };
const tran3 = [8]u32{ 1 << 9, 7 << 9, 6 << 9, 5 << 9, 4 << 9, 3 << 9, 2 << 9, 0 };

fn thresholdIndex(v: i32, thresholds: [7]i32) usize {
    var index: usize = 0;
    for (thresholds) |t| {
        if (v >= t) index += 1;
    }
    return index;
}

/// The fast BC4 encoder: endpoints are the block's max and min, and the
/// selectors come from a threshold test that is exact for all inputs.
pub fn encodeBc4Basic(pixels: *const [16]u8) [8]u8 {
    var min_v: u32 = 255;
    var max_v: u32 = 0;
    for (pixels) |v| {
        min_v = @min(min_v, v);
        max_v = @max(max_v, v);
    }

    var block: [8]u8 = undefined;
    block[0] = @intCast(max_v);
    block[1] = @intCast(min_v);
    if (min_v == max_v) {
        @memset(block[2..8], 0);
        return block;
    }

    const delta: i32 = @intCast(max_v - min_v);
    const thresholds = [7]i32{
        delta * 13,
        delta * 11,
        delta * 9,
        delta * 7,
        delta * 5,
        delta * 3,
        delta * 1,
    };
    const bias: i32 = 4 - @as(i32, @intCast(min_v)) * 14;

    var a: [4]u64 = .{ 0, 0, 0, 0 };
    for (0..4) |row| {
        for (0..4) |col| {
            const value = pixels[row * 4 + col];
            const v: i32 = @as(i32, value) * 14 + bias;
            const index = thresholdIndex(v, thresholds);
            const shift: u6 = @intCast(row * 12);
            a[col] |= @as(u64, switch (col) {
                0 => tran0[index],
                1 => tran1[index],
                2 => tran2[index],
                else => tran3[index],
            }) << shift;
        }
    }

    const bits = a[0] | a[1] | a[2] | a[3];
    for (0..6) |i| block[2 + i] = @intCast((bits >> @intCast(i * 8)) & 0xFF);
    return block;
}

fn encodeBc4Constant(value: u32, mode_flags: u32) [8]u8 {
    var block: [8]u8 = @splat(0);
    if ((mode_flags & BC4_USE_MODE6_FLAG) != 0) {
        block[0] = @intCast(value);
        block[1] = @intCast(value);
    } else if (value > 0) {
        block[0] = @intCast(value);
        block[1] = @intCast(value - 1);
    } else {
        block = .{ 1, 0, 0x49, 0x92, 0x24, 0x49, 0x92, 0x24 };
    }
    return block;
}

/// The HQ BC4 encoder. Searches `search_rad` around the block's max/min in
/// each enabled endpoint mode and keeps the lowest squared error.
pub fn encodeBc4Hq(
    pixels: *const [16]u8,
    search_rad: u32,
    mode_flags: u32,
    force_selectors: ?*const [16]u8,
) Bc4Result {
    std.debug.assert(mode_flags & BC4_USE_ALL_MODES != 0);
    // A BC4 selector is a 3-bit field. Upstream indexes its value table with
    // the forced selector; a larger value is out of range.
    if (force_selectors) |forced| {
        for (forced) |sel| std.debug.assert(sel <= 7);
    }
    var min_v: u32 = 255;
    var max_v: u32 = 0;
    for (pixels) |v| {
        min_v = @min(min_v, v);
        max_v = @max(max_v, v);
    }

    if (min_v == max_v) {
        return .{ .block = encodeBc4Constant(min_v, mode_flags), .err = 0 };
    }

    var best_err: u32 = std.math.maxInt(u32);
    var best_block: [8]u8 = @splat(0);
    // A radius of 255 already reaches every endpoint value from any block, so
    // a larger request cannot add a candidate; clamping keeps the loop bounded
    // and the result identical.
    const rad: i32 = @intCast(@min(search_rad, 255));

    var mode: u32 = 0;
    while (mode < 2) : (mode += 1) {
        if ((mode_flags & (@as(u32, 1) << @intCast(mode))) == 0) continue;

        var lo_delta: i32 = -rad;
        while (lo_delta <= rad) : (lo_delta += 1) {
            var hi_delta: i32 = -rad;
            while (hi_delta <= rad) : (hi_delta += 1) {
                var e0 = std.math.clamp(@as(i32, @intCast(max_v)) + hi_delta, 0, 255);
                var e1 = std.math.clamp(@as(i32, @intCast(min_v)) + lo_delta, 0, 255);
                if (e0 == e1) continue;

                const alpha6 = e0 <= e1;
                if (mode == 0) {
                    if (alpha6) std.mem.swap(i32, &e0, &e1);
                } else if (!alpha6) {
                    std.mem.swap(i32, &e0, &e1);
                }

                var values: [8]u8 = undefined;
                blockValues(@intCast(e0), @intCast(e1), &values);

                var trial_err: u32 = 0;
                var selectors: [16]u8 = undefined;

                if (force_selectors) |forced| {
                    selectors = forced.*;
                    for (0..16) |i| {
                        const d = @as(i32, values[forced[i]]) - @as(i32, pixels[i]);
                        trial_err += squarei(d);
                    }
                } else {
                    for (0..16) |i| {
                        var best_index_err: u32 = std.math.maxInt(u32);
                        var best_index: u8 = 0;
                        for (0..8) |j| {
                            const d = @as(i32, values[j]) - @as(i32, pixels[i]);
                            const err = squarei(d);
                            if (err < best_index_err) {
                                best_index_err = err;
                                best_index = @intCast(j);
                                if (err == 0) break;
                            }
                        }
                        trial_err += best_index_err;
                        if (trial_err >= best_err) break;
                        selectors[i] = best_index;
                    }
                }

                if (trial_err < best_err) {
                    best_err = trial_err;
                    best_block[0] = @intCast(e0);
                    best_block[1] = @intCast(e1);
                    setSelectors(&best_block, &selectors);
                }
            }
        }
    }

    return .{ .block = best_block, .err = best_err };
}

/// BC5 with the HQ BC4 encoder on two channels.
pub fn encodeBc5Hq(pixels: *const [16][4]u8, chan0: usize, chan1: usize, search_rad: u32, mode_flags: u32) [16]u8 {
    std.debug.assert(chan0 < 4);
    std.debug.assert(chan1 < 4);
    var red: [16]u8 = undefined;
    var green: [16]u8 = undefined;
    for (pixels, 0..) |pixel, i| {
        red[i] = pixel[chan0];
        green[i] = pixel[chan1];
    }
    return encodeBc5HqFromChannels(&red, &green, search_rad, mode_flags);
}

test "the basic and HQ encoders agree on a block" {
    const pixels = [16]u8{ 0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120, 130, 140, 150 };
    const basic = encodeBc4Basic(&pixels);
    const hq = encodeBc4Hq(&pixels, 0, BC4_USE_ALL_MODES, null);
    try std.testing.expectEqualSlices(u8, &basic, &hq.block);
}

test "a constant block uses mode 6 when asked" {
    // The constant path reports error 0 without looking at the selectors, and
    // equal endpoints decode to the value for every selector. The block bytes
    // are what distinguishes the two modes, including black in the 8-value
    // order, which cannot store 0 as an endpoint above a smaller one.
    const decode = @import("decode.zig");
    const pixels: [16]u8 = @splat(37);
    const mode6 = encodeBc4Hq(&pixels, 5, BC4_USE_MODE6_FLAG, null);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 37, 37, 0, 0, 0, 0, 0, 0 }, &mode6.block);
    const mode8 = encodeBc4Hq(&pixels, 5, BC4_USE_MODE8_FLAG, null);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 37, 36, 0, 0, 0, 0, 0, 0 }, &mode8.block);
    // Both flags set takes the 6-value order; the 8-value block above would
    // also report error 0.
    const both = encodeBc4Hq(&pixels, 5, BC4_USE_ALL_MODES, null);
    try std.testing.expectEqualSlices(u8, &mode6.block, &both.block);

    const black: [16]u8 = @splat(0);
    const black6 = encodeBc4Hq(&black, 5, BC4_USE_MODE6_FLAG, null);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0, 0, 0, 0, 0, 0, 0, 0 }, &black6.block);
    const black8 = encodeBc4Hq(&black, 5, BC4_USE_MODE8_FLAG, null);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 1, 0, 0x49, 0x92, 0x24, 0x49, 0x92, 0x24 }, &black8.block);

    var values: [16]u8 = undefined;
    for ([_][8]u8{ mode6.block, mode8.block }, [_]u8{ 37, 37 }) |block, want| {
        decode.decodeBc4Values(&block, &values);
        try std.testing.expectEqualSlices(u8, &@as([16]u8, @splat(want)), &values);
    }
    for ([_][8]u8{ black6.block, black8.block }) |block| {
        decode.decodeBc4Values(&block, &values);
        try std.testing.expectEqualSlices(u8, &@as([16]u8, @splat(0)), &values);
    }
}

test "an oversized BC4 search radius is clamped, not trapped" {
    var pixels: [16]u8 = undefined;
    for (0..16) |i| pixels[i] = @intCast((i * 37 + 11) & 0xFF);

    // A radius past 255 reaches the same endpoints, so the block and its error
    // must match the radius-255 result; a u32-sized request must not trap in
    // the signed cast.
    const huge = encodeBc4Hq(&pixels, std.math.maxInt(u32), BC4_USE_ALL_MODES, null);
    const full = encodeBc4Hq(&pixels, 255, BC4_USE_ALL_MODES, null);
    try std.testing.expectEqualSlices(u8, &full.block, &huge.block);
    try std.testing.expectEqual(full.err, huge.err);
}

test "BC4 and BC5 match the upstream HQ encoder" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    const width = 128;
    const blocks_x = width / 4;
    const blocks_y = 64 / 4;
    const bc4_expected = @embedFile("rgbcx/fixtures/mixed_128x64_bc4.bin");
    const bc5_expected = @embedFile("rgbcx/fixtures/mixed_128x64_bc5.bin");

    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            const block = fixtureBlock(raw, width, bx, by);

            var red: [16]u8 = undefined;
            var green: [16]u8 = undefined;
            for (block, 0..) |pixel, i| {
                red[i] = pixel[0];
                green[i] = pixel[1];
            }

            const index = by * blocks_x + bx;
            const bc4 = encodeBc4Hq(&red, 5, BC4_USE_ALL_MODES, null);
            try std.testing.expectEqualSlices(u8, bc4_expected[index * 8 ..][0..8], &bc4.block);

            const bc5 = encodeBc5Hq(&block, 0, 1, 5, BC4_USE_ALL_MODES);
            try std.testing.expectEqualSlices(u8, bc5_expected[index * 16 ..][0..16], &bc5);
        }
    }
}

test "BC4 and BC5 encode any of the four channels" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    const width = 128;
    const blocks_x = width / 4;
    const blocks_y = 64 / 4;
    const bc4_green = @embedFile("rgbcx/fixtures/mixed_128x64_bc4_g.bin");
    const bc5_blue_alpha = @embedFile("rgbcx/fixtures/mixed_128x64_bc5_ba.bin");

    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            const block = fixtureBlock(raw, width, bx, by);
            const index = by * blocks_x + bx;

            var green: [16]u8 = undefined;
            for (block, 0..) |pixel, i| green[i] = pixel[1];
            const bc4 = encodeBc4Hq(&green, 5, BC4_USE_ALL_MODES, null);
            try std.testing.expectEqualSlices(u8, bc4_green[index * 8 ..][0..8], &bc4.block);

            const bc5 = encodeBc5Hq(&block, 2, 3, 5, BC4_USE_ALL_MODES);
            try std.testing.expectEqualSlices(u8, bc5_blue_alpha[index * 16 ..][0..16], &bc5);
        }
    }
}

// --- BC1 shared tables and initialisation ---

test "the BC4 mode flags are upstream's bit values" {
    // rgbcx.h: the 8-value order is bit 0 and the 6-value order is bit 1.
    try std.testing.expectEqual(@as(u32, 1), BC4_USE_MODE8_FLAG);
    try std.testing.expectEqual(@as(u32, 2), BC4_USE_MODE6_FLAG);
    try std.testing.expectEqual(@as(u32, 3), BC4_USE_ALL_MODES);
}

test "BC4 and BC5 endpoint modes and search radius match upstream" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    const width = 128;
    const blocks_x = width / 4;
    const blocks_y = 64 / 4;
    const bc4_mode6 = @embedFile("rgbcx/fixtures/mixed_128x64_bc4_mode6.bin");
    const bc4_mode8 = @embedFile("rgbcx/fixtures/mixed_128x64_bc4_mode8.bin");
    const bc4_radius9 = @embedFile("rgbcx/fixtures/mixed_128x64_bc4_radius9.bin");
    const bc5_mode6 = @embedFile("rgbcx/fixtures/mixed_128x64_bc5_mode6.bin");
    const bc5_mode8 = @embedFile("rgbcx/fixtures/mixed_128x64_bc5_mode8.bin");

    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            const block = fixtureBlock(raw, width, bx, by);
            const index = by * blocks_x + bx;

            var red: [16]u8 = undefined;
            for (block, 0..) |pixel, i| red[i] = pixel[0];

            const m6 = encodeBc4Hq(&red, 5, BC4_USE_MODE6_FLAG, null);
            try std.testing.expectEqualSlices(u8, bc4_mode6[index * 8 ..][0..8], &m6.block);

            const m8 = encodeBc4Hq(&red, 5, BC4_USE_MODE8_FLAG, null);
            try std.testing.expectEqualSlices(u8, bc4_mode8[index * 8 ..][0..8], &m8.block);

            const r9 = encodeBc4Hq(&red, 9, BC4_USE_ALL_MODES, null);
            try std.testing.expectEqualSlices(u8, bc4_radius9[index * 8 ..][0..8], &r9.block);

            const c5m6 = encodeBc5Hq(&block, 0, 1, 5, BC4_USE_MODE6_FLAG);
            try std.testing.expectEqualSlices(u8, bc5_mode6[index * 16 ..][0..16], &c5m6);

            const c5m8 = encodeBc5Hq(&block, 0, 1, 5, BC4_USE_MODE8_FLAG);
            try std.testing.expectEqualSlices(u8, bc5_mode8[index * 16 ..][0..16], &c5m8);
        }
    }
}

pub const Bc1Approx = enum {
    ideal,
    nvidia,
    amd,
    ideal_round4,
};

const NUM_UNIQUE4 = 969;
const NUM_UNIQUE3 = 153;
const OFF_UNIQUE4 = 0;
const OFF_UNIQUE3 = 3876;
const OFF_BEST3 = 4335;
const OFF_BEST4 = 9231;

const MatchEntry = struct {
    hi: u8,
    lo: u8,
    e: u8,
};

var table_lock: std.Io.RwLock = .init;
// Only the futex operations are used. They work from the caller's threads
// without starting an I/O worker pool.
const lock_io = std.Io.Threaded.global_single_threaded.io();

const MatchTables = struct {
    mode: Bc1Approx,
    match5_equals1: [256]MatchEntry,
    match6_equals1: [256]MatchEntry,
    match5_half: [256]MatchEntry,
    match6_half: [256]MatchEntry,
};

const approx_count = std.enums.values(Bc1Approx).len;
var g_active_tables: std.atomic.Value(?*const MatchTables) = .init(null);
var g_common_ready: bool = false;
var g_mode_ready: [approx_count]bool = @splat(false);
var g_mode_tables: [approx_count]MatchTables = undefined;

var g_unique4: [NUM_UNIQUE4][4]u8 = undefined;
var g_unique3: [NUM_UNIQUE3][3]u8 = undefined;
var g_best3: [NUM_UNIQUE3][32]u8 = undefined;
var g_best4: [NUM_UNIQUE4][128]u16 = undefined;

var g_total_ordering4_hash: [4096]u16 = @splat(0);
var g_total_ordering3_hash: [256]u16 = @splat(0);
var g_selector_factors4: [NUM_UNIQUE4][3]f32 = undefined;
var g_selector_factors3: [NUM_UNIQUE3][3]f32 = undefined;

fn iabs(v: i32) u32 {
    return @intCast(if (v < 0) -v else v);
}

fn scale5(v: u32) u32 {
    return (v << 3) | (v >> 2);
}

fn scale6(v: u32) u32 {
    return (v << 2) | (v >> 4);
}

fn interp5(v0: u32, v1: u32, c0: u32, c1: u32, mode: Bc1Approx) u32 {
    return switch (mode) {
        .nvidia => ((2 * v0 + v1) * 22) / 8,
        .amd => (c0 * 43 + c1 * 21 + 32) >> 6,
        .ideal => (c0 * 2 + c1) / 3,
        .ideal_round4 => (c0 * 2 + c1 + 1) / 3,
    };
}

fn interp6(c0: u32, c1: u32, mode: Bc1Approx) u32 {
    const gdiff: i32 = @as(i32, @intCast(c1)) - @as(i32, @intCast(c0));
    return switch (mode) {
        .nvidia => @intCast(@divTrunc(256 * @as(i32, @intCast(c0)) + @divTrunc(gdiff, 4) + 128 + gdiff * 80, 256)),
        .amd => (c0 * 43 + c1 * 21 + 32) >> 6,
        .ideal => (c0 * 2 + c1) / 3,
        .ideal_round4 => (c0 * 2 + c1 + 1) / 3,
    };
}

fn interpHalf5(v0: u32, v1: u32, c0: u32, c1: u32, mode: Bc1Approx) u32 {
    return switch (mode) {
        .nvidia => ((v0 + v1) * 33) / 8,
        .amd => (c0 + c1 + 1) >> 1,
        .ideal, .ideal_round4 => (c0 + c1) / 2,
    };
}

fn interpHalf6(c0: u32, c1: u32, mode: Bc1Approx) u32 {
    const gdiff: i32 = @as(i32, @intCast(c1)) - @as(i32, @intCast(c0));
    return switch (mode) {
        .nvidia => @intCast(@divTrunc(256 * @as(i32, @intCast(c0)) + @divTrunc(gdiff, 4) + 128 + gdiff * 128, 256)),
        .amd => (c0 + c1 + 1) >> 1,
        .ideal, .ideal_round4 => (c0 + c1) / 2,
    };
}

fn prepareSingleColorTable(table: *[256]MatchEntry, expand: []const u8, size: u32, mode: Bc1Approx) void {
    for (0..256) |i| {
        var lowest_e: i32 = 256;
        for (0..size) |lo| {
            const lo_e: u32 = expand[lo];
            for (0..size) |hi| {
                const hi_e: u32 = expand[hi];
                const v: u32 = if (size == 32)
                    interp5(@intCast(hi), @intCast(lo), hi_e, lo_e, mode)
                else
                    interp6(hi_e, lo_e, mode);
                var e: i32 = @intCast(iabs(@as(i32, @intCast(v)) - @as(i32, @intCast(i))));
                if (mode == .ideal or mode == .ideal_round4) {
                    e += @intCast((iabs(@as(i32, @intCast(hi_e)) - @as(i32, @intCast(lo_e))) * 3) / 100);
                }
                if (e < lowest_e or (e == lowest_e and lo == hi)) {
                    table[i] = .{ .hi = @intCast(hi), .lo = @intCast(lo), .e = @intCast(e) };
                    lowest_e = e;
                }
            }
        }
    }
}

fn prepareHalfColorTable(table: *[256]MatchEntry, expand: []const u8, size: u32, mode: Bc1Approx) void {
    for (0..256) |i| {
        var lowest_e: i32 = 256;
        for (0..size) |lo| {
            const lo_e: u32 = expand[lo];
            for (0..size) |hi| {
                const hi_e: u32 = expand[hi];
                const v: u32 = if (size == 32)
                    interpHalf5(@intCast(hi), @intCast(lo), hi_e, lo_e, mode)
                else
                    interpHalf6(hi_e, lo_e, mode);
                var e: i32 = @intCast(iabs(@as(i32, @intCast(v)) - @as(i32, @intCast(i))));
                if (mode == .ideal or mode == .ideal_round4) {
                    e += @intCast((iabs(@as(i32, @intCast(hi_e)) - @as(i32, @intCast(lo_e))) * 3) / 100);
                }
                if (e < lowest_e or (e == lowest_e and lo == hi)) {
                    table[i] = .{ .hi = @intCast(hi), .lo = @intCast(lo), .e = @intCast(e) };
                    lowest_e = e;
                }
            }
        }
    }
}

const weight_vals4 = [4]u32{ 0x000009, 0x010204, 0x040201, 0x090000 };
const weight_vals3 = [3]u32{ 0x000004, 0x040000, 0x010101 };

fn computeSelectorFactors4(h: [4]u8, out: *[3]f32) void {
    var accum: u32 = 0;
    for (0..4) |sel| accum += weight_vals4[sel] * h[sel];
    const z00: f32 = @floatFromInt((accum >> 16) & 0xFF);
    const z10: f32 = @floatFromInt((accum >> 8) & 0xFF);
    const z11: f32 = @floatFromInt(accum & 0xFF);
    var det = z00 * z11 - z10 * z10;
    if (@abs(det) < 1.0e-8) {
        det = 0;
    } else {
        det = (3.0 / 255.0) / det;
    }
    out[0] = z11 * det;
    out[1] = -z10 * det;
    out[2] = z00 * det;
}

fn computeSelectorFactors3(h: [3]u8, out: *[3]f32) void {
    var accum: u32 = 0;
    for (0..3) |sel| accum += weight_vals3[sel] * h[sel];
    const z00: f32 = @floatFromInt((accum >> 16) & 0xFF);
    const z10: f32 = @floatFromInt((accum >> 8) & 0xFF);
    const z11: f32 = @floatFromInt(accum & 0xFF);
    var det = z00 * z11 - z10 * z10;
    if (@abs(det) < 1.0e-8) {
        det = 0;
    } else {
        det = (2.0 / 255.0) / det;
    }
    out[0] = z11 * det;
    out[1] = -z10 * det;
    out[2] = z00 * det;
}

/// Select the process-wide BC1 approximation, building its tables on first use.
/// A block already encoding keeps the approximation it started with.
pub fn init(mode: Bc1Approx) void {
    _ = selectTables(mode);
}

fn selectTables(requested: ?Bc1Approx) *const MatchTables {
    table_lock.lockUncancelable(lock_io);
    defer table_lock.unlock(lock_io);

    // A lazy initializer may have waited behind an explicit init. Keep the
    // mode that was installed while it waited.
    if (g_active_tables.load(.monotonic)) |active| {
        if ((requested orelse active.mode) == active.mode) return active;
    }
    if (!g_common_ready) {
        initCommonTables();
        g_common_ready = true;
    }

    const mode = requested orelse .ideal;
    const index = @backingInt(mode);
    const tables = &g_mode_tables[index];
    if (!g_mode_ready[index]) {
        initMatchTables(tables, mode);
        g_mode_ready[index] = true;
    }
    g_active_tables.store(tables, .release);
    return tables;
}

fn initCommonTables() void {
    const blob = @embedFile("rgbcx/tables.bin");
    for (0..NUM_UNIQUE4) |i| {
        for (0..4) |j| g_unique4[i][j] = blob[OFF_UNIQUE4 + i * 4 + j];
    }
    for (0..NUM_UNIQUE3) |i| {
        for (0..3) |j| g_unique3[i][j] = blob[OFF_UNIQUE3 + i * 3 + j];
    }
    for (0..NUM_UNIQUE3) |i| {
        for (0..32) |j| g_best3[i][j] = blob[OFF_BEST3 + i * 32 + j];
    }
    for (0..NUM_UNIQUE4) |i| {
        for (0..128) |j| {
            g_best4[i][j] = std.mem.readInt(u16, blob[OFF_BEST4 + (i * 128 + j) * 2 ..][0..2], .little);
        }
    }

    @memset(&g_total_ordering4_hash, 0);
    @memset(&g_total_ordering3_hash, 0);
    for (0..NUM_UNIQUE4) |i| {
        const h = g_unique4[i];
        if (h[0] != 16 and h[1] != 16 and h[2] != 16 and h[3] != 16) {
            const index = @as(u32, h[0]) | (@as(u32, h[1]) << 4) | (@as(u32, h[2]) << 8);
            g_total_ordering4_hash[index] = @intCast(i);
        }
        computeSelectorFactors4(h, &g_selector_factors4[i]);
    }
    for (0..NUM_UNIQUE3) |i| {
        const h = g_unique3[i];
        if (h[0] != 16 and h[1] != 16 and h[2] != 16) {
            const index = @as(u32, h[0]) | (@as(u32, h[1]) << 4);
            g_total_ordering3_hash[index] = @intCast(i);
        }
        computeSelectorFactors3(h, &g_selector_factors3[i]);
    }
}

fn initMatchTables(tables: *MatchTables, mode: Bc1Approx) void {
    var expand5: [32]u8 = undefined;
    var expand6: [64]u8 = undefined;
    for (0..32) |i| expand5[i] = @intCast(scale5(@intCast(i)));
    for (0..64) |i| expand6[i] = @intCast(scale6(@intCast(i)));

    tables.mode = mode;
    prepareSingleColorTable(&tables.match5_equals1, &expand5, 32, mode);
    prepareHalfColorTable(&tables.match5_half, &expand5, 32, mode);
    prepareSingleColorTable(&tables.match6_equals1, &expand6, 64, mode);
    prepareHalfColorTable(&tables.match6_half, &expand6, 64, mode);
}

test "the BC1 tables load with the published entries" {
    init(.ideal);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0, 8, 2, 6 }, g_unique4[0][0..]);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 6, 0, 10 }, g_unique3[0][0..]);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 12, 1, 3, 5 }, g_best3[0][0..4]);
    try std.testing.expectEqualSlices(u16, &[_]u16{ 202, 403, 51, 450 }, g_best4[0][0..4]);
    try std.testing.expectEqual(@as(usize, 257295), @embedFile("rgbcx/tables.bin").len);
}

test "the match tables prefer exact endpoints" {
    init(.ideal);
    const tables = activeTables();
    try std.testing.expectEqual(@as(u8, 0), tables.match5_equals1[0].hi);
    try std.testing.expectEqual(@as(u8, 0), tables.match5_equals1[0].lo);
    try std.testing.expectEqual(@as(u8, 0), tables.match5_equals1[0].e);
    try std.testing.expectEqual(@as(u8, 31), tables.match5_equals1[255].hi);
    try std.testing.expectEqual(@as(u8, 31), tables.match5_equals1[255].lo);
    try std.testing.expectEqual(@as(u8, 63), tables.match6_equals1[255].hi);
    try std.testing.expectEqual(@as(u8, 63), tables.match6_equals1[255].lo);
}

// --- BC1 encoder ---

pub const MIN_LEVEL: u32 = 0;
/// The last published level. `encodeBc1` also accepts 19, upstream's hidden
/// exhaustive mode, which its command-line tool allows as `MAX_LEVEL + 1`.
pub const MAX_LEVEL: u32 = 18;
pub const MIN_TOTAL_ORDERINGS: u32 = 1;
pub const MAX_TOTAL_ORDERINGS4: u32 = 128;
pub const MAX_TOTAL_ORDERINGS3: u32 = 32;
pub const DEFAULT_TOTAL_ORDERINGS_TO_TRY: u32 = 10;
pub const DEFAULT_TOTAL_ORDERINGS_TO_TRY3: u32 = 1;

pub const cEncodeBC1UseLikelyTotalOrderings: u32 = 2;
pub const cEncodeBC1TwoLeastSquaresPasses: u32 = 4;
pub const cEncodeBC1Use3ColorBlocksForBlackPixels: u32 = 8;
pub const cEncodeBC1Use3ColorBlocks: u32 = 16;
pub const cEncodeBC1Iterative: u32 = 32;
pub const cEncodeBC1BoundingBox: u32 = 64;
pub const cEncodeBC1UseFasterMSEEval: u32 = 128;
pub const cEncodeBC1UseFullMSEEval: u32 = 256;
pub const cEncodeBC1Use2DLS: u32 = 512;
pub const cEncodeBC1Use6PowerIters: u32 = 2048;
pub const cEncodeBC1Exhaustive: u32 = 8192;
pub const cEncodeBC1TryAllInitialEndponts: u32 = 16384;
pub const cEncodeBC1BoundingBoxInt: u32 = 32768;
pub const cEncodeBC1EndpointSearchRoundsShift: u32 = 22;
pub const cEncodeBC1EndpointSearchRoundsMask: u32 = 1023 << 22;

const TOTAL_ORDER_4_0_16: u32 = 15;
const TOTAL_ORDER_4_1_16: u32 = 700;
const TOTAL_ORDER_4_2_16: u32 = 753;
const TOTAL_ORDER_4_3_16: u32 = 515;

const TOTAL_ORDER_3_0_16: u32 = 12;
const TOTAL_ORDER_3_1_16: u32 = 15;
const TOTAL_ORDER_3_2_16: u32 = 89;

const NUM_UNIQUE_TOTAL_ORDERINGS4: u32 = NUM_UNIQUE4;
const NUM_UNIQUE_TOTAL_ORDERINGS3: u32 = NUM_UNIQUE3;

const Vec3F = [3]f32;

const Hist4 = struct {
    h: [4]u8 = .{ 0, 0, 0, 0 },

    fn lookupIndex(self: Hist4) u32 {
        if (self.h[0] == 16) return TOTAL_ORDER_4_0_16;
        if (self.h[1] == 16) return TOTAL_ORDER_4_1_16;
        if (self.h[2] == 16) return TOTAL_ORDER_4_2_16;
        if (self.h[3] == 16) return TOTAL_ORDER_4_3_16;
        return g_total_ordering4_hash[@as(u32, self.h[0]) | (@as(u32, self.h[1]) << 4) | (@as(u32, self.h[2]) << 8)];
    }
};

const Hist3 = struct {
    h: [3]u8 = .{ 0, 0, 0 },

    fn lookupIndex(self: Hist3) u32 {
        if (self.h[0] == 16) return TOTAL_ORDER_3_0_16;
        if (self.h[1] == 16) return TOTAL_ORDER_3_1_16;
        if (self.h[2] == 16) return TOTAL_ORDER_3_2_16;
        return g_total_ordering3_hash[@as(u32, self.h[0]) | (@as(u32, self.h[1]) << 4)];
    }
};

const Bc1Results = struct {
    lr: i32 = 0,
    lg: i32 = 0,
    lb: i32 = 0,
    hr: i32 = 0,
    hg: i32 = 0,
    hb: i32 = 0,
    sels: [16]u8 = undefined,
    three_color: bool = false,
};

fn clampi(v: i32, lo: i32, hi: i32) i32 {
    return @min(@max(v, lo), hi);
}

fn clampf(v: f32, lo: f32, hi: f32) f32 {
    return @min(@max(v, lo), hi);
}

fn to5(v: u32) u32 {
    const t = v * 31 + 128;
    return (t + (t >> 8)) >> 8;
}

fn to6(v: u32) u32 {
    const t = v * 63 + 128;
    return (t + (t >> 8)) >> 8;
}

fn selIndex(a: bool, b: bool, c: bool) usize {
    return @as(usize, @intFromBool(a)) + @as(usize, @intFromBool(b)) + @as(usize, @intFromBool(c));
}

/// Truncate a float to i32 the way the x86 conversion does: out-of-range
/// values and NaN become INT_MIN.
fn truncToI32(v: f32) i32 {
    const limit: f32 = 2147483648.0;
    if (!(v > -limit)) return std.math.minInt(i32);
    if (v >= limit) return std.math.minInt(i32);
    return @intFromFloat(v);
}

fn interp5Nv(v0: u32, v1: u32) u32 {
    return ((2 * v0 + v1) * 22) / 8;
}

fn interp6Nv(c0: u32, c1: u32) u32 {
    const gdiff: i32 = @as(i32, @intCast(c1)) - @as(i32, @intCast(c0));
    return @intCast(@divTrunc(256 * @as(i32, @intCast(c0)) + @divTrunc(gdiff, 4) + 128 + gdiff * 80, 256));
}

fn interp5Amd(c0: u32, c1: u32) u32 {
    return (c0 * 43 + c1 * 21 + 32) >> 6;
}

fn interpHalfNv5(v0: u32, v1: u32) u32 {
    return ((v0 + v1) * 33) / 8;
}

fn interpHalfNv6(c0: u32, c1: u32) u32 {
    const gdiff: i32 = @as(i32, @intCast(c1)) - @as(i32, @intCast(c0));
    return @intCast(@divTrunc(256 * @as(i32, @intCast(c0)) + @divTrunc(gdiff, 4) + 128 + gdiff * 128, 256));
}

fn interpHalfAmd(c0: u32, c1: u32) u32 {
    return (c0 + c1 + 1) >> 1;
}

fn computeLeastSquaresEndpoints4Sums(
    xl: *Vec3F,
    xh: *Vec3F,
    total_r: i32,
    total_g: i32,
    total_b: i32,
    iz00: f32,
    iz10: f32,
    iz11: f32,
    s: u32,
    r_sum: *const [17]u32,
    g_sum: *const [17]u32,
    b_sum: *const [17]u32,
) void {
    const iz01 = iz10;

    const f1: u32 = g_unique4[s][0];
    const f2: u32 = @as(u32, g_unique4[s][0]) + g_unique4[s][1];
    const f3: u32 = @as(u32, g_unique4[s][0]) + g_unique4[s][1] + g_unique4[s][2];
    const uq00_r: u32 = (r_sum[f2] - r_sum[f1]) + (r_sum[f3] - r_sum[f2]) * 2 + (r_sum[16] - r_sum[f3]) * 3;
    const uq00_g: u32 = (g_sum[f2] - g_sum[f1]) + (g_sum[f3] - g_sum[f2]) * 2 + (g_sum[16] - g_sum[f3]) * 3;
    const uq00_b: u32 = (b_sum[f2] - b_sum[f1]) + (b_sum[f3] - b_sum[f2]) * 2 + (b_sum[16] - b_sum[f3]) * 3;

    const q10_r: f32 = @floatFromInt(@as(u32, @intCast(total_r * 3)) -% uq00_r);
    const q10_g: f32 = @floatFromInt(@as(u32, @intCast(total_g * 3)) -% uq00_g);
    const q10_b: f32 = @floatFromInt(@as(u32, @intCast(total_b * 3)) -% uq00_b);

    xl[0] = iz00 * @as(f32, @floatFromInt(uq00_r)) + iz01 * q10_r;
    xh[0] = iz10 * @as(f32, @floatFromInt(uq00_r)) + iz11 * q10_r;

    xl[1] = iz00 * @as(f32, @floatFromInt(uq00_g)) + iz01 * q10_g;
    xh[1] = iz10 * @as(f32, @floatFromInt(uq00_g)) + iz11 * q10_g;

    xl[2] = iz00 * @as(f32, @floatFromInt(uq00_b)) + iz01 * q10_b;
    xh[2] = iz10 * @as(f32, @floatFromInt(uq00_b)) + iz11 * q10_b;
}

fn computeLeastSquaresEndpoints4Sel(
    pixels: *const [16][4]u8,
    sels: *const [16]u8,
    xl: *Vec3F,
    xh: *Vec3F,
    total_r: i32,
    total_g: i32,
    total_b: i32,
) bool {
    var uq00_r: u32 = 0;
    var uq00_g: u32 = 0;
    var uq00_b: u32 = 0;
    var weight_accum: u32 = 0;
    for (0..16) |i| {
        const r: u32 = pixels[i][0];
        const g: u32 = pixels[i][1];
        const b: u32 = pixels[i][2];
        const sel: u32 = sels[i];
        weight_accum += weight_vals4[sel];
        uq00_r += sel * r;
        uq00_g += sel * g;
        uq00_b += sel * b;
    }

    const q10_r: f32 = @floatFromInt(@as(i32, @bitCast(@as(u32, @intCast(total_r * 3)) -% uq00_r)));
    const q10_g: f32 = @floatFromInt(@as(i32, @bitCast(@as(u32, @intCast(total_g * 3)) -% uq00_g)));
    const q10_b: f32 = @floatFromInt(@as(i32, @bitCast(@as(u32, @intCast(total_b * 3)) -% uq00_b)));

    const z00: f32 = @floatFromInt((weight_accum >> 16) & 0xFF);
    const z10: f32 = @floatFromInt((weight_accum >> 8) & 0xFF);
    const z11: f32 = @floatFromInt(weight_accum & 0xFF);
    const z01 = z10;

    var det = z00 * z11 - z01 * z10;
    if (@abs(det) < 1.0e-8) return false;
    det = (3.0 / 255.0) / det;

    const iz00 = z11 * det;
    const iz01 = -z01 * det;
    const iz10 = -z10 * det;
    const iz11 = z00 * det;

    xl[0] = iz00 * @as(f32, @floatFromInt(uq00_r)) + iz01 * q10_r;
    xh[0] = iz10 * @as(f32, @floatFromInt(uq00_r)) + iz11 * q10_r;

    xl[1] = iz00 * @as(f32, @floatFromInt(uq00_g)) + iz01 * q10_g;
    xh[1] = iz10 * @as(f32, @floatFromInt(uq00_g)) + iz11 * q10_g;

    xl[2] = iz00 * @as(f32, @floatFromInt(uq00_b)) + iz01 * q10_b;
    xh[2] = iz10 * @as(f32, @floatFromInt(uq00_b)) + iz11 * q10_b;

    return true;
}

fn computeLeastSquaresEndpoints3Sums(
    xl: *Vec3F,
    xh: *Vec3F,
    total_r: i32,
    total_g: i32,
    total_b: i32,
    iz00: f32,
    iz10: f32,
    iz11: f32,
    s: u32,
    r_sum: *const [17]u32,
    g_sum: *const [17]u32,
    b_sum: *const [17]u32,
) void {
    const iz01 = iz10;

    const f1: u32 = g_unique3[s][0];
    const f2: u32 = @as(u32, g_unique3[s][0]) + g_unique3[s][2];
    const uq00_r: u32 = (r_sum[16] - r_sum[f2]) * 2 + (r_sum[f2] - r_sum[f1]);
    const uq00_g: u32 = (g_sum[16] - g_sum[f2]) * 2 + (g_sum[f2] - g_sum[f1]);
    const uq00_b: u32 = (b_sum[16] - b_sum[f2]) * 2 + (b_sum[f2] - b_sum[f1]);

    const q10_r: f32 = @floatFromInt(@as(u32, @intCast(total_r * 2)) -% uq00_r);
    const q10_g: f32 = @floatFromInt(@as(u32, @intCast(total_g * 2)) -% uq00_g);
    const q10_b: f32 = @floatFromInt(@as(u32, @intCast(total_b * 2)) -% uq00_b);

    xl[0] = iz00 * @as(f32, @floatFromInt(uq00_r)) + iz01 * q10_r;
    xh[0] = iz10 * @as(f32, @floatFromInt(uq00_r)) + iz11 * q10_r;

    xl[1] = iz00 * @as(f32, @floatFromInt(uq00_g)) + iz01 * q10_g;
    xh[1] = iz10 * @as(f32, @floatFromInt(uq00_g)) + iz11 * q10_g;

    xl[2] = iz00 * @as(f32, @floatFromInt(uq00_b)) + iz01 * q10_b;
    xh[2] = iz10 * @as(f32, @floatFromInt(uq00_b)) + iz11 * q10_b;
}

fn computeLeastSquaresEndpoints3Sel(
    use_black: bool,
    pixels: *const [16][4]u8,
    sels: *const [16]u8,
    xl: *Vec3F,
    xh: *Vec3F,
) bool {
    var uq00_r: i32 = 0;
    var uq00_g: i32 = 0;
    var uq00_b: i32 = 0;
    var weight_accum: u32 = 0;
    var total_r: i32 = 0;
    var total_g: i32 = 0;
    var total_b: i32 = 0;
    const s_tran = [3]u8{ 0, 2, 1 };
    for (0..16) |i| {
        const r: i32 = pixels[i][0];
        const g: i32 = pixels[i][1];
        const b: i32 = pixels[i][2];
        if (use_black and (r | g | b) < 4) continue;

        const sel: u32 = sels[i];
        if (sel == 3) continue;

        weight_accum += weight_vals3[sel];

        const tsel: i32 = s_tran[sel];
        uq00_r += tsel * r;
        uq00_g += tsel * g;
        uq00_b += tsel * b;

        total_r += r;
        total_g += g;
        total_b += b;
    }

    const q10_r: i32 = total_r * 2 - uq00_r;
    const q10_g: i32 = total_g * 2 - uq00_g;
    const q10_b: i32 = total_b * 2 - uq00_b;

    const z00: f32 = @floatFromInt((weight_accum >> 16) & 0xFF);
    const z10: f32 = @floatFromInt((weight_accum >> 8) & 0xFF);
    const z11: f32 = @floatFromInt(weight_accum & 0xFF);
    const z01 = z10;

    var det = z00 * z11 - z01 * z10;
    if (@abs(det) < 1.0e-8) return false;
    det = (2.0 / 255.0) / det;

    const iz00 = z11 * det;
    const iz01 = -z01 * det;
    const iz10 = -z10 * det;
    const iz11 = z00 * det;

    xl[0] = iz00 * @as(f32, @floatFromInt(uq00_r)) + iz01 * @as(f32, @floatFromInt(q10_r));
    xh[0] = iz10 * @as(f32, @floatFromInt(uq00_r)) + iz11 * @as(f32, @floatFromInt(q10_r));

    xl[1] = iz00 * @as(f32, @floatFromInt(uq00_g)) + iz01 * @as(f32, @floatFromInt(q10_g));
    xh[1] = iz10 * @as(f32, @floatFromInt(uq00_g)) + iz11 * @as(f32, @floatFromInt(q10_g));

    xl[2] = iz00 * @as(f32, @floatFromInt(uq00_b)) + iz01 * @as(f32, @floatFromInt(q10_b));
    xh[2] = iz10 * @as(f32, @floatFromInt(uq00_b)) + iz11 * @as(f32, @floatFromInt(q10_b));

    return true;
}

fn bc1GetBlockColors4(mode: Bc1Approx, br: *[4]u32, bg: *[4]u32, bb: *[4]u32, lr: u32, lg: u32, lb: u32, hr: u32, hg: u32, hb: u32) void {
    br[0] = (lr << 3) | (lr >> 2);
    bg[0] = (lg << 2) | (lg >> 4);
    bb[0] = (lb << 3) | (lb >> 2);
    br[3] = (hr << 3) | (hr >> 2);
    bg[3] = (hg << 2) | (hg >> 4);
    bb[3] = (hb << 3) | (hb >> 2);

    switch (mode) {
        .ideal => {
            br[1] = (br[0] * 2 + br[3]) / 3;
            bg[1] = (bg[0] * 2 + bg[3]) / 3;
            bb[1] = (bb[0] * 2 + bb[3]) / 3;
            br[2] = (br[3] * 2 + br[0]) / 3;
            bg[2] = (bg[3] * 2 + bg[0]) / 3;
            bb[2] = (bb[3] * 2 + bb[0]) / 3;
        },
        .ideal_round4 => {
            br[1] = (br[0] * 2 + br[3] + 1) / 3;
            bg[1] = (bg[0] * 2 + bg[3] + 1) / 3;
            bb[1] = (bb[0] * 2 + bb[3] + 1) / 3;
            br[2] = (br[3] * 2 + br[0] + 1) / 3;
            bg[2] = (bg[3] * 2 + bg[0] + 1) / 3;
            bb[2] = (bb[3] * 2 + bb[0] + 1) / 3;
        },
        .amd => {
            br[1] = interp5Amd(br[0], br[3]);
            bg[1] = interp5Amd(bg[0], bg[3]);
            bb[1] = interp5Amd(bb[0], bb[3]);
            br[2] = interp5Amd(br[3], br[0]);
            bg[2] = interp5Amd(bg[3], bg[0]);
            bb[2] = interp5Amd(bb[3], bb[0]);
        },
        .nvidia => {
            br[1] = interp5Nv(lr, hr);
            bg[1] = interp6Nv(bg[0], bg[3]);
            bb[1] = interp5Nv(lb, hb);
            br[2] = interp5Nv(hr, lr);
            bg[2] = interp6Nv(bg[3], bg[0]);
            bb[2] = interp5Nv(hb, lb);
        },
    }
}

fn bc1GetBlockColors3(mode: Bc1Approx, br: *[4]u32, bg: *[4]u32, bb: *[4]u32, lr: u32, lg: u32, lb: u32, hr: u32, hg: u32, hb: u32) void {
    br[0] = (lr << 3) | (lr >> 2);
    bg[0] = (lg << 2) | (lg >> 4);
    bb[0] = (lb << 3) | (lb >> 2);
    br[1] = (hr << 3) | (hr >> 2);
    bg[1] = (hg << 2) | (hg >> 4);
    bb[1] = (hb << 3) | (hb >> 2);

    switch (mode) {
        .ideal, .ideal_round4 => {
            br[2] = (br[0] + br[1]) / 2;
            bg[2] = (bg[0] + bg[1]) / 2;
            bb[2] = (bb[0] + bb[1]) / 2;
        },
        .amd => {
            br[2] = interpHalfAmd(br[0], br[1]);
            bg[2] = interpHalfAmd(bg[0], bg[1]);
            bb[2] = interpHalfAmd(bb[0], bb[1]);
        },
        .nvidia => {
            br[2] = interpHalfNv5(lr, hr);
            bg[2] = interpHalfNv6(bg[0], bg[1]);
            bb[2] = interpHalfNv5(lb, hb);
        },
    }
}

fn bc1FindSels4Noerr(mode: Bc1Approx, pixels: *const [16][4]u8, lr: u32, lg: u32, lb: u32, hr: u32, hg: u32, hb: u32, sels: *[16]u8, force: ?*const [16]u8) void {
    if (force) |f| {
        sels.* = f.*;
        return;
    }

    var br: [4]u32 = undefined;
    var bg: [4]u32 = undefined;
    var bb: [4]u32 = undefined;
    bc1GetBlockColors4(mode, &br, &bg, &bb, lr, lg, lb, hr, hg, hb);

    var ar: i32 = @as(i32, @intCast(br[3])) - @as(i32, @intCast(br[0]));
    var ag: i32 = @as(i32, @intCast(bg[3])) - @as(i32, @intCast(bg[0]));
    var ab: i32 = @as(i32, @intCast(bb[3])) - @as(i32, @intCast(bb[0]));

    var dots: [4]i32 = undefined;
    for (0..4) |i| {
        dots[i] = @as(i32, @intCast(br[i])) * ar + @as(i32, @intCast(bg[i])) * ag + @as(i32, @intCast(bb[i])) * ab;
    }

    const t0 = dots[0] + dots[1];
    const t1 = dots[1] + dots[2];
    const t2 = dots[2] + dots[3];

    ar *= 2;
    ag *= 2;
    ab *= 2;

    const s_sel = [4]u8{ 3, 2, 1, 0 };

    var i: usize = 0;
    while (i < 16) : (i += 4) {
        const d0 = @as(i32, pixels[i + 0][0]) * ar + @as(i32, pixels[i + 0][1]) * ag + @as(i32, pixels[i + 0][2]) * ab;
        const d1 = @as(i32, pixels[i + 1][0]) * ar + @as(i32, pixels[i + 1][1]) * ag + @as(i32, pixels[i + 1][2]) * ab;
        const d2 = @as(i32, pixels[i + 2][0]) * ar + @as(i32, pixels[i + 2][1]) * ag + @as(i32, pixels[i + 2][2]) * ab;
        const d3 = @as(i32, pixels[i + 3][0]) * ar + @as(i32, pixels[i + 3][1]) * ag + @as(i32, pixels[i + 3][2]) * ab;

        sels[i + 0] = s_sel[selIndex(d0 <= t0, d0 < t1, d0 < t2)];
        sels[i + 1] = s_sel[selIndex(d1 <= t0, d1 < t1, d1 < t2)];
        sels[i + 2] = s_sel[selIndex(d2 <= t0, d2 < t1, d2 < t2)];
        sels[i + 3] = s_sel[selIndex(d3 <= t0, d3 < t1, d3 < t2)];
    }
}

fn bc1FindSels4Fasterr(mode: Bc1Approx, pixels: *const [16][4]u8, lr: u32, lg: u32, lb: u32, hr: u32, hg: u32, hb: u32, sels: *[16]u8, cur_err: u32) u32 {
    var br: [4]u32 = undefined;
    var bg: [4]u32 = undefined;
    var bb: [4]u32 = undefined;
    bc1GetBlockColors4(mode, &br, &bg, &bb, lr, lg, lb, hr, hg, hb);

    var ar: i32 = @as(i32, @intCast(br[3])) - @as(i32, @intCast(br[0]));
    var ag: i32 = @as(i32, @intCast(bg[3])) - @as(i32, @intCast(bg[0]));
    var ab: i32 = @as(i32, @intCast(bb[3])) - @as(i32, @intCast(bb[0]));

    var dots: [4]i32 = undefined;
    for (0..4) |i| {
        dots[i] = @as(i32, @intCast(br[i])) * ar + @as(i32, @intCast(bg[i])) * ag + @as(i32, @intCast(bb[i])) * ab;
    }

    const t0 = dots[0] + dots[1];
    const t1 = dots[1] + dots[2];
    const t2 = dots[2] + dots[3];

    ar *= 2;
    ag *= 2;
    ab *= 2;

    const s_sel = [4]u8{ 3, 2, 1, 0 };

    var total_err: u32 = 0;
    var i: usize = 0;
    while (i < 16) : (i += 4) {
        const d0 = @as(i32, pixels[i + 0][0]) * ar + @as(i32, pixels[i + 0][1]) * ag + @as(i32, pixels[i + 0][2]) * ab;
        const d1 = @as(i32, pixels[i + 1][0]) * ar + @as(i32, pixels[i + 1][1]) * ag + @as(i32, pixels[i + 1][2]) * ab;
        const d2 = @as(i32, pixels[i + 2][0]) * ar + @as(i32, pixels[i + 2][1]) * ag + @as(i32, pixels[i + 2][2]) * ab;
        const d3 = @as(i32, pixels[i + 3][0]) * ar + @as(i32, pixels[i + 3][1]) * ag + @as(i32, pixels[i + 3][2]) * ab;

        const sel0 = s_sel[selIndex(d0 <= t0, d0 < t1, d0 < t2)];
        const sel1 = s_sel[selIndex(d1 <= t0, d1 < t1, d1 < t2)];
        const sel2 = s_sel[selIndex(d2 <= t0, d2 < t1, d2 < t2)];
        const sel3 = s_sel[selIndex(d3 <= t0, d3 < t1, d3 < t2)];

        sels[i + 0] = sel0;
        sels[i + 1] = sel1;
        sels[i + 2] = sel2;
        sels[i + 3] = sel3;

        total_err += squarei(@as(i32, pixels[i + 0][0]) - @as(i32, @intCast(br[sel0]))) +
            squarei(@as(i32, pixels[i + 0][1]) - @as(i32, @intCast(bg[sel0]))) +
            squarei(@as(i32, pixels[i + 0][2]) - @as(i32, @intCast(bb[sel0])));
        total_err += squarei(@as(i32, pixels[i + 1][0]) - @as(i32, @intCast(br[sel1]))) +
            squarei(@as(i32, pixels[i + 1][1]) - @as(i32, @intCast(bg[sel1]))) +
            squarei(@as(i32, pixels[i + 1][2]) - @as(i32, @intCast(bb[sel1])));
        total_err += squarei(@as(i32, pixels[i + 2][0]) - @as(i32, @intCast(br[sel2]))) +
            squarei(@as(i32, pixels[i + 2][1]) - @as(i32, @intCast(bg[sel2]))) +
            squarei(@as(i32, pixels[i + 2][2]) - @as(i32, @intCast(bb[sel2])));
        total_err += squarei(@as(i32, pixels[i + 3][0]) - @as(i32, @intCast(br[sel3]))) +
            squarei(@as(i32, pixels[i + 3][1]) - @as(i32, @intCast(bg[sel3]))) +
            squarei(@as(i32, pixels[i + 3][2]) - @as(i32, @intCast(bb[sel3])));

        if (total_err >= cur_err) break;
    }

    return total_err;
}

fn bc1FindSels4Check2(mode: Bc1Approx, pixels: *const [16][4]u8, lr: u32, lg: u32, lb: u32, hr: u32, hg: u32, hb: u32, sels: *[16]u8, cur_err: u32) u32 {
    var br: [4]u32 = undefined;
    var bg: [4]u32 = undefined;
    var bb: [4]u32 = undefined;
    bc1GetBlockColors4(mode, &br, &bg, &bb, lr, lg, lb, hr, hg, hb);

    const dr: i32 = @as(i32, @intCast(br[3])) - @as(i32, @intCast(br[0]));
    const dg: i32 = @as(i32, @intCast(bg[3])) - @as(i32, @intCast(bg[0]));
    const db: i32 = @as(i32, @intCast(bb[3])) - @as(i32, @intCast(bb[0]));

    const sum_sq: i32 = @intCast(squarei(dr) + squarei(dg) + squarei(db));
    const f: f32 = 4.0 / (@as(f32, @floatFromInt(sum_sq)) + 0.00000125);

    var total_err: u32 = 0;
    for (0..16) |i| {
        const r: i32 = pixels[i][0];
        const g: i32 = pixels[i][1];
        const b: i32 = pixels[i][2];

        const dot = (r - @as(i32, @intCast(br[0]))) * dr +
            (g - @as(i32, @intCast(bg[0]))) * dg +
            (b - @as(i32, @intCast(bb[0]))) * db;
        var sel: i32 = truncToI32(@as(f32, @floatFromInt(dot)) * f + 0.5);
        sel = clampi(sel, 1, 3);

        const sel_lo: usize = @intCast(sel - 1);
        const sel_hi: usize = @intCast(sel);
        const err0 = squarei(@as(i32, @intCast(br[sel_lo])) - r) +
            squarei(@as(i32, @intCast(bg[sel_lo])) - g) +
            squarei(@as(i32, @intCast(bb[sel_lo])) - b);
        const err1 = squarei(@as(i32, @intCast(br[sel_hi])) - r) +
            squarei(@as(i32, @intCast(bg[sel_hi])) - g) +
            squarei(@as(i32, @intCast(bb[sel_hi])) - b);

        var best_sel = sel;
        var best_err = err1;
        if (err0 == err1) {
            if (best_sel - 1 == 0) best_sel = 0;
        } else if (err0 < best_err) {
            best_sel = sel - 1;
            best_err = err0;
        }

        total_err += best_err;

        if (total_err >= cur_err) break;

        sels[i] = @intCast(best_sel);
    }
    return total_err;
}

fn bc1FindSels4Fullerr(mode: Bc1Approx, pixels: *const [16][4]u8, lr: u32, lg: u32, lb: u32, hr: u32, hg: u32, hb: u32, sels: *[16]u8, cur_err: u32) u32 {
    var br: [4]u32 = undefined;
    var bg: [4]u32 = undefined;
    var bb: [4]u32 = undefined;
    bc1GetBlockColors4(mode, &br, &bg, &bb, lr, lg, lb, hr, hg, hb);

    var total_err: u32 = 0;

    for (0..16) |i| {
        const r: i32 = pixels[i][0];
        const g: i32 = pixels[i][1];
        const b: i32 = pixels[i][2];

        var best_err = squarei(@as(i32, @intCast(br[0])) - r) +
            squarei(@as(i32, @intCast(bg[0])) - g) +
            squarei(@as(i32, @intCast(bb[0])) - b);
        var best_sel: u8 = 0;

        var j: usize = 1;
        while (j < 4 and best_err != 0) : (j += 1) {
            const err = squarei(@as(i32, @intCast(br[j])) - r) +
                squarei(@as(i32, @intCast(bg[j])) - g) +
                squarei(@as(i32, @intCast(bb[j])) - b);
            if (err < best_err or (err == best_err and j == 3)) {
                best_err = err;
                best_sel = @intCast(j);
            }
        }

        total_err += best_err;

        if (total_err >= cur_err) break;

        sels[i] = best_sel;
    }
    return total_err;
}

fn bc1FindSels4(mode: Bc1Approx, flags: u32, pixels: *const [16][4]u8, lr: u32, lg: u32, lb: u32, hr: u32, hg: u32, hb: u32, sels: *[16]u8, cur_err: u32, force: ?*const [16]u8) u32 {
    if (force) |f| {
        sels.* = f.*;

        var br: [4]u32 = undefined;
        var bg: [4]u32 = undefined;
        var bb: [4]u32 = undefined;
        bc1GetBlockColors4(mode, &br, &bg, &bb, lr, lg, lb, hr, hg, hb);

        var err: u32 = 0;
        for (0..16) |i| {
            const r: i32 = pixels[i][0];
            const g: i32 = pixels[i][1];
            const b: i32 = pixels[i][2];
            const sel: u32 = f[i];
            err += squarei(@as(i32, @intCast(br[sel])) - r) +
                squarei(@as(i32, @intCast(bg[sel])) - g) +
                squarei(@as(i32, @intCast(bb[sel])) - b);
        }
        return err;
    }

    if ((flags & cEncodeBC1UseFasterMSEEval) != 0)
        return bc1FindSels4Fasterr(mode, pixels, lr, lg, lb, hr, hg, hb, sels, cur_err);
    if ((flags & cEncodeBC1UseFullMSEEval) != 0)
        return bc1FindSels4Fullerr(mode, pixels, lr, lg, lb, hr, hg, hb, sels, cur_err);
    return bc1FindSels4Check2(mode, pixels, lr, lg, lb, hr, hg, hb, sels, cur_err);
}

fn bc1FindSels3Fullerr(mode: Bc1Approx, use_black: bool, pixels: *const [16][4]u8, lr: u32, lg: u32, lb: u32, hr: u32, hg: u32, hb: u32, sels: *[16]u8, cur_err: u32, force: ?*const [16]u8) u32 {
    var br: [4]u32 = undefined;
    var bg: [4]u32 = undefined;
    var bb: [4]u32 = undefined;
    bc1GetBlockColors3(mode, &br, &bg, &bb, lr, lg, lb, hr, hg, hb);

    var total_err: u32 = 0;

    if (force) |f| {
        sels.* = f.*;
        br[3] = 0;
        bg[3] = 0;
        bb[3] = 0;

        for (0..16) |i| {
            const r: i32 = pixels[i][0];
            const g: i32 = pixels[i][1];
            const b: i32 = pixels[i][2];
            const sel: u32 = f[i];
            total_err += squarei(@as(i32, @intCast(br[sel])) - r) +
                squarei(@as(i32, @intCast(bg[sel])) - g) +
                squarei(@as(i32, @intCast(bb[sel])) - b);
        }
    } else {
        for (0..16) |i| {
            const r: i32 = pixels[i][0];
            const g: i32 = pixels[i][1];
            const b: i32 = pixels[i][2];

            var best_err = squarei(@as(i32, @intCast(br[0])) - r) +
                squarei(@as(i32, @intCast(bg[0])) - g) +
                squarei(@as(i32, @intCast(bb[0])) - b);
            var best_sel: u8 = 0;

            const err1 = squarei(@as(i32, @intCast(br[1])) - r) +
                squarei(@as(i32, @intCast(bg[1])) - g) +
                squarei(@as(i32, @intCast(bb[1])) - b);
            if (err1 < best_err) {
                best_err = err1;
                best_sel = 1;
            }

            const err2 = squarei(@as(i32, @intCast(br[2])) - r) +
                squarei(@as(i32, @intCast(bg[2])) - g) +
                squarei(@as(i32, @intCast(bb[2])) - b);
            if (err2 < best_err) {
                best_err = err2;
                best_sel = 2;
            }

            if (use_black) {
                const err3 = squarei(r) + squarei(g) + squarei(b);
                if (err3 < best_err) {
                    best_err = err3;
                    best_sel = 3;
                }
            }

            total_err += best_err;
            if (total_err >= cur_err) return total_err;

            sels[i] = best_sel;
        }
    }

    return total_err;
}

const g_midpoint5 = [32]f32{
    0.015686, 0.047059, 0.078431, 0.111765, 0.145098, 0.176471, 0.207843, 0.241176,
    0.274510, 0.305882, 0.337255, 0.370588, 0.403922, 0.435294, 0.466667, 0.5,
    0.533333, 0.564706, 0.596078, 0.629412, 0.662745, 0.694118, 0.725490, 0.758824,
    0.792157, 0.823529, 0.854902, 0.888235, 0.921569, 0.952941, 0.984314, 1e+37,
};

const g_midpoint6 = [64]f32{
    0.007843, 0.023529, 0.039216, 0.054902, 0.070588, 0.086275, 0.101961, 0.117647,
    0.133333, 0.149020, 0.164706, 0.180392, 0.196078, 0.211765, 0.227451, 0.245098,
    0.262745, 0.278431, 0.294118, 0.309804, 0.325490, 0.341176, 0.356863, 0.372549,
    0.388235, 0.403922, 0.419608, 0.435294, 0.450980, 0.466667, 0.482353, 0.500000,
    0.517647, 0.533333, 0.549020, 0.564706, 0.580392, 0.596078, 0.611765, 0.627451,
    0.643137, 0.658824, 0.674510, 0.690196, 0.705882, 0.721569, 0.737255, 0.754902,
    0.772549, 0.788235, 0.803922, 0.819608, 0.835294, 0.850980, 0.866667, 0.882353,
    0.898039, 0.913725, 0.929412, 0.945098, 0.960784, 0.976471, 0.992157, 1e+37,
};

fn preciseRound565(xl: Vec3F, xh: Vec3F, lr: *i32, lg: *i32, lb: *i32, hr: *i32, hg: *i32, hb: *i32) void {
    var trial_lr = truncToI32(xl[0] * 31.0);
    var trial_lg = truncToI32(xl[1] * 63.0);
    var trial_lb = truncToI32(xl[2] * 31.0);

    var trial_hr = truncToI32(xh[0] * 31.0);
    var trial_hg = truncToI32(xh[1] * 63.0);
    var trial_hb = truncToI32(xh[2] * 31.0);

    if (@as(u32, @bitCast(trial_lr | trial_lb | trial_hr | trial_hb)) > 31) {
        trial_lr = if (@as(u32, @bitCast(trial_lr)) > 31) (~trial_lr >> 31) & 31 else trial_lr;
        trial_hr = if (@as(u32, @bitCast(trial_hr)) > 31) (~trial_hr >> 31) & 31 else trial_hr;

        trial_lb = if (@as(u32, @bitCast(trial_lb)) > 31) (~trial_lb >> 31) & 31 else trial_lb;
        trial_hb = if (@as(u32, @bitCast(trial_hb)) > 31) (~trial_hb >> 31) & 31 else trial_hb;
    }

    if (@as(u32, @bitCast(trial_lg | trial_hg)) > 63) {
        trial_lg = if (@as(u32, @bitCast(trial_lg)) > 63) (~trial_lg >> 31) & 63 else trial_lg;
        trial_hg = if (@as(u32, @bitCast(trial_hg)) > 63) (~trial_hg >> 31) & 63 else trial_hg;
    }

    trial_lr = (trial_lr + @intFromBool(xl[0] > g_midpoint5[@intCast(trial_lr)])) & 31;
    trial_lg = (trial_lg + @intFromBool(xl[1] > g_midpoint6[@intCast(trial_lg)])) & 63;
    trial_lb = (trial_lb + @intFromBool(xl[2] > g_midpoint5[@intCast(trial_lb)])) & 31;

    trial_hr = (trial_hr + @intFromBool(xh[0] > g_midpoint5[@intCast(trial_hr)])) & 31;
    trial_hg = (trial_hg + @intFromBool(xh[1] > g_midpoint6[@intCast(trial_hg)])) & 63;
    trial_hb = (trial_hb + @intFromBool(xh[2] > g_midpoint5[@intCast(trial_hb)])) & 31;

    lr.* = trial_lr;
    lg.* = trial_lg;
    lb.* = trial_lb;
    hr.* = trial_hr;
    hg.* = trial_hg;
    hb.* = trial_hb;
}

fn preciseRound565NoScale(xl_in: Vec3F, xh_in: Vec3F, lr: *i32, lg: *i32, lb: *i32, hr: *i32, hg: *i32, hb: *i32) void {
    var xl = xl_in;
    var xh = xh_in;
    xl[0] *= 1.0 / 255.0;
    xl[1] *= 1.0 / 255.0;
    xl[2] *= 1.0 / 255.0;

    xh[0] *= 1.0 / 255.0;
    xh[1] *= 1.0 / 255.0;
    xh[2] *= 1.0 / 255.0;

    preciseRound565(xl, xh, lr, lg, lb, hr, hg, hb);
}

fn packUnscaled(r: i32, g: i32, b: i32) u32 {
    const v: u32 = @bitCast(b | (g << 5) | (r << 11));
    return v & 0xFFFF;
}

fn setLowColor(dst: *[8]u8, c: u32) void {
    dst[0] = @truncate(c);
    dst[1] = @truncate(c >> 8);
}

fn setHighColor(dst: *[8]u8, c: u32) void {
    dst[2] = @truncate(c);
    dst[3] = @truncate(c >> 8);
}

fn bc1Encode4(dst: *[8]u8, lr: i32, lg: i32, lb: i32, hr: i32, hg: i32, hb: i32, sels: *const [16]u8) void {
    var lc16 = packUnscaled(lr, lg, lb);
    var hc16 = packUnscaled(hr, hg, hb);

    if (lc16 == hc16) {
        var mask: u8 = 0;
        if (hc16 > 0) {
            hc16 -= 1;
        } else {
            hc16 = 0;
            lc16 = 1;
            mask = 0x55;
        }

        setLowColor(dst, lc16);
        setHighColor(dst, hc16);
        @memset(dst[4..8], mask);
    } else {
        var invert_mask: u8 = 0;
        if (lc16 < hc16) {
            std.mem.swap(u32, &lc16, &hc16);
            invert_mask = 0x55;
        }

        setLowColor(dst, lc16);
        setHighColor(dst, hc16);

        const s_sel_trans = [4]u8{ 0, 2, 3, 1 };
        var packed_sels: u32 = 0;
        for (0..16) |i| {
            packed_sels |= @as(u32, s_sel_trans[sels[i]]) << @intCast(i * 2);
        }

        dst[4] = @as(u8, @truncate(packed_sels)) ^ invert_mask;
        dst[5] = @as(u8, @truncate(packed_sels >> 8)) ^ invert_mask;
        dst[6] = @as(u8, @truncate(packed_sels >> 16)) ^ invert_mask;
        dst[7] = @as(u8, @truncate(packed_sels >> 24)) ^ invert_mask;
    }
}

fn bc1Encode3(dst: *[8]u8, lr: i32, lg: i32, lb: i32, hr: i32, hg: i32, hb: i32, sels: *const [16]u8) void {
    var lc16 = packUnscaled(lr, lg, lb);
    var hc16 = packUnscaled(hr, hg, hb);

    var invert_flag = false;
    if (lc16 > hc16) {
        std.mem.swap(u32, &lc16, &hc16);
        invert_flag = true;
    }

    setLowColor(dst, lc16);
    setHighColor(dst, hc16);

    var packed_sels: u32 = 0;
    if (invert_flag) {
        const s_sel_trans_inv = [4]u8{ 1, 0, 2, 3 };
        for (0..16) |i| {
            packed_sels |= @as(u32, s_sel_trans_inv[sels[i]]) << @intCast(i * 2);
        }
    } else {
        for (0..16) |i| {
            packed_sels |= @as(u32, sels[i]) << @intCast(i * 2);
        }
    }

    dst[4] = @truncate(packed_sels);
    dst[5] = @truncate(packed_sels >> 8);
    dst[6] = @truncate(packed_sels >> 16);
    dst[7] = @truncate(packed_sels >> 24);
}

fn try3ColorBlockUseBlack(tables: *const MatchTables, pixels: *const [16][4]u8, flags: u32, cur_err: *u32, results: *Bc1Results, force: ?*const [16]u8) bool {
    var total_r: i32 = 0;
    var total_g: i32 = 0;
    var total_b: i32 = 0;
    var max_r: i32 = 0;
    var max_g: i32 = 0;
    var max_b: i32 = 0;
    var min_r: i32 = 255;
    var min_g: i32 = 255;
    var min_b: i32 = 255;
    var total_pixels: i32 = 0;
    for (0..16) |i| {
        const r: i32 = pixels[i][0];
        const g: i32 = pixels[i][1];
        const b: i32 = pixels[i][2];
        if ((r | g | b) < 4) continue;

        max_r = @max(max_r, r);
        max_g = @max(max_g, g);
        max_b = @max(max_b, b);
        min_r = @min(min_r, r);
        min_g = @min(min_g, g);
        min_b = @min(min_b, b);
        total_r += r;
        total_g += g;
        total_b += b;

        total_pixels += 1;
    }

    if (total_pixels == 0) return false;

    const half_total_pixels = total_pixels >> 1;
    const avg_r = @divTrunc(total_r + half_total_pixels, total_pixels);
    const avg_g = @divTrunc(total_g + half_total_pixels, total_pixels);
    const avg_b = @divTrunc(total_b + half_total_pixels, total_pixels);

    var low_c: u32 = 0;
    var high_c: u32 = 0;

    var icov: [6]i32 = .{ 0, 0, 0, 0, 0, 0 };
    for (0..16) |i| {
        var r: i32 = pixels[i][0];
        var g: i32 = pixels[i][1];
        var b: i32 = pixels[i][2];
        if ((r | g | b) < 4) continue;

        r -= avg_r;
        g -= avg_g;
        b -= avg_b;

        icov[0] += r * r;
        icov[1] += r * g;
        icov[2] += r * b;
        icov[3] += g * g;
        icov[4] += g * b;
        icov[5] += b * b;
    }

    var cov: [6]f32 = undefined;
    for (0..6) |i| cov[i] = @as(f32, @floatFromInt(icov[i])) * (1.0 / 255.0);

    var xr: f32 = @floatFromInt(max_r - min_r);
    var xg: f32 = @floatFromInt(max_g - min_g);
    var xb: f32 = @floatFromInt(max_b - min_b);

    if (icov[2] < 0) xr = -xr;
    if (icov[4] < 0) xg = -xg;

    var power_iter: u32 = 0;
    while (power_iter < 4) : (power_iter += 1) {
        const r = xr * cov[0] + xg * cov[1] + xb * cov[2];
        const g = xr * cov[1] + xg * cov[3] + xb * cov[4];
        const b = xr * cov[2] + xg * cov[4] + xb * cov[5];
        xr = r;
        xg = g;
        xb = b;
    }

    const k = @max(@abs(xr), @max(@abs(xg), @abs(xb)));
    var saxis_r: i32 = 306;
    var saxis_g: i32 = 601;
    var saxis_b: i32 = 117;
    if (k >= 2.0) {
        const m = 1024.0 / k;
        saxis_r = @intFromFloat(xr * m);
        saxis_g = @intFromFloat(xg * m);
        saxis_b = @intFromFloat(xb * m);
    }

    var low_dot: i32 = std.math.maxInt(i32);
    var high_dot: i32 = std.math.minInt(i32);
    for (0..16) |i| {
        const r: i32 = pixels[i][0];
        const g: i32 = pixels[i][1];
        const b: i32 = pixels[i][2];
        if ((r | g | b) < 4) continue;

        const dot = r * saxis_r + g * saxis_g + b * saxis_b;
        if (dot < low_dot) {
            low_dot = dot;
            low_c = @intCast(i);
        }
        if (dot > high_dot) {
            high_dot = dot;
            high_c = @intCast(i);
        }
    }

    var lr: i32 = @intCast(to5(pixels[low_c][0]));
    var lg: i32 = @intCast(to6(pixels[low_c][1]));
    var lb: i32 = @intCast(to5(pixels[low_c][2]));

    var hr: i32 = @intCast(to5(pixels[high_c][0]));
    var hg: i32 = @intCast(to6(pixels[high_c][1]));
    var hb: i32 = @intCast(to5(pixels[high_c][2]));

    var trial_sels: [16]u8 = undefined;
    var trial_err = bc1FindSels3Fullerr(tables.mode, true, pixels, @intCast(lr), @intCast(lg), @intCast(lb), @intCast(hr), @intCast(hg), @intCast(hb), &trial_sels, std.math.maxInt(u32), force);

    if (trial_err != 0) {
        const total_ls_passes: u32 = if ((flags & cEncodeBC1TwoLeastSquaresPasses) != 0) 2 else 1;
        var trials: u32 = 0;
        while (trials < total_ls_passes) : (trials += 1) {
            var xl: Vec3F = undefined;
            var xh: Vec3F = undefined;
            var lr2: i32 = undefined;
            var lg2: i32 = undefined;
            var lb2: i32 = undefined;
            var hr2: i32 = undefined;
            var hg2: i32 = undefined;
            var hb2: i32 = undefined;
            if (!computeLeastSquaresEndpoints3Sel(true, pixels, &trial_sels, &xl, &xh)) {
                lr2 = @intCast(tables.match5_half[@intCast(avg_r)].hi);
                lg2 = @intCast(tables.match6_half[@intCast(avg_g)].hi);
                lb2 = @intCast(tables.match5_half[@intCast(avg_b)].hi);

                hr2 = @intCast(tables.match5_half[@intCast(avg_r)].lo);
                hg2 = @intCast(tables.match6_half[@intCast(avg_g)].lo);
                hb2 = @intCast(tables.match5_half[@intCast(avg_b)].lo);
            } else {
                preciseRound565(xl, xh, &hr2, &hg2, &hb2, &lr2, &lg2, &lb2);
            }

            if (lr == lr2 and lg == lg2 and lb == lb2 and hr == hr2 and hg == hg2 and hb == hb2)
                break;

            var trial_sels2: [16]u8 = undefined;
            const trial_err2 = bc1FindSels3Fullerr(tables.mode, true, pixels, @intCast(lr2), @intCast(lg2), @intCast(lb2), @intCast(hr2), @intCast(hg2), @intCast(hb2), &trial_sels2, trial_err, force);

            if (trial_err2 < trial_err) {
                trial_err = trial_err2;
                lr = lr2;
                lg = lg2;
                lb = lb2;
                hr = hr2;
                hg = hg2;
                hb = hb2;
                trial_sels = trial_sels2;
            } else break;
        }
    }

    if (trial_err < cur_err.*) {
        results.three_color = true;
        results.lr = lr;
        results.lg = lg;
        results.lb = lb;
        results.hr = hr;
        results.hg = hg;
        results.hb = hb;
        results.sels = trial_sels;

        cur_err.* = trial_err;

        return true;
    }

    return false;
}

fn try3ColorBlock(
    tables: *const MatchTables,
    pixels: *const [16][4]u8,
    flags: u32,
    cur_err: *u32,
    avg_r: i32,
    avg_g: i32,
    avg_b: i32,
    lr_in: i32,
    lg_in: i32,
    lb_in: i32,
    hr_in: i32,
    hg_in: i32,
    hb_in: i32,
    total_r: i32,
    total_g: i32,
    total_b: i32,
    total_orderings_to_try: u32,
    results: *Bc1Results,
    force: ?*const [16]u8,
) bool {
    if (force) |f| {
        for (f) |sel| {
            if (sel == 3) return false;
        }
    }

    var lr = lr_in;
    var lg = lg_in;
    var lb = lb_in;
    var hr = hr_in;
    var hg = hg_in;
    var hb = hb_in;

    var trial_sels: [16]u8 = undefined;
    var trial_err = bc1FindSels3Fullerr(tables.mode, false, pixels, @intCast(lr), @intCast(lg), @intCast(lb), @intCast(hr), @intCast(hg), @intCast(hb), &trial_sels, std.math.maxInt(u32), force);

    if (trial_err != 0) {
        const total_ls_passes: u32 = if ((flags & cEncodeBC1TwoLeastSquaresPasses) != 0) 2 else 1;
        var trials: u32 = 0;
        while (trials < total_ls_passes) : (trials += 1) {
            var xl: Vec3F = undefined;
            var xh: Vec3F = undefined;
            var lr2: i32 = undefined;
            var lg2: i32 = undefined;
            var lb2: i32 = undefined;
            var hr2: i32 = undefined;
            var hg2: i32 = undefined;
            var hb2: i32 = undefined;
            if (!computeLeastSquaresEndpoints3Sel(false, pixels, &trial_sels, &xl, &xh)) {
                lr2 = @intCast(tables.match5_half[@intCast(avg_r)].hi);
                lg2 = @intCast(tables.match6_half[@intCast(avg_g)].hi);
                lb2 = @intCast(tables.match5_half[@intCast(avg_b)].hi);

                hr2 = @intCast(tables.match5_half[@intCast(avg_r)].lo);
                hg2 = @intCast(tables.match6_half[@intCast(avg_g)].lo);
                hb2 = @intCast(tables.match5_half[@intCast(avg_b)].lo);
            } else {
                preciseRound565(xl, xh, &hr2, &hg2, &hb2, &lr2, &lg2, &lb2);
            }

            if (lr == lr2 and lg == lg2 and lb == lb2 and hr == hr2 and hg == hg2 and hb == hb2)
                break;

            var trial_sels2: [16]u8 = undefined;
            const trial_err2 = bc1FindSels3Fullerr(tables.mode, false, pixels, @intCast(lr2), @intCast(lg2), @intCast(lb2), @intCast(hr2), @intCast(hg2), @intCast(hb2), &trial_sels2, trial_err, force);

            if (trial_err2 < trial_err) {
                trial_err = trial_err2;
                lr = lr2;
                lg = lg2;
                lb = lb2;
                hr = hr2;
                hg = hg2;
                hb = hb2;
                trial_sels = trial_sels2;
            } else break;
        }
    }

    if (trial_err != 0 and (flags & cEncodeBC1UseLikelyTotalOrderings) != 0 and total_orderings_to_try != 0) {
        var h: Hist3 = .{};
        for (trial_sels) |sel| h.h[sel] += 1;

        const orig_total_order_index = h.lookupIndex();

        const r0: i32 = @intCast((@as(u32, @intCast(lr)) << 3) | (@as(u32, @intCast(lr)) >> 2));
        const g0: i32 = @intCast((@as(u32, @intCast(lg)) << 2) | (@as(u32, @intCast(lg)) >> 4));
        const b0: i32 = @intCast((@as(u32, @intCast(lb)) << 3) | (@as(u32, @intCast(lb)) >> 2));
        const r3: i32 = @intCast((@as(u32, @intCast(hr)) << 3) | (@as(u32, @intCast(hr)) >> 2));
        const g3: i32 = @intCast((@as(u32, @intCast(hg)) << 2) | (@as(u32, @intCast(hg)) >> 4));
        const b3: i32 = @intCast((@as(u32, @intCast(hb)) << 3) | (@as(u32, @intCast(hb)) >> 2));

        const ar = r3 - r0;
        const ag = g3 - g0;
        const ab = b3 - b0;

        var dots: [16]i32 = undefined;
        for (0..16) |i| {
            const r: i32 = pixels[i][0];
            const g: i32 = pixels[i][1];
            const b: i32 = pixels[i][2];
            const d: i32 = 0x1000000 + (r * ar + g * ag + b * ab);
            dots[i] = (d << 4) + @as(i32, @intCast(i));
        }

        std.mem.sort(i32, &dots, {}, std.sort.asc(i32));

        var r_sum: [17]u32 = undefined;
        var g_sum: [17]u32 = undefined;
        var b_sum: [17]u32 = undefined;
        var r: u32 = 0;
        var g: u32 = 0;
        var b: u32 = 0;
        for (0..16) |i| {
            const p: u32 = @as(u32, @bitCast(dots[i])) & 15;

            r_sum[i] = r;
            g_sum[i] = g;
            b_sum[i] = b;

            r += pixels[p][0];
            g += pixels[p][1];
            b += pixels[p][2];
        }

        r_sum[16] = @intCast(total_r);
        g_sum[16] = @intCast(total_g);
        b_sum[16] = @intCast(total_b);

        const q_total: u32 = if ((flags & cEncodeBC1Exhaustive) != 0) NUM_UNIQUE_TOTAL_ORDERINGS3 else @min(total_orderings_to_try, MAX_TOTAL_ORDERINGS3);
        var q: u32 = 0;
        while (q < q_total) : (q += 1) {
            const s: u32 = if ((flags & cEncodeBC1Exhaustive) != 0) q else g_best3[orig_total_order_index][q];

            var trial_lr: i32 = undefined;
            var trial_lg: i32 = undefined;
            var trial_lb: i32 = undefined;
            var trial_hr: i32 = undefined;
            var trial_hg: i32 = undefined;
            var trial_hb: i32 = undefined;

            if (s == TOTAL_ORDER_3_0_16 or s == TOTAL_ORDER_3_1_16 or s == TOTAL_ORDER_3_2_16) {
                trial_lr = @intCast(tables.match5_half[@intCast(avg_r)].hi);
                trial_lg = @intCast(tables.match6_half[@intCast(avg_g)].hi);
                trial_lb = @intCast(tables.match5_half[@intCast(avg_b)].hi);

                trial_hr = @intCast(tables.match5_half[@intCast(avg_r)].lo);
                trial_hg = @intCast(tables.match6_half[@intCast(avg_g)].lo);
                trial_hb = @intCast(tables.match5_half[@intCast(avg_b)].lo);
            } else {
                var xl: Vec3F = undefined;
                var xh: Vec3F = undefined;
                computeLeastSquaresEndpoints3Sums(&xl, &xh, total_r, total_g, total_b, g_selector_factors3[s][0], g_selector_factors3[s][1], g_selector_factors3[s][2], s, &r_sum, &g_sum, &b_sum);

                preciseRound565(xl, xh, &trial_hr, &trial_hg, &trial_hb, &trial_lr, &trial_lg, &trial_lb);
            }

            var trial_sels2: [16]u8 = undefined;
            const trial_err2 = bc1FindSels3Fullerr(tables.mode, false, pixels, @intCast(trial_lr), @intCast(trial_lg), @intCast(trial_lb), @intCast(trial_hr), @intCast(trial_hg), @intCast(trial_hb), &trial_sels2, std.math.maxInt(u32), force);

            if (trial_err2 < trial_err) {
                trial_err = trial_err2;

                lr = trial_lr;
                lg = trial_lg;
                lb = trial_lb;

                hr = trial_hr;
                hg = trial_hg;
                hb = trial_hb;

                trial_sels = trial_sels2;
            }
        }
    }

    if (trial_err < cur_err.*) {
        results.three_color = true;
        results.lr = lr;
        results.lg = lg;
        results.lb = lb;
        results.hr = hr;
        results.hg = hg;
        results.hb = hb;
        results.sels = trial_sels;

        cur_err.* = trial_err;

        return true;
    }

    return false;
}

fn encodeBc1SolidBlockInto(tables: *const MatchTables, dst: *[8]u8, fr: u32, fg: u32, fb: u32, allow_3color: bool) void {
    var mask: u32 = 0xAA;
    var max16: i32 = -1;
    var min16: i32 = 0;

    if (allow_3color) {
        const err4 = @as(u32, tables.match5_equals1[fr].e) + tables.match6_equals1[fg].e + tables.match5_equals1[fb].e;
        const err3 = @as(u32, tables.match5_half[fr].e) + tables.match6_half[fg].e + tables.match5_half[fb].e;

        if (err3 < err4) {
            max16 = (@as(i32, tables.match5_half[fr].hi) << 11) | (@as(i32, tables.match6_half[fg].hi) << 5) | tables.match5_half[fb].hi;
            min16 = (@as(i32, tables.match5_half[fr].lo) << 11) | (@as(i32, tables.match6_half[fg].lo) << 5) | tables.match5_half[fb].lo;

            if (max16 > min16) std.mem.swap(i32, &max16, &min16);
        }
    }

    if (max16 == -1) {
        max16 = (@as(i32, tables.match5_equals1[fr].hi) << 11) | (@as(i32, tables.match6_equals1[fg].hi) << 5) | tables.match5_equals1[fb].hi;
        min16 = (@as(i32, tables.match5_equals1[fr].lo) << 11) | (@as(i32, tables.match6_equals1[fg].lo) << 5) | tables.match5_equals1[fb].lo;

        if (min16 == max16) {
            mask = 0;

            if (min16 > 0) {
                min16 -= 1;
            } else {
                max16 = 1;
                min16 = 0;
                mask = 0x55;
            }
        }

        if (max16 < min16) {
            std.mem.swap(i32, &max16, &min16);
            mask ^= 0x55;
        }
    }

    const max_u: u32 = @bitCast(max16);
    const min_u: u32 = @bitCast(min16);
    dst[0] = @truncate(max_u);
    dst[1] = @truncate(max_u >> 8);
    dst[2] = @truncate(min_u);
    dst[3] = @truncate(min_u >> 8);
    dst[4] = @truncate(mask);
    dst[5] = @truncate(mask);
    dst[6] = @truncate(mask);
    dst[7] = @truncate(mask);
}

fn bc1PickInitial(
    pixels: *const [16][4]u8,
    flags: u32,
    grayscale_flag: bool,
    min_r: i32,
    min_g: i32,
    min_b: i32,
    max_r: i32,
    max_g: i32,
    max_b: i32,
    avg_r: i32,
    avg_g: i32,
    avg_b: i32,
    total_r: i32,
    total_g: i32,
    total_b: i32,
    lr: *i32,
    lg: *i32,
    lb: *i32,
    hr: *i32,
    hg: *i32,
    hb: *i32,
) void {
    if (grayscale_flag) {
        const fr: u32 = pixels[0][0];

        if ((max_r - min_r) < 2) {
            lr.* = @intCast(to5(fr));
            lb.* = @intCast(to5(fr));
            hr.* = @intCast(to5(fr));
            hb.* = @intCast(to5(fr));
            lg.* = @intCast(to6(fr));
            hg.* = @intCast(to6(fr));
        } else {
            lr.* = @intCast(to5(@intCast(min_r)));
            lb.* = @intCast(to5(@intCast(min_r)));
            lg.* = @intCast(to6(@intCast(min_r)));

            hr.* = @intCast(to5(@intCast(max_r)));
            hb.* = @intCast(to5(@intCast(max_r)));
            hg.* = @intCast(to6(@intCast(max_r)));
        }
    } else if ((flags & cEncodeBC1Use2DLS) != 0) {
        var big_chan: u32 = 0;
        var min_chan_val = min_r;
        var max_chan_val = max_r;
        if ((max_g - min_g) > (max_chan_val - min_chan_val)) {
            big_chan = 1;
            min_chan_val = min_g;
            max_chan_val = max_g;
        }

        if ((max_b - min_b) > (max_chan_val - min_chan_val)) {
            big_chan = 2;
            min_chan_val = min_b;
            max_chan_val = max_b;
        }

        var sum_xy_r: i32 = 0;
        var sum_xy_g: i32 = 0;
        var sum_xy_b: i32 = 0;
        var l: Vec3F = undefined;
        var h: Vec3F = undefined;
        if (big_chan == 0) {
            for (pixels) |pixel| {
                const r: i32 = pixel[0];
                const g: i32 = pixel[1];
                const b: i32 = pixel[2];
                sum_xy_r += r * r;
                sum_xy_g += r * g;
                sum_xy_b += r * b;
            }

            const sum_x = total_r;
            const sum_x2 = sum_xy_r;

            var div: f32 = @floatFromInt(16 * sum_x2 - sum_x * sum_x);
            var b_y: f32 = 0.0;
            var b_z: f32 = 0.0;
            if (@abs(div) > 1.0e-8) {
                div = 1.0 / div;
                b_y = @as(f32, @floatFromInt(16 * sum_xy_g - sum_x * total_g)) * div;
                b_z = @as(f32, @floatFromInt(16 * sum_xy_b - sum_x * total_b)) * div;
            }

            const a_y = (@as(f32, @floatFromInt(total_g)) - b_y * @as(f32, @floatFromInt(sum_x))) / 16.0;
            const a_z = (@as(f32, @floatFromInt(total_b)) - b_z * @as(f32, @floatFromInt(sum_x))) / 16.0;

            l[1] = a_y + b_y * @as(f32, @floatFromInt(min_chan_val));
            l[2] = a_z + b_z * @as(f32, @floatFromInt(min_chan_val));

            h[1] = a_y + b_y * @as(f32, @floatFromInt(max_chan_val));
            h[2] = a_z + b_z * @as(f32, @floatFromInt(max_chan_val));

            const dg = h[1] - l[1];
            const db = h[2] - l[2];

            h[1] = l[1] + dg * (15.0 / 16.0);
            h[2] = l[2] + db * (15.0 / 16.0);

            l[1] = l[1] + dg * (1.0 / 16.0);
            l[2] = l[2] + db * (1.0 / 16.0);

            const d: f32 = @floatFromInt(max_chan_val - min_chan_val);
            const fmin_chan_val = @as(f32, @floatFromInt(min_chan_val)) + d * (1.0 / 16.0);
            const fmax_chan_val = @as(f32, @floatFromInt(min_chan_val)) + d * (15.0 / 16.0);

            l[0] = fmin_chan_val;
            h[0] = fmax_chan_val;
        } else if (big_chan == 1) {
            for (pixels) |pixel| {
                const r: i32 = pixel[0];
                const g: i32 = pixel[1];
                const b: i32 = pixel[2];
                sum_xy_r += g * r;
                sum_xy_g += g * g;
                sum_xy_b += g * b;
            }

            const sum_x = total_g;
            const sum_x2 = sum_xy_g;

            var div: f32 = @floatFromInt(16 * sum_x2 - sum_x * sum_x);
            var b_x: f32 = 0.0;
            var b_z: f32 = 0.0;
            if (@abs(div) > 1.0e-8) {
                div = 1.0 / div;
                b_x = @as(f32, @floatFromInt(16 * sum_xy_r - sum_x * total_r)) * div;
                b_z = @as(f32, @floatFromInt(16 * sum_xy_b - sum_x * total_b)) * div;
            }

            const a_x = (@as(f32, @floatFromInt(total_r)) - b_x * @as(f32, @floatFromInt(sum_x))) / 16.0;
            const a_z = (@as(f32, @floatFromInt(total_b)) - b_z * @as(f32, @floatFromInt(sum_x))) / 16.0;

            l[0] = a_x + b_x * @as(f32, @floatFromInt(min_chan_val));
            l[2] = a_z + b_z * @as(f32, @floatFromInt(min_chan_val));

            h[0] = a_x + b_x * @as(f32, @floatFromInt(max_chan_val));
            h[2] = a_z + b_z * @as(f32, @floatFromInt(max_chan_val));

            const dr = h[0] - l[0];
            const db = h[2] - l[2];

            h[0] = l[0] + dr * (15.0 / 16.0);
            h[2] = l[2] + db * (15.0 / 16.0);

            l[0] = l[0] + dr * (1.0 / 16.0);
            l[2] = l[2] + db * (1.0 / 16.0);

            const d: f32 = @floatFromInt(max_chan_val - min_chan_val);
            const fmin_chan_val = @as(f32, @floatFromInt(min_chan_val)) + d * (1.0 / 16.0);
            const fmax_chan_val = @as(f32, @floatFromInt(min_chan_val)) + d * (15.0 / 16.0);

            l[1] = fmin_chan_val;
            h[1] = fmax_chan_val;
        } else {
            for (pixels) |pixel| {
                const r: i32 = pixel[0];
                const g: i32 = pixel[1];
                const b: i32 = pixel[2];
                sum_xy_r += b * r;
                sum_xy_g += b * g;
                sum_xy_b += b * b;
            }

            const sum_x = total_b;
            const sum_x2 = sum_xy_b;

            var div: f32 = @floatFromInt(16 * sum_x2 - sum_x * sum_x);
            var b_x: f32 = 0.0;
            var b_y: f32 = 0.0;
            if (@abs(div) > 1.0e-8) {
                div = 1.0 / div;
                b_x = @as(f32, @floatFromInt(16 * sum_xy_r - sum_x * total_r)) * div;
                b_y = @as(f32, @floatFromInt(16 * sum_xy_g - sum_x * total_g)) * div;
            }

            const a_x = (@as(f32, @floatFromInt(total_r)) - b_x * @as(f32, @floatFromInt(sum_x))) / 16.0;
            const a_y = (@as(f32, @floatFromInt(total_g)) - b_y * @as(f32, @floatFromInt(sum_x))) / 16.0;

            l[0] = a_x + b_x * @as(f32, @floatFromInt(min_chan_val));
            l[1] = a_y + b_y * @as(f32, @floatFromInt(min_chan_val));

            h[0] = a_x + b_x * @as(f32, @floatFromInt(max_chan_val));
            h[1] = a_y + b_y * @as(f32, @floatFromInt(max_chan_val));

            const dr = h[0] - l[0];
            const dg = h[1] - l[1];

            h[0] = l[0] + dr * (15.0 / 16.0);
            h[1] = l[1] + dg * (15.0 / 16.0);

            l[0] = l[0] + dr * (1.0 / 16.0);
            l[1] = l[1] + dg * (1.0 / 16.0);

            const d: f32 = @floatFromInt(max_chan_val - min_chan_val);
            const fmin_chan_val = @as(f32, @floatFromInt(min_chan_val)) + d * (1.0 / 16.0);
            const fmax_chan_val = @as(f32, @floatFromInt(min_chan_val)) + d * (15.0 / 16.0);

            l[2] = fmin_chan_val;
            h[2] = fmax_chan_val;
        }

        preciseRound565NoScale(l, h, lr, lg, lb, hr, hg, hb);
    } else if ((flags & cEncodeBC1BoundingBox) != 0) {
        var l: Vec3F = undefined;
        var h: Vec3F = undefined;
        l[0] = @as(f32, @floatFromInt(min_r)) * (1.0 / 255.0);
        l[1] = @as(f32, @floatFromInt(min_g)) * (1.0 / 255.0);
        l[2] = @as(f32, @floatFromInt(min_b)) * (1.0 / 255.0);

        h[0] = @as(f32, @floatFromInt(max_r)) * (1.0 / 255.0);
        h[1] = @as(f32, @floatFromInt(max_g)) * (1.0 / 255.0);
        h[2] = @as(f32, @floatFromInt(max_b)) * (1.0 / 255.0);

        const bias = 8.0 / 255.0;
        const inset_r = (h[0] - l[0] - bias) * (1.0 / 16.0);
        const inset_g = (h[1] - l[1] - bias) * (1.0 / 16.0);
        const inset_b = (h[2] - l[2] - bias) * (1.0 / 16.0);

        l[0] = clampf(l[0] + inset_r, 0.0, 1.0);
        l[1] = clampf(l[1] + inset_g, 0.0, 1.0);
        l[2] = clampf(l[2] + inset_b, 0.0, 1.0);

        h[0] = clampf(h[0] - inset_r, 0.0, 1.0);
        h[1] = clampf(h[1] - inset_g, 0.0, 1.0);
        h[2] = clampf(h[2] - inset_b, 0.0, 1.0);

        var icov_xz: i32 = 0;
        var icov_yz: i32 = 0;
        for (pixels) |pixel| {
            const r: i32 = @as(i32, pixel[0]) - avg_r;
            const g: i32 = @as(i32, pixel[1]) - avg_g;
            const b: i32 = @as(i32, pixel[2]) - avg_b;
            icov_xz += r * b;
            icov_yz += g * b;
        }

        if (icov_xz < 0) std.mem.swap(f32, &l[0], &h[0]);
        if (icov_yz < 0) std.mem.swap(f32, &l[1], &h[1]);

        preciseRound565(l, h, lr, lg, lb, hr, hg, hb);
    } else if ((flags & cEncodeBC1BoundingBoxInt) != 0) {
        var minr = min_r;
        var ming = min_g;
        var minb = min_b;
        var maxr = max_r;
        var maxg = max_g;
        var maxb = max_b;

        const inset_r = (max_r - min_r - 8) >> 4;
        const inset_g = (max_g - min_g - 8) >> 4;
        const inset_b = (max_b - min_b - 8) >> 4;

        minr += inset_r;
        ming += inset_g;
        minb += inset_b;
        if (@as(u32, @bitCast(minr | ming | minb)) > 255) {
            minr = clampi(minr, 0, 255);
            ming = clampi(ming, 0, 255);
            minb = clampi(minb, 0, 255);
        }

        maxr -= inset_r;
        maxg -= inset_g;
        maxb -= inset_b;
        if (@as(u32, @bitCast(maxr | maxg | maxb)) > 255) {
            maxr = clampi(maxr, 0, 255);
            maxg = clampi(maxg, 0, 255);
            maxb = clampi(maxb, 0, 255);
        }

        var icov_xz: i32 = 0;
        var icov_yz: i32 = 0;
        for (pixels) |pixel| {
            const r: i32 = @as(i32, pixel[0]) - avg_r;
            const g: i32 = @as(i32, pixel[1]) - avg_g;
            const b: i32 = @as(i32, pixel[2]) - avg_b;
            icov_xz += r * b;
            icov_yz += g * b;
        }

        var x0 = minr;
        var y0 = ming;
        var x1 = maxr;
        var y1 = maxg;

        if (icov_xz < 0) std.mem.swap(i32, &x0, &x1);
        if (icov_yz < 0) std.mem.swap(i32, &y0, &y1);

        lr.* = @intCast(to5(@intCast(x0)));
        lg.* = @intCast(to6(@intCast(y0)));
        lb.* = @intCast(to5(@intCast(minb)));

        hr.* = @intCast(to5(@intCast(x1)));
        hg.* = @intCast(to6(@intCast(y1)));
        hb.* = @intCast(to5(@intCast(maxb)));
    } else {
        var low_c: u32 = 0;
        var high_c: u32 = 0;

        var icov: [6]i32 = .{ 0, 0, 0, 0, 0, 0 };
        for (pixels) |pixel| {
            const r: i32 = @as(i32, pixel[0]) - avg_r;
            const g: i32 = @as(i32, pixel[1]) - avg_g;
            const b: i32 = @as(i32, pixel[2]) - avg_b;
            icov[0] += r * r;
            icov[1] += r * g;
            icov[2] += r * b;
            icov[3] += g * g;
            icov[4] += g * b;
            icov[5] += b * b;
        }

        var saxis_r: i32 = 306;
        var saxis_g: i32 = 601;
        var saxis_b: i32 = 117;

        var xr: f32 = @floatFromInt(max_r - min_r);
        var xg: f32 = @floatFromInt(max_g - min_g);
        var xb: f32 = @floatFromInt(max_b - min_b);

        if (icov[2] < 0) xr = -xr;
        if (icov[4] < 0) xg = -xg;

        var cov: [6]f32 = undefined;
        for (0..6) |i| cov[i] = @as(f32, @floatFromInt(icov[i])) * (1.0 / 255.0);

        const total_power_iters: u32 = if ((flags & cEncodeBC1Use6PowerIters) != 0) 6 else 4;
        var power_iter: u32 = 0;
        while (power_iter < total_power_iters) : (power_iter += 1) {
            const r = xr * cov[0] + xg * cov[1] + xb * cov[2];
            const g = xr * cov[1] + xg * cov[3] + xb * cov[4];
            const b = xr * cov[2] + xg * cov[4] + xb * cov[5];
            xr = r;
            xg = g;
            xb = b;
        }

        const k = @max(@abs(xr), @max(@abs(xg), @abs(xb)));
        if (k >= 2.0) {
            const m = 2048.0 / k;
            saxis_r = @intFromFloat(xr * m);
            saxis_g = @intFromFloat(xg * m);
            saxis_b = @intFromFloat(xb * m);
        }

        var low_dot: i32 = std.math.maxInt(i32);
        var high_dot: i32 = std.math.minInt(i32);

        saxis_r = @bitCast(@as(u32, @bitCast(saxis_r)) << 4);
        saxis_g = @bitCast(@as(u32, @bitCast(saxis_g)) << 4);
        saxis_b = @bitCast(@as(u32, @bitCast(saxis_b)) << 4);

        var i: usize = 0;
        while (i < 16) : (i += 4) {
            const dot0 = ((@as(i32, pixels[i + 0][0]) * saxis_r + @as(i32, pixels[i + 0][1]) * saxis_g + @as(i32, pixels[i + 0][2]) * saxis_b) & ~@as(i32, 0xF)) + @as(i32, @intCast(i));
            const dot1 = ((@as(i32, pixels[i + 1][0]) * saxis_r + @as(i32, pixels[i + 1][1]) * saxis_g + @as(i32, pixels[i + 1][2]) * saxis_b) & ~@as(i32, 0xF)) + @as(i32, @intCast(i + 1));
            const dot2 = ((@as(i32, pixels[i + 2][0]) * saxis_r + @as(i32, pixels[i + 2][1]) * saxis_g + @as(i32, pixels[i + 2][2]) * saxis_b) & ~@as(i32, 0xF)) + @as(i32, @intCast(i + 2));
            const dot3 = ((@as(i32, pixels[i + 3][0]) * saxis_r + @as(i32, pixels[i + 3][1]) * saxis_g + @as(i32, pixels[i + 3][2]) * saxis_b) & ~@as(i32, 0xF)) + @as(i32, @intCast(i + 3));

            const min_d01 = @min(dot0, dot1);
            const max_d01 = @max(dot0, dot1);

            const min_d23 = @min(dot2, dot3);
            const max_d23 = @max(dot2, dot3);

            const min_d = @min(min_d01, min_d23);
            const max_d = @max(max_d01, max_d23);

            low_dot = @min(low_dot, min_d);
            high_dot = @max(high_dot, max_d);
        }
        low_c = @as(u32, @bitCast(low_dot)) & 15;
        high_c = @as(u32, @bitCast(high_dot)) & 15;

        lr.* = @intCast(to5(pixels[low_c][0]));
        lg.* = @intCast(to6(pixels[low_c][1]));
        lb.* = @intCast(to5(pixels[low_c][2]));

        hr.* = @intCast(to5(pixels[high_c][0]));
        hg.* = @intCast(to6(pixels[high_c][1]));
        hb.* = @intCast(to5(pixels[high_c][2]));
    }
}

const s_adjacent_voxels = [16][4]i8{
    .{ 1, 0, 0, 3 }, // 0
    .{ 0, 1, 0, 4 }, // 1
    .{ 0, 0, 1, 5 }, // 2
    .{ -1, 0, 0, 0 }, // 3
    .{ 0, -1, 0, 1 }, // 4
    .{ 0, 0, -1, 2 }, // 5
    .{ 1, 1, 0, 9 }, // 6
    .{ 1, 0, 1, 10 }, // 7
    .{ 0, 1, 1, 11 }, // 8
    .{ -1, -1, 0, 6 }, // 9
    .{ -1, 0, -1, 7 }, // 10
    .{ 0, -1, -1, 8 }, // 11
    .{ -1, 1, 0, 13 }, // 12
    .{ 1, -1, 0, 12 }, // 13
    .{ 0, -1, 1, 15 }, // 14
    .{ 0, 1, -1, 14 }, // 15
};

fn encodeBc1EndpointSearch(mode: Bc1Approx, pixels: *const [16][4]u8, any_black_pixels: bool, flags: u32, results: *Bc1Results, cur_err_in: u32, force: ?*const [16]u8) void {
    var cur_err = cur_err_in;
    var prev_improvement_index: i32 = 0;
    var forbidden_direction: i32 = -1;

    const endpoint_search_rounds: i32 = @intCast((flags & cEncodeBC1EndpointSearchRoundsMask) >> cEncodeBC1EndpointSearchRoundsShift);
    var i: i32 = 0;
    while (i < endpoint_search_rounds) : (i += 1) {
        if (forbidden_direction == (i & 31)) continue;

        const voxel = s_adjacent_voxels[@intCast(i & 15)];
        const delta = [3]i32{ voxel[0], voxel[1], voxel[2] };

        var trial_lr = results.lr;
        var trial_lg = results.lg;
        var trial_lb = results.lb;
        var trial_hr = results.hr;
        var trial_hg = results.hg;
        var trial_hb = results.hb;

        if (((i >> 4) & 1) != 0) {
            trial_lr = clampi(trial_lr + delta[0], 0, 31);
            trial_lg = clampi(trial_lg + delta[1], 0, 63);
            trial_lb = clampi(trial_lb + delta[2], 0, 31);
        } else {
            trial_hr = clampi(trial_hr + delta[0], 0, 31);
            trial_hg = clampi(trial_hg + delta[1], 0, 63);
            trial_hb = clampi(trial_hb + delta[2], 0, 31);
        }

        var trial_sels: [16]u8 = undefined;

        var trial_err: u32 = undefined;
        if (results.three_color) {
            trial_err = bc1FindSels3Fullerr(mode, any_black_pixels and ((flags & cEncodeBC1Use3ColorBlocksForBlackPixels) != 0), pixels, @intCast(trial_lr), @intCast(trial_lg), @intCast(trial_lb), @intCast(trial_hr), @intCast(trial_hg), @intCast(trial_hb), &trial_sels, cur_err, force);
        } else {
            trial_err = bc1FindSels4(mode, flags, pixels, @intCast(trial_lr), @intCast(trial_lg), @intCast(trial_lb), @intCast(trial_hr), @intCast(trial_hg), @intCast(trial_hb), &trial_sels, cur_err, force);
        }

        if (trial_err < cur_err) {
            cur_err = trial_err;

            forbidden_direction = @as(i32, s_adjacent_voxels[@intCast(i & 15)][3]) | (i & 16);

            results.lr = trial_lr;
            results.lg = trial_lg;
            results.lb = trial_lb;
            results.hr = trial_hr;
            results.hg = trial_hg;
            results.hb = trial_hb;

            results.sels = trial_sels;

            prev_improvement_index = i;
        }

        if (i - prev_improvement_index > 32) break;
    }
}

fn threeColorFlags(allow_3color: bool, transparent_black: bool) u32 {
    var flags: u32 = 0;
    if (allow_3color) flags |= cEncodeBC1Use3ColorBlocks;
    if (transparent_black) flags |= cEncodeBC1Use3ColorBlocksForBlackPixels;
    return flags;
}

fn bc1LevelParams(level: u8, allow_3color: bool, transparent_black: bool, flags: *u32, total4: *u32, total3: *u32) void {
    total4.* = 1;
    total3.* = 1;
    switch (level) {
        0 => flags.* = cEncodeBC1BoundingBoxInt,
        1 => flags.* = cEncodeBC1Use2DLS,
        2 => flags.* = 0,
        3 => flags.* = cEncodeBC1TwoLeastSquaresPasses,
        4 => flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFullMSEEval | cEncodeBC1Use6PowerIters,
        5 => flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFasterMSEEval,
        6 => flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFasterMSEEval | cEncodeBC1UseLikelyTotalOrderings,
        7 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFasterMSEEval | cEncodeBC1UseLikelyTotalOrderings;
            total4.* = 4;
        },
        8 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFasterMSEEval | cEncodeBC1UseLikelyTotalOrderings;
            total4.* = 8;
        },
        9 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseLikelyTotalOrderings;
            total4.* = 11;
            total3.* = 3;
        },
        10 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseLikelyTotalOrderings;
            total4.* = 20;
            total3.* = 8;
        },
        11 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseLikelyTotalOrderings;
            total4.* = 28;
            total3.* = 16;
        },
        12 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseLikelyTotalOrderings;
            total4.* = 32;
            total3.* = 32;
        },
        13 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFullMSEEval | cEncodeBC1UseLikelyTotalOrderings | cEncodeBC1Use6PowerIters | (20 << cEncodeBC1EndpointSearchRoundsShift) | cEncodeBC1TryAllInitialEndponts;
            total4.* = 32;
            total3.* = 32;
        },
        14 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFullMSEEval | cEncodeBC1UseLikelyTotalOrderings | cEncodeBC1Use6PowerIters | (32 << cEncodeBC1EndpointSearchRoundsShift) | cEncodeBC1TryAllInitialEndponts;
            total4.* = 32;
            total3.* = 32;
        },
        15 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFullMSEEval | cEncodeBC1UseLikelyTotalOrderings | cEncodeBC1Use6PowerIters | (32 << cEncodeBC1EndpointSearchRoundsShift) | cEncodeBC1TryAllInitialEndponts;
            total4.* = (((32 + MAX_TOTAL_ORDERINGS4) / 2) + 32) / 2;
            total3.* = 32;
        },
        16 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFullMSEEval | cEncodeBC1UseLikelyTotalOrderings | cEncodeBC1Use6PowerIters | (256 << cEncodeBC1EndpointSearchRoundsShift) | cEncodeBC1TryAllInitialEndponts;
            total4.* = (32 + MAX_TOTAL_ORDERINGS4) / 2;
            total3.* = 32;
        },
        17 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFullMSEEval | cEncodeBC1UseLikelyTotalOrderings | cEncodeBC1Use6PowerIters | (256 << cEncodeBC1EndpointSearchRoundsShift) | cEncodeBC1TryAllInitialEndponts;
            total4.* = MAX_TOTAL_ORDERINGS4;
            total3.* = 32;
        },
        18 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFullMSEEval | cEncodeBC1UseLikelyTotalOrderings | cEncodeBC1Use6PowerIters | cEncodeBC1Iterative | (256 << cEncodeBC1EndpointSearchRoundsShift) | cEncodeBC1TryAllInitialEndponts;
            total4.* = MAX_TOTAL_ORDERINGS4;
            total3.* = 32;
        },
        19 => {
            flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFullMSEEval | cEncodeBC1UseLikelyTotalOrderings | cEncodeBC1Use6PowerIters | cEncodeBC1Exhaustive | cEncodeBC1Iterative | (256 << cEncodeBC1EndpointSearchRoundsShift) | cEncodeBC1TryAllInitialEndponts;
            total4.* = 32;
            total3.* = 32;
        },
        else => flags.* = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseFasterMSEEval,
    }

    if (level >= 5)
        flags.* |= threeColorFlags(allow_3color, transparent_black);
}

fn activeTables() *const MatchTables {
    // Keep one snapshot for the whole block, even if init changes the mode.
    return g_active_tables.load(.acquire) orelse selectTables(null);
}

/// The low-level BC1 entry point: explicit flags, total orderings and
/// optional forced selectors.
pub fn encodeBc1LowLevel(pixels: *const [16][4]u8, flags: u32, total_orderings_to_try: u32, total_orderings_to_try3: u32, force_selectors: ?*const [16]u8) [8]u8 {
    const tables = activeTables();

    // A BC1 selector is a 2-bit field. Upstream asserts this in its forced
    // selector path; a larger value would be truncated on write.
    if (force_selectors) |forced| {
        for (forced) |sel| std.debug.assert(sel <= 3);
    }

    var dst: [8]u8 = undefined;

    const fr: u32 = pixels[0][0];
    const fg: u32 = pixels[0][1];
    const fb: u32 = pixels[0][2];

    var j: u32 = 15;
    while (j >= 1) : (j -= 1) {
        if (pixels[j][0] != fr or pixels[j][1] != fg or pixels[j][2] != fb) break;
    }

    if (j == 0) {
        encodeBc1SolidBlockInto(tables, &dst, fr, fg, fb, (flags & (cEncodeBC1Use3ColorBlocks | cEncodeBC1Use3ColorBlocksForBlackPixels)) != 0);
        return dst;
    }

    var total_r: i32 = @intCast(fr);
    var total_g: i32 = @intCast(fg);
    var total_b: i32 = @intCast(fb);

    var max_r: i32 = @intCast(fr);
    var max_g: i32 = @intCast(fg);
    var max_b: i32 = @intCast(fb);
    var min_r: i32 = @intCast(fr);
    var min_g: i32 = @intCast(fg);
    var min_b: i32 = @intCast(fb);

    var grayscale_flag: bool = fr == fg and fr == fb;
    var any_black_pixels: bool = (fr | fg | fb) < 4;

    for (1..16) |i| {
        const r: i32 = pixels[i][0];
        const g: i32 = pixels[i][1];
        const b: i32 = pixels[i][2];

        grayscale_flag = grayscale_flag and r == g and r == b;
        any_black_pixels = any_black_pixels or ((r | g | b) < 4);

        max_r = @max(max_r, r);
        max_g = @max(max_g, g);
        max_b = @max(max_b, b);
        min_r = @min(min_r, r);
        min_g = @min(min_g, g);
        min_b = @min(min_b, b);
        total_r += r;
        total_g += g;
        total_b += b;
    }

    const avg_r: i32 = (total_r + 8) >> 4;
    const avg_g: i32 = (total_g + 8) >> 4;
    const avg_b: i32 = (total_b + 8) >> 4;

    var results: Bc1Results = .{};
    results.three_color = false;

    var sels: [16]u8 = undefined;
    var lr: i32 = 0;
    var lg: i32 = 0;
    var lb: i32 = 0;
    var hr: i32 = 0;
    var hg: i32 = 0;
    var hb: i32 = 0;
    var orig_lr: i32 = 0;
    var orig_lg: i32 = 0;
    var orig_lb: i32 = 0;
    var orig_hr: i32 = 0;
    var orig_hg: i32 = 0;
    var orig_hb: i32 = 0;

    const needs_block_error = (flags & (cEncodeBC1UseLikelyTotalOrderings | cEncodeBC1Use3ColorBlocks | cEncodeBC1UseFullMSEEval | cEncodeBC1EndpointSearchRoundsMask)) != 0 or
        (any_black_pixels and ((flags & cEncodeBC1Use3ColorBlocksForBlackPixels) != 0));

    var cur_err: u32 = std.math.maxInt(u32);

    if (!needs_block_error) {
        bc1PickInitial(pixels, flags, grayscale_flag, min_r, min_g, min_b, max_r, max_g, max_b, avg_r, avg_g, avg_b, total_r, total_g, total_b, &lr, &lg, &lb, &hr, &hg, &hb);

        orig_lr = lr;
        orig_lg = lg;
        orig_lb = lb;
        orig_hr = hr;
        orig_hg = hg;
        orig_hb = hb;

        bc1FindSels4Noerr(tables.mode, pixels, @intCast(lr), @intCast(lg), @intCast(lb), @intCast(hr), @intCast(hg), @intCast(hb), &sels, force_selectors);

        const total_ls_passes: u32 = if ((flags & cEncodeBC1TwoLeastSquaresPasses) != 0) 2 else 1;
        var ls_pass: u32 = 0;
        while (ls_pass < total_ls_passes) : (ls_pass += 1) {
            var trial_lr: i32 = undefined;
            var trial_lg: i32 = undefined;
            var trial_lb: i32 = undefined;
            var trial_hr: i32 = undefined;
            var trial_hg: i32 = undefined;
            var trial_hb: i32 = undefined;

            var xl: Vec3F = undefined;
            var xh: Vec3F = undefined;
            if (!computeLeastSquaresEndpoints4Sel(pixels, &sels, &xl, &xh, total_r, total_g, total_b)) {
                trial_lr = @intCast(tables.match5_equals1[@intCast(avg_r)].hi);
                trial_lg = @intCast(tables.match6_equals1[@intCast(avg_g)].hi);
                trial_lb = @intCast(tables.match5_equals1[@intCast(avg_b)].hi);

                trial_hr = @intCast(tables.match5_equals1[@intCast(avg_r)].lo);
                trial_hg = @intCast(tables.match6_equals1[@intCast(avg_g)].lo);
                trial_hb = @intCast(tables.match5_equals1[@intCast(avg_b)].lo);
            } else {
                preciseRound565(xl, xh, &trial_hr, &trial_hg, &trial_hb, &trial_lr, &trial_lg, &trial_lb);
            }

            if (lr == trial_lr and lg == trial_lg and lb == trial_lb and hr == trial_hr and hg == trial_hg and hb == trial_hb)
                break;

            bc1FindSels4Noerr(tables.mode, pixels, @intCast(trial_lr), @intCast(trial_lg), @intCast(trial_lb), @intCast(trial_hr), @intCast(trial_hg), @intCast(trial_hb), &sels, force_selectors);

            lr = trial_lr;
            lg = trial_lg;
            lb = trial_lb;
            hr = trial_hr;
            hg = trial_hg;
            hb = trial_hb;
        }
    } else {
        const total_rounds: u32 = if ((flags & cEncodeBC1TryAllInitialEndponts) != 0) 2 else 1;
        var round: u32 = 0;
        while (round < total_rounds) : (round += 1) {
            var modified_flags = flags;
            if (round == 1) {
                modified_flags &= ~(cEncodeBC1Use2DLS | cEncodeBC1BoundingBox);
                modified_flags |= cEncodeBC1BoundingBox;
            }

            var round_lr: i32 = undefined;
            var round_lg: i32 = undefined;
            var round_lb: i32 = undefined;
            var round_hr: i32 = undefined;
            var round_hg: i32 = undefined;
            var round_hb: i32 = undefined;
            var round_sels: [16]u8 = undefined;

            bc1PickInitial(pixels, modified_flags, grayscale_flag, min_r, min_g, min_b, max_r, max_g, max_b, avg_r, avg_g, avg_b, total_r, total_g, total_b, &round_lr, &round_lg, &round_lb, &round_hr, &round_hg, &round_hb);

            const orig_round_lr = round_lr;
            const orig_round_lg = round_lg;
            const orig_round_lb = round_lb;
            const orig_round_hr = round_hr;
            const orig_round_hg = round_hg;
            const orig_round_hb = round_hb;

            var round_err = bc1FindSels4(tables.mode, flags, pixels, @intCast(round_lr), @intCast(round_lg), @intCast(round_lb), @intCast(round_hr), @intCast(round_hg), @intCast(round_hb), &round_sels, std.math.maxInt(u32), force_selectors);

            const total_ls_passes: u32 = if ((flags & cEncodeBC1TwoLeastSquaresPasses) != 0) 2 else 1;
            var ls_pass: u32 = 0;
            while (ls_pass < total_ls_passes) : (ls_pass += 1) {
                var trial_lr: i32 = undefined;
                var trial_lg: i32 = undefined;
                var trial_lb: i32 = undefined;
                var trial_hr: i32 = undefined;
                var trial_hg: i32 = undefined;
                var trial_hb: i32 = undefined;

                var xl: Vec3F = undefined;
                var xh: Vec3F = undefined;
                if (!computeLeastSquaresEndpoints4Sel(pixels, &round_sels, &xl, &xh, total_r, total_g, total_b)) {
                    trial_lr = @intCast(tables.match5_equals1[@intCast(avg_r)].hi);
                    trial_lg = @intCast(tables.match6_equals1[@intCast(avg_g)].hi);
                    trial_lb = @intCast(tables.match5_equals1[@intCast(avg_b)].hi);

                    trial_hr = @intCast(tables.match5_equals1[@intCast(avg_r)].lo);
                    trial_hg = @intCast(tables.match6_equals1[@intCast(avg_g)].lo);
                    trial_hb = @intCast(tables.match5_equals1[@intCast(avg_b)].lo);
                } else {
                    preciseRound565(xl, xh, &trial_hr, &trial_hg, &trial_hb, &trial_lr, &trial_lg, &trial_lb);
                }

                if (round_lr == trial_lr and round_lg == trial_lg and round_lb == trial_lb and round_hr == trial_hr and round_hg == trial_hg and round_hb == trial_hb)
                    break;

                var trial_sels: [16]u8 = undefined;
                const trial_err = bc1FindSels4(tables.mode, flags, pixels, @intCast(trial_lr), @intCast(trial_lg), @intCast(trial_lb), @intCast(trial_hr), @intCast(trial_hg), @intCast(trial_hb), &trial_sels, round_err, force_selectors);

                if (trial_err < round_err) {
                    round_lr = trial_lr;
                    round_lg = trial_lg;
                    round_lb = trial_lb;

                    round_hr = trial_hr;
                    round_hg = trial_hg;
                    round_hb = trial_hb;

                    round_err = trial_err;
                    round_sels = trial_sels;
                } else break;
            }

            if (round_err <= cur_err) {
                cur_err = round_err;

                lr = round_lr;
                lg = round_lg;
                lb = round_lb;
                hr = round_hr;
                hg = round_hg;
                hb = round_hb;

                orig_lr = orig_round_lr;
                orig_lg = orig_round_lg;
                orig_lb = orig_round_lb;
                orig_hr = orig_round_hr;
                orig_hg = orig_round_hg;
                orig_hb = orig_round_hb;

                sels = round_sels;
            }
        }
    }

    if (cur_err != 0 and (flags & cEncodeBC1UseLikelyTotalOrderings) != 0) {
        const total_iters: u32 = if ((flags & cEncodeBC1Iterative) != 0) 2 else 1;
        var iter_index: u32 = 0;
        while (iter_index < total_iters) : (iter_index += 1) {
            const orig_err = cur_err;

            var h: Hist4 = .{};
            for (sels) |sel| h.h[sel] += 1;

            const orig_total_order_index = h.lookupIndex();

            const r0: i32 = @intCast((@as(u32, @intCast(lr)) << 3) | (@as(u32, @intCast(lr)) >> 2));
            const g0: i32 = @intCast((@as(u32, @intCast(lg)) << 2) | (@as(u32, @intCast(lg)) >> 4));
            const b0: i32 = @intCast((@as(u32, @intCast(lb)) << 3) | (@as(u32, @intCast(lb)) >> 2));
            const r3: i32 = @intCast((@as(u32, @intCast(hr)) << 3) | (@as(u32, @intCast(hr)) >> 2));
            const g3: i32 = @intCast((@as(u32, @intCast(hg)) << 2) | (@as(u32, @intCast(hg)) >> 4));
            const b3: i32 = @intCast((@as(u32, @intCast(hb)) << 3) | (@as(u32, @intCast(hb)) >> 2));

            const ar = r3 - r0;
            const ag = g3 - g0;
            const ab = b3 - b0;

            var dots: [16]i32 = undefined;
            for (0..16) |i| {
                const r: i32 = pixels[i][0];
                const g: i32 = pixels[i][1];
                const b: i32 = pixels[i][2];
                const d: i32 = 0x1000000 + (r * ar + g * ag + b * ab);
                dots[i] = (d << 4) + @as(i32, @intCast(i));
            }

            std.mem.sort(i32, &dots, {}, std.sort.asc(i32));

            var r_sum: [17]u32 = undefined;
            var g_sum: [17]u32 = undefined;
            var b_sum: [17]u32 = undefined;
            var r: u32 = 0;
            var g: u32 = 0;
            var b: u32 = 0;
            for (0..16) |i| {
                const p: u32 = @as(u32, @bitCast(dots[i])) & 15;

                r_sum[i] = r;
                g_sum[i] = g;
                b_sum[i] = b;

                r += pixels[p][0];
                g += pixels[p][1];
                b += pixels[p][2];
            }

            r_sum[16] = @intCast(total_r);
            g_sum[16] = @intCast(total_g);
            b_sum[16] = @intCast(total_b);

            const q_total: u32 = if ((flags & cEncodeBC1Exhaustive) != 0) NUM_UNIQUE_TOTAL_ORDERINGS4 else std.math.clamp(total_orderings_to_try, MIN_TOTAL_ORDERINGS, MAX_TOTAL_ORDERINGS4);
            var q: u32 = 0;
            while (q < q_total) : (q += 1) {
                const s: u32 = if ((flags & cEncodeBC1Exhaustive) != 0) q else g_best4[orig_total_order_index][q];

                var trial_lr: i32 = undefined;
                var trial_lg: i32 = undefined;
                var trial_lb: i32 = undefined;
                var trial_hr: i32 = undefined;
                var trial_hg: i32 = undefined;
                var trial_hb: i32 = undefined;

                if (s == TOTAL_ORDER_4_0_16 or s == TOTAL_ORDER_4_1_16 or s == TOTAL_ORDER_4_2_16 or s == TOTAL_ORDER_4_3_16) {
                    trial_lr = @intCast(tables.match5_equals1[@intCast(avg_r)].hi);
                    trial_lg = @intCast(tables.match6_equals1[@intCast(avg_g)].hi);
                    trial_lb = @intCast(tables.match5_equals1[@intCast(avg_b)].hi);

                    trial_hr = @intCast(tables.match5_equals1[@intCast(avg_r)].lo);
                    trial_hg = @intCast(tables.match6_equals1[@intCast(avg_g)].lo);
                    trial_hb = @intCast(tables.match5_equals1[@intCast(avg_b)].lo);
                } else {
                    var xl: Vec3F = undefined;
                    var xh: Vec3F = undefined;
                    computeLeastSquaresEndpoints4Sums(&xl, &xh, total_r, total_g, total_b, g_selector_factors4[s][0], g_selector_factors4[s][1], g_selector_factors4[s][2], s, &r_sum, &g_sum, &b_sum);

                    preciseRound565(xl, xh, &trial_hr, &trial_hg, &trial_hb, &trial_lr, &trial_lg, &trial_lb);
                }

                var trial_sels: [16]u8 = undefined;
                const trial_err = bc1FindSels4(tables.mode, flags, pixels, @intCast(trial_lr), @intCast(trial_lg), @intCast(trial_lb), @intCast(trial_hr), @intCast(trial_hg), @intCast(trial_hb), &trial_sels, cur_err, force_selectors);

                if (trial_err < cur_err) {
                    cur_err = trial_err;

                    lr = trial_lr;
                    lg = trial_lg;
                    lb = trial_lb;

                    hr = trial_hr;
                    hg = trial_hg;
                    hb = trial_hb;

                    sels = trial_sels;
                }
            }

            if (cur_err == 0 or cur_err == orig_err) break;
        }
    }

    results.lr = lr;
    results.lg = lg;
    results.lb = lb;
    results.hr = hr;
    results.hg = hg;
    results.hb = hb;
    results.sels = sels;
    results.three_color = false;

    if (((flags & (cEncodeBC1Use3ColorBlocks | cEncodeBC1Use3ColorBlocksForBlackPixels)) != 0) and cur_err != 0) {
        if ((flags & cEncodeBC1Use3ColorBlocks) != 0) {
            _ = try3ColorBlock(tables, pixels, flags, &cur_err, avg_r, avg_g, avg_b, orig_lr, orig_lg, orig_lb, orig_hr, orig_hg, orig_hb, total_r, total_g, total_b, total_orderings_to_try3, &results, force_selectors);
        }

        if (any_black_pixels and ((flags & cEncodeBC1Use3ColorBlocksForBlackPixels) != 0)) {
            _ = try3ColorBlockUseBlack(tables, pixels, flags, &cur_err, &results, force_selectors);
        }
    }

    if ((flags & cEncodeBC1EndpointSearchRoundsMask) != 0 and cur_err != 0) {
        encodeBc1EndpointSearch(tables.mode, pixels, any_black_pixels, flags, &results, cur_err, force_selectors);
    }

    if (results.three_color) {
        bc1Encode3(&dst, results.lr, results.lg, results.lb, results.hr, results.hg, results.hb, &results.sels);
    } else {
        bc1Encode4(&dst, results.lr, results.lg, results.lb, results.hr, results.hg, results.hb, &results.sels);
    }

    return dst;
}

/// Encode one 4x4 block to BC1 at a quality level 0..19. Level 19 is
/// upstream's hidden exhaustive mode, kept for tests and training. Alpha is
/// ignored.
pub fn encodeBc1(level: u8, pixels: *const [16][4]u8, allow_3color: bool, transparent_black: bool) [8]u8 {
    var flags: u32 = undefined;
    var total4: u32 = undefined;
    var total3: u32 = undefined;
    bc1LevelParams(level, allow_3color, transparent_black, &flags, &total4, &total3);

    return encodeBc1LowLevel(pixels, flags, total4, total3, null);
}

/// BC3 with the HQ BC4 encoder on alpha and the level-`level` BC1 encoder on
/// RGB (upstream `encode_bc3_hq`).
pub fn encodeBc3(level: u8, pixels: *const [16][4]u8, alpha_search_rad: u32, alpha_modes: u32) [16]u8 {
    var alpha: [16]u8 = undefined;
    for (pixels, 0..) |pixel, i| alpha[i] = pixel[3];

    const a = encodeBc4Hq(&alpha, alpha_search_rad, alpha_modes, null);

    var block: [16]u8 = undefined;
    block[0..8].* = a.block;
    block[8..16].* = encodeBc1(level, pixels, false, false);
    return block;
}

/// BC3 with the fast BC4 encoder on alpha (upstream `encode_bc3`).
pub fn encodeBc3Basic(level: u8, pixels: *const [16][4]u8) [16]u8 {
    var alpha: [16]u8 = undefined;
    for (pixels, 0..) |pixel, i| alpha[i] = pixel[3];

    var block: [16]u8 = undefined;
    block[0..8].* = encodeBc4Basic(&alpha);
    block[8..16].* = encodeBc1(level, pixels, false, false);
    return block;
}

fn fixtureBlock(raw: []const u8, width: usize, bx: usize, by: usize) [16][4]u8 {
    var block: [16][4]u8 = undefined;
    for (0..4) |y| {
        for (0..4) |x| {
            const src = ((by * 4 + y) * width + bx * 4 + x) * 4;
            block[y * 4 + x] = .{ raw[src], raw[src + 1], raw[src + 2], raw[src + 3] };
        }
    }
    return block;
}

fn expectBc1Fixture(raw: []const u8, expected: []const u8, level: u8, allow_3color: bool, transparent_black: bool) !void {
    const width = 128;
    const blocks_x = width / 4;
    const blocks_y = 64 / 4;
    try std.testing.expectEqual(blocks_x * blocks_y * 8, expected.len);

    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            const block = fixtureBlock(raw, width, bx, by);

            const encoded = encodeBc1(level, &block, allow_3color, transparent_black);
            const index = by * blocks_x + bx;
            if (!std.mem.eql(u8, expected[index * 8 ..][0..8], &encoded)) {
                std.debug.print("BC1 mismatch level {d} allow_3color={} transparent_black={} block x={d} y={d}\n", .{ level, allow_3color, transparent_black, bx, by });
                std.debug.print("  expected {x}\n  encoded  {x}\n", .{ expected[index * 8 ..][0..8], encoded });
                return error.Bc1Mismatch;
            }
        }
    }
}

fn expectBc3Fixture(raw: []const u8, expected: []const u8, level: u8, radius: u32) !void {
    const width = 128;
    const blocks_x = width / 4;
    const blocks_y = 64 / 4;
    try std.testing.expectEqual(blocks_x * blocks_y * 16, expected.len);

    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            const block = fixtureBlock(raw, width, bx, by);

            const encoded = encodeBc3(level, &block, radius, BC4_USE_ALL_MODES);
            const index = by * blocks_x + bx;
            if (!std.mem.eql(u8, expected[index * 16 ..][0..16], &encoded)) {
                std.debug.print("BC3 mismatch level {d} block x={d} y={d}\n", .{ level, bx, by });
                std.debug.print("  expected {x}\n  encoded  {x}\n", .{ expected[index * 16 ..][0..16], encoded });
                return error.Bc3Mismatch;
            }
        }
    }
}

test "BC1 matches the upstream encoder at every level" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");

    inline for (0..20) |level| {
        const expected = @embedFile(std.fmt.comptimePrint("rgbcx/fixtures/mixed_128x64_bc1_level{d}.bin", .{level}));
        try expectBc1Fixture(raw, expected, @intCast(level), false, false);
    }

    inline for (5..20) |level| {
        const expected = @embedFile(std.fmt.comptimePrint("rgbcx/fixtures/mixed_128x64_bc1_level{d}_3color.bin", .{level}));
        try expectBc1Fixture(raw, expected, @intCast(level), true, true);
    }
}

test "BC3 matches the upstream HQ encoder" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");

    inline for (.{ 0, 10, 18 }) |level| {
        const expected = @embedFile(std.fmt.comptimePrint("rgbcx/fixtures/mixed_128x64_bc3_level{d}.bin", .{level}));
        try expectBc3Fixture(raw, expected, @intCast(level), BC4_DEFAULT_SEARCH_RAD);
    }

    const expected_r5 = @embedFile("rgbcx/fixtures/mixed_128x64_bc3_level18_r5.bin");
    try expectBc3Fixture(raw, expected_r5, 18, 5);
}

/// Upstream `encode_bc1_solid_block`: encode one solid colour, possibly with
/// the three-colour mode when it is cheaper.
pub fn encodeBc1SolidBlock(r: u32, g: u32, b: u32, allow_3color: bool) [8]u8 {
    var block: [8]u8 = undefined;
    encodeBc1SolidBlockInto(activeTables(), &block, r, g, b, allow_3color);
    return block;
}

/// `encodeBc1` with upstream's optional forced selectors.
pub fn encodeBc1Force(
    level: u8,
    pixels: *const [16][4]u8,
    allow_3color: bool,
    transparent_black: bool,
    force_selectors: ?*const [16]u8,
) [8]u8 {
    var flags: u32 = undefined;
    var total4: u32 = undefined;
    var total3: u32 = undefined;
    bc1LevelParams(level, allow_3color, transparent_black, &flags, &total4, &total3);
    return encodeBc1LowLevel(pixels, flags, total4, total3, force_selectors);
}

/// The fast BC5 encoder: two independently encoded BC4 channels
/// (upstream `encode_bc5`).
pub fn encodeBc5Basic(pixels: *const [16][4]u8, chan0: usize, chan1: usize) [16]u8 {
    _ = activeTables();
    std.debug.assert(chan0 < 4 and chan1 < 4);
    var first: [16]u8 = undefined;
    var second: [16]u8 = undefined;
    for (pixels, 0..) |pixel, i| {
        first[i] = pixel[chan0];
        second[i] = pixel[chan1];
    }
    var block: [16]u8 = undefined;
    block[0..8].* = encodeBc4Basic(&first);
    block[8..16].* = encodeBc4Basic(&second);
    return block;
}

/// The layout errors the stride-taking wrappers report. Upstream takes a raw
/// pointer and a stride and reads whatever lies there; a Zig caller hands over
/// a slice, so a layout that does not fit the buffer is refused instead of read
/// or written past. `decode.zig` declares the same set for its two decoders.
pub const StridedError = error{ StrideTooSmall, BufferTooShort };

/// The two channels BC5 encodes are byte offsets inside a pixel, as upstream's
/// are: any `chan < stride` names a byte, so an interleaved buffer wider than
/// RGBA (say eight bytes per texel) can encode channels 4 and 7. Returns the
/// larger channel.
fn stridedChannels(stride: usize, chan0: usize, chan1: usize) StridedError!usize {
    if (stride == 0 or chan0 >= stride or chan1 >= stride) return error.StrideTooSmall;
    return @max(chan0, chan1);
}

/// Whether sixteen samples, one every `stride` bytes at `channel`, fit in
/// `bytes`. The arithmetic is checked, so a huge stride is a refusal rather
/// than an overflow.
fn stridedFits(bytes: []const u8, stride: usize, channel: usize) StridedError!void {
    if (stride == 0) return error.StrideTooSmall;
    const last = std.math.mul(usize, 15, stride) catch return error.BufferTooShort;
    const end = std.math.add(usize, last, channel + 1) catch return error.BufferTooShort;
    if (bytes.len < end) return error.BufferTooShort;
}

/// Upstream's `encode_bc4(pDst, pPixels, stride)`: sixteen values, one every
/// `stride` bytes, rather than a packed array.
pub fn encodeBc4Strided(pixels: []const u8, stride: usize) StridedError![8]u8 {
    try stridedFits(pixels, stride, 0);
    var gathered: [16]u8 = undefined;
    for (0..16) |i| gathered[i] = pixels[i * stride];
    return encodeBc4Basic(&gathered);
}

/// Upstream's `encode_bc4_hq(pDst, pPixels, stride, search_rad, mode_flag,
/// pForce_selectors)`. Forced selectors, when given, are also one every
/// `stride` bytes.
pub fn encodeBc4HqStrided(
    pixels: []const u8,
    stride: usize,
    search_rad: u32,
    mode_flags: u32,
    force_selectors: ?[]const u8,
) StridedError!Bc4Result {
    try stridedFits(pixels, stride, 0);
    var gathered: [16]u8 = undefined;
    for (0..16) |i| gathered[i] = pixels[i * stride];
    var forced_storage: [16]u8 = undefined;
    var forced: ?*const [16]u8 = null;
    if (force_selectors) |raw| {
        try stridedFits(raw, stride, 0);
        for (0..16) |i| forced_storage[i] = raw[i * stride];
        forced = &forced_storage;
    }
    return encodeBc4Hq(&gathered, search_rad, mode_flags, forced);
}

/// Upstream's `encode_bc5(pDst, pPixels, chan0, chan1, stride)`: two channels
/// gathered from pixels `stride` bytes apart.
pub fn encodeBc5Strided(pixels: []const u8, chan0: usize, chan1: usize, stride: usize) StridedError![16]u8 {
    const furthest = try stridedChannels(stride, chan0, chan1);
    try stridedFits(pixels, stride, furthest);
    var first: [16]u8 = undefined;
    var second: [16]u8 = undefined;
    for (0..16) |i| {
        const base = i * stride;
        first[i] = pixels[base + chan0];
        second[i] = pixels[base + chan1];
    }
    var block: [16]u8 = undefined;
    block[0..8].* = encodeBc4Basic(&first);
    block[8..16].* = encodeBc4Basic(&second);
    return block;
}

/// Upstream's `encode_bc5_hq(pDst, pPixels, chan0, chan1, stride,
/// alpha_search_rad, alpha_modes)`.
pub fn encodeBc5HqStrided(
    pixels: []const u8,
    chan0: usize,
    chan1: usize,
    stride: usize,
    search_rad: u32,
    mode_flags: u32,
) StridedError![16]u8 {
    const furthest = try stridedChannels(stride, chan0, chan1);
    try stridedFits(pixels, stride, furthest);
    var first: [16]u8 = undefined;
    var second: [16]u8 = undefined;
    for (0..16) |i| {
        const base = i * stride;
        first[i] = pixels[base + chan0];
        second[i] = pixels[base + chan1];
    }
    return encodeBc5HqFromChannels(&first, &second, search_rad, mode_flags);
}

/// The two-gathered-channels core of BC5, shared by the packed and strided HQ
/// entry points.
fn encodeBc5HqFromChannels(first: *const [16]u8, second: *const [16]u8, search_rad: u32, mode_flags: u32) [16]u8 {
    const r = encodeBc4Hq(first, search_rad, mode_flags, null);
    const g = encodeBc4Hq(second, search_rad, mode_flags, null);
    var block: [16]u8 = undefined;
    block[0..8].* = r.block;
    block[8..16].* = g.block;
    return block;
}

/// The flag-taking BC3 overload: BC4 alpha plus BC1 colour with
/// `total_orderings_to_try` on the colour half. Three-colour flags are cleared,
/// as upstream does for BC3.
pub fn encodeBc3WithFlags(
    pixels: *const [16][4]u8,
    flags_in: u32,
    total_orderings_to_try: u32,
) [16]u8 {
    const flags = flags_in & ~(cEncodeBC1Use3ColorBlocksForBlackPixels | cEncodeBC1Use3ColorBlocks);

    var alpha: [16]u8 = undefined;
    for (pixels, 0..) |pixel, i| alpha[i] = pixel[3];

    var block: [16]u8 = undefined;
    block[0..8].* = encodeBc4Basic(&alpha);
    block[8..16].* = encodeBc1LowLevel(pixels, flags, total_orderings_to_try, DEFAULT_TOTAL_ORDERINGS_TO_TRY3, null);
    return block;
}

test "the strided BC4 and BC5 encoders match the packed ones" {
    var pixels: [16][4]u8 = undefined;
    var seed: u32 = 0x1234_5678;
    for (&pixels) |*pixel| {
        for (pixel) |*channel| {
            seed = seed *% 1664525 +% 1013904223;
            channel.* = @truncate(seed >> 24);
        }
    }

    const all_modes = BC4_USE_MODE8_FLAG | BC4_USE_MODE6_FLAG;
    const pixel_bytes = std.mem.asBytes(&pixels);
    for ([_]usize{ 1, 2, 3, 4, 5, 8 }) |stride| {
        // The blue channel one value every `stride` bytes: BC4 has no channel
        // argument, so the strided form reads the first byte of each slot. Only
        // the stride-1 case is the packed layout.
        var buffer: [15 * 8 + 4]u8 = @splat(0xEE);
        var packed_values: [16]u8 = undefined;
        for (pixels, 0..) |pixel, i| {
            buffer[i * stride] = pixel[2];
            packed_values[i] = pixel[2];
        }

        try std.testing.expectEqualSlices(u8, &encodeBc4Basic(&packed_values), &(try encodeBc4Strided(buffer[0 .. 15 * stride + 1], stride)));
        // Equal error is not the block: two encodings of these pixels can
        // share an error and differ in the bytes that get stored.
        const hq_packed = encodeBc4Hq(&packed_values, 3, all_modes, null);
        const hq_strided = try encodeBc4HqStrided(buffer[0 .. 15 * stride + 1], stride, 3, all_modes, null);
        try std.testing.expectEqualSlices(u8, &hq_packed.block, &hq_strided.block);
        try std.testing.expectEqual(hq_packed.err, hq_strided.err);
        if (stride >= 4) {
            // Channels 2 and 3, one pixel every `stride` bytes, with the other
            // bytes left as padding. Stride 4 is the packed RGBA layout; 5 and
            // 8 are not, so a gather that ignores its stride fails there.
            var spaced: [15 * 8 + 4]u8 = @splat(0xEE);
            for (pixels, 0..) |pixel, j| {
                spaced[j * stride + 2] = pixel[2];
                spaced[j * stride + 3] = pixel[3];
            }
            const spaced_len = 15 * stride + 4;
            try std.testing.expectEqualSlices(u8, &encodeBc5Basic(&pixels, 2, 3), &(try encodeBc5Strided(spaced[0..spaced_len], 2, 3, stride)));
            try std.testing.expectEqualSlices(
                u8,
                &encodeBc5Hq(&pixels, 2, 3, 3, all_modes),
                &(try encodeBc5HqStrided(spaced[0..spaced_len], 2, 3, stride, 3, all_modes)),
            );
        }
    }

    // Forced selectors arrive in the same layout as the pixels.
    var forced_buffer: [15 * 4 + 1]u8 = @splat(0);
    var forced_packed: [16]u8 = undefined;
    for (0..16) |i| {
        forced_buffer[i * 4] = @intCast(i % 8);
        forced_packed[i] = @intCast(i % 8);
    }
    const packed_forced = encodeBc4Hq(&forced_packed, 0, all_modes, &forced_packed);
    const strided_forced = try encodeBc4HqStrided(&forced_buffer, 4, 0, all_modes, &forced_buffer);
    try std.testing.expectEqualSlices(u8, &packed_forced.block, &strided_forced.block);

    // The channels are byte offsets inside a pixel, as upstream's are, so a
    // buffer wider than RGBA can carry them past the fourth byte.
    var wide: [16 * 16]u8 = @splat(0xEE);
    var wide_first: [16]u8 = undefined;
    var wide_second: [16]u8 = undefined;
    for (pixels, 0..) |pixel, i| {
        wide[i * 16 + 6] = pixel[0];
        wide[i * 16 + 13] = pixel[3];
        wide_first[i] = pixel[0];
        wide_second[i] = pixel[3];
    }
    try std.testing.expectEqualSlices(u8, &encodeBc5Basic(&pixels, 0, 3), &(try encodeBc5Strided(&wide, 6, 13, 16)));
    try std.testing.expectEqualSlices(
        u8,
        &encodeBc5Hq(&pixels, 0, 3, 3, all_modes),
        &(try encodeBc5HqStrided(&wide, 6, 13, 16, 3, all_modes)),
    );

    // A stride the buffer cannot hold, or none at all, is refused.
    try std.testing.expectError(error.StrideTooSmall, encodeBc4Strided(&forced_buffer, 0));
    try std.testing.expectError(error.BufferTooShort, encodeBc4Strided(forced_buffer[0 .. 15 * 4], 4));
    try std.testing.expectError(error.BufferTooShort, encodeBc4Strided(&forced_buffer, 1 << 40));
    // A channel at or past the stride is a pixel layout with no such byte.
    try std.testing.expectError(error.StrideTooSmall, encodeBc5Strided(pixel_bytes, 4, 3, 4));
    try std.testing.expectError(error.StrideTooSmall, encodeBc5Strided(pixel_bytes, 0, 9, 8));
}

test "the public wrappers compose the same blocks as the internals" {
    const pixels: [16][4]u8 = @splat(.{ 17, 34, 51, 200 });

    try std.testing.expectEqualSlices(u8, &encodeBc1SolidBlock(17, 34, 51, false), &encodeBc1SolidBlockIntoResult(17, 34, 51, false));

    const bc5 = encodeBc5Basic(&pixels, 0, 1);
    var red: [16]u8 = undefined;
    var green: [16]u8 = undefined;
    for (pixels, 0..) |pixel, i| {
        red[i] = pixel[0];
        green[i] = pixel[1];
    }
    try std.testing.expectEqualSlices(u8, &encodeBc4Basic(&red), bc5[0..8]);
    try std.testing.expectEqualSlices(u8, &encodeBc4Basic(&green), bc5[8..16]);

    const bc3 = encodeBc3WithFlags(&pixels, 0, DEFAULT_TOTAL_ORDERINGS_TO_TRY);
    var alpha: [16]u8 = undefined;
    for (pixels, 0..) |pixel, i| alpha[i] = pixel[3];
    try std.testing.expectEqualSlices(u8, &encodeBc4Basic(&alpha), bc3[0..8]);
}

test "the wrappers match the upstream entry points" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    const width = 128;
    const blocks_x = width / 4;
    const blocks_y = 64 / 4;

    const bc1_force = @embedFile("rgbcx/fixtures/mixed_128x64_bc1_force.bin");
    const bc1_solid = @embedFile("rgbcx/fixtures/mixed_128x64_bc1_solid.bin");
    const bc3_flags = @embedFile("rgbcx/fixtures/mixed_128x64_bc3_flags.bin");
    const bc4_force = @embedFile("rgbcx/fixtures/mixed_128x64_bc4_force.bin");
    const bc5_basic = @embedFile("rgbcx/fixtures/mixed_128x64_bc5_basic.bin");

    // The patterns tools/wrapper-probe.cpp passes. A BC1 selector is 2 bits and
    // a BC4 selector 3, so the two differ.
    var bc1_sels: [16]u8 = undefined;
    var bc4_sels: [16]u8 = undefined;
    for (0..16) |i| {
        bc1_sels[i] = @intCast((i * 5 + 1) & 3);
        bc4_sels[i] = @intCast((i * 3 + 2) & 7);
    }

    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            const block = fixtureBlock(raw, width, bx, by);
            const index = by * blocks_x + bx;

            try std.testing.expectEqualSlices(u8, bc1_force[index * 8 ..][0..8], &encodeBc1Force(18, &block, true, true, &bc1_sels));

            const first = block[0];
            try std.testing.expectEqualSlices(u8, bc1_solid[index * 8 ..][0..8], &encodeBc1SolidBlock(first[0], first[1], first[2], true));

            const flags = cEncodeBC1TwoLeastSquaresPasses | cEncodeBC1UseLikelyTotalOrderings;
            try std.testing.expectEqualSlices(u8, bc3_flags[index * 16 ..][0..16], &encodeBc3WithFlags(&block, flags, 8));

            var red: [16]u8 = undefined;
            for (block, 0..) |pixel, i| red[i] = pixel[0];
            try std.testing.expectEqualSlices(u8, bc4_force[index * 8 ..][0..8], &encodeBc4Hq(&red, 5, BC4_USE_ALL_MODES, &bc4_sels).block);

            try std.testing.expectEqualSlices(u8, bc5_basic[index * 16 ..][0..16], &encodeBc5Basic(&block, 0, 1));
        }
    }
}

fn encodeBc1SolidBlockIntoResult(r: u32, g: u32, b: u32, allow_3color: bool) [8]u8 {
    var block: [8]u8 = undefined;
    encodeBc1SolidBlockInto(activeTables(), &block, r, g, b, allow_3color);
    return block;
}

fn expectBc3BasicFixture(raw: []const u8, expected: []const u8, level: u8) !void {
    const width = 128;
    const blocks_x = width / 4;
    const blocks_y = 64 / 4;
    try std.testing.expectEqual(blocks_x * blocks_y * 16, expected.len);

    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            const block = fixtureBlock(raw, width, bx, by);
            const encoded = encodeBc3Basic(level, &block);
            const index = by * blocks_x + bx;
            try std.testing.expectEqualSlices(u8, expected[index * 16 ..][0..16], &encoded);
        }
    }
}

test "basic BC3 matches the upstream fast-alpha encoder" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    inline for (.{ 0, 18 }) |level| {
        const expected = @embedFile(std.fmt.comptimePrint("rgbcx/fixtures/mixed_128x64_bc3_basic_level{d}.bin", .{level}));
        try expectBc3BasicFixture(raw, expected, @intCast(level));
    }
}

test "an encoder called before init selects the ideal tables itself" {
    const pixels: [16][4]u8 = @splat(.{ 11, 0, 0, 255 });

    init(.ideal);
    const expected = encodeBc1(18, &pixels, false, false);
    defer init(.ideal);

    // This colour selects different endpoints with NVIDIA's approximation.
    // Leave both sets cached and clear the selection to exercise lazy init.
    init(.nvidia);
    const stale = encodeBc1(18, &pixels, false, false);
    try std.testing.expect(!std.mem.eql(u8, &expected, &stale));
    g_active_tables.store(null, .monotonic);
    try std.testing.expectEqualSlices(u8, &expected, &encodeBc1(18, &pixels, false, false));
    try std.testing.expectEqual(Bc1Approx.ideal, activeTables().mode);
}

test "changing the BC1 approximation preserves the tables an encoder has acquired" {
    if (@import("builtin").single_threaded) return error.SkipZigTest;

    const Probe = struct {
        fn read() void {
            for (0..4096) |i| {
                std.mem.doNotOptimizeAway(encodeBc1SolidBlock(@intCast(i % 256), 103, 187, true));
            }
        }
    };
    init(.ideal);
    defer init(.ideal);
    const ideal = activeTables();
    const expected = ideal.match5_equals1;
    const reader = try std.Thread.spawn(.{}, Probe.read, .{});
    init(.nvidia);
    reader.join();
    try std.testing.expectEqual(Bc1Approx.nvidia, activeTables().mode);
    try std.testing.expectEqualSlices(MatchEntry, &expected, &ideal.match5_equals1);
}

test "BC1 blocks use a complete approximation while the mode changes" {
    if (@import("builtin").single_threaded) return error.SkipZigTest;

    const Probe = struct {
        fn blocks() [65][8]u8 {
            var output: [65][8]u8 = undefined;
            for (output[0..64], 0..) |*block, i| {
                block.* = encodeBc1SolidBlock(@intCast(i * 4), 72, 139, true);
            }
            const pixels = fixtureBlock(@embedFile("bc7e/fixtures/mixed_128x64.rgba"), 128, 10, 5);
            output[64] = encodeBc1(10, &pixels, true, true);
            return output;
        }

        fn changeMode(start: *std.Io.Event) void {
            start.waitUncancelable(std.testing.io);
            for (0..4) |_| {
                init(.nvidia);
                init(.ideal);
            }
        }
    };

    init(.nvidia);
    const nvidia = Probe.blocks();
    init(.ideal);
    const ideal = Probe.blocks();
    try std.testing.expect(!std.mem.eql(u8, std.mem.asBytes(&ideal), std.mem.asBytes(&nvidia)));

    var start: std.Io.Event = .unset;
    const writer = try std.Thread.spawn(.{}, Probe.changeMode, .{&start});
    defer writer.join();
    start.set(std.testing.io);
    for (0..128) |_| {
        for (Probe.blocks(), ideal, nvidia) |actual, a, b| {
            try std.testing.expect(std.mem.eql(u8, &actual, &a) or std.mem.eql(u8, &actual, &b));
        }
    }
}

test "a BC3 block stores its alpha half first" {
    // D3D, Khronos and rgbcx all put the BC4 alpha block at bytes 0..7 and the
    // BC1 colour block at 8..15; docs/contracts/formats.md states the same.
    var pixels: [16][4]u8 = undefined;
    for (&pixels, 0..) |*p, i| p.* = .{ @intCast(i * 16), @intCast(i * 8), @intCast(i * 4), @intCast(255 - i * 15) };

    init(.ideal);
    const block = encodeBc3(18, &pixels, 5, BC4_USE_ALL_MODES);

    var channel: [16]u8 = undefined;
    for (pixels, 0..) |p, i| channel[i] = p[3];
    const alpha_expected = encodeBc4Hq(&channel, 5, BC4_USE_ALL_MODES, null).block;
    try std.testing.expectEqualSlices(u8, &alpha_expected, block[0..8]);

    const colour_expected = encodeBc1(18, &pixels, false, false);
    try std.testing.expectEqualSlices(u8, &colour_expected, block[8..16]);
}

/// The eight values a BC4 block can decode to, read back through the decoder
/// so the check does not reimplement the palette.
fn bc4Palette(block: *const [8]u8, decode: type) [8]u8 {
    var palette: [8]u8 = undefined;
    for (0..8) |sel| {
        var probe = block.*;
        var bits: u64 = 0;
        for (0..16) |i| bits |= @as(u64, @intCast(sel)) << @intCast(i * 3);
        for (0..6) |i| probe[2 + i] = @truncate(bits >> @intCast(i * 8));
        var values: [16]u8 = undefined;
        decode.decodeBc4Values(&probe, &values);
        palette[sel] = values[0];
    }
    return palette;
}

fn absDiffU8(a: u8, b: u8) u8 {
    return if (a >= b) a - b else b - a;
}

/// One arbitrary 4×4 block through the encoders the tool runs on decoded
/// pixels. Level 5 is the first level that honours the three-colour flags.
/// A BC1 block encoded without those flags is four-colour, so every decoded
/// alpha is opaque. The basic BC4 encoder stores the channel's own min and
/// max and picks a selector no other palette entry beats.
fn expectRgbcxEncoded(pixels: *const [16][4]u8) !void {
    const decode = @import("decode.zig");
    init(.ideal);

    const four_colour = encodeBc1(5, pixels, false, false);
    try std.testing.expectEqualSlices(u8, &four_colour, &encodeBc1(5, pixels, false, false));
    var out: [16]decode.Rgba = undefined;
    try std.testing.expect(!decode.decodeBc1(&four_colour, &out, .ideal));
    for (out) |px| try std.testing.expectEqual(@as(u8, 255), px[3]);

    const punched = encodeBc1(5, pixels, true, true);
    try std.testing.expectEqualSlices(u8, &punched, &encodeBc1(5, pixels, true, true));
    _ = decode.decodeBc1(&punched, &out, .ideal);
    for (out) |px| {
        try std.testing.expect(px[3] == 0 or px[3] == 255);
        if (px[3] == 0) try std.testing.expectEqual([4]u8{ 0, 0, 0, 0 }, px);
    }

    var channel: [16]u8 = undefined;
    for ([_]usize{ 0, 1, 2, 3 }) |chan| {
        for (pixels, 0..) |px, i| channel[i] = px[chan];
        const block = encodeBc4Basic(&channel);
        var lo: u8 = 255;
        var hi: u8 = 0;
        for (channel) |v| {
            lo = @min(lo, v);
            hi = @max(hi, v);
        }
        try std.testing.expectEqual(hi, block[0]);
        try std.testing.expectEqual(lo, block[1]);
        if (lo == hi) try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0, 0 }, block[2..8]);
        var values: [16]u8 = undefined;
        decode.decodeBc4Values(&block, &values);
        const palette = bc4Palette(&block, decode);
        for (channel, values) |src, got| {
            if (lo == hi) try std.testing.expectEqual(src, got);
            const got_err = absDiffU8(src, got);
            for (palette) |candidate| try std.testing.expect(absDiffU8(src, candidate) >= got_err);
        }
    }

    const bc3 = encodeBc3Basic(5, pixels);
    var alpha: [16]u8 = undefined;
    for (pixels, 0..) |px, i| alpha[i] = px[3];
    try std.testing.expectEqualSlices(u8, &encodeBc4Basic(&alpha), bc3[0..8]);
    try std.testing.expectEqualSlices(u8, &four_colour, bc3[8..16]);

    const bc5 = encodeBc5Basic(pixels, 2, 3);
    for (pixels, 0..) |px, i| channel[i] = px[2];
    const blue = encodeBc4Basic(&channel);
    for (pixels, 0..) |px, i| channel[i] = px[3];
    const alpha_half = encodeBc4Basic(&channel);
    try std.testing.expectEqualSlices(u8, &blue, bc5[0..8]);
    try std.testing.expectEqualSlices(u8, &alpha_half, bc5[8..16]);
}

/// One fuzz input: 64 bytes, sixteen RGBA8 texels. A shorter input is a block
/// whose trailing texels are black.
fn fuzzRgbcxEncode(_: void, smith: *std.testing.Smith) !void {
    var raw: [64]u8 = @splat(0);
    if (smith.in) |in| {
        const n = @min(in.len, raw.len);
        @memcpy(raw[0..n], in[0..n]);
    } else {
        smith.bytes(&raw);
    }
    const pixels: *const [16][4]u8 = @ptrCast(&raw);
    try expectRgbcxEncoded(pixels);
}

fn repeatRgbcxTexel(texel: [4]u8) [64]u8 {
    var raw: [64]u8 = undefined;
    for (0..16) |i| @memcpy(raw[i * 4 ..][0..4], &texel);
    return raw;
}

test "fuzz: an arbitrary block encodes through BC1-BC5" {
    const solid = repeatRgbcxTexel(.{ 17, 34, 51, 255 });
    const solid_alpha = repeatRgbcxTexel(.{ 200, 10, 30, 40 });
    const white = repeatRgbcxTexel(.{ 255, 255, 255, 255 });
    const black = repeatRgbcxTexel(.{ 0, 0, 0, 0 });
    var gradient: [64]u8 = undefined;
    for (&gradient, 0..) |*b, i| b.* = @truncate(i *% 17);
    var near_black: [64]u8 = @splat(200);
    near_black[0] = 1;
    near_black[1] = 2;
    near_black[2] = 3;
    near_black[3] = 255;
    try std.testing.fuzz({}, fuzzRgbcxEncode, .{
        .corpus = &.{
            &solid,
            &solid_alpha,
            &white,
            &black,
            &gradient,
            &near_black,
            "\x11\x22\x33\xff",
        },
    });
}
