//! Block decoders for BC1-BC7.
//!
//! BC7 is ported from bc7decomp_ref.cpp, Copyright (c) 2020 Richard Geldreich,
//! Jr., MIT licence or public domain. See LICENSES/MIT.txt,
//! LICENSES/Unlicense.txt and NOTICE. That decoder is scalar and rejects a
//! block whose first byte has no mode bit. The SIMD decoder in bc7decomp.cpp
//! is a faster equivalent and is ported separately as `decode_fast.zig`.
//!
//! BC1, BC3, BC4 and BC5 are rgbcx's unpackers. BC1 and BC3 take the four
//! endpoint approximations rgbcx names.

const std = @import("std");
const tables = @import("bc7e/tables.zig");

pub const Rgba = [4]u8;

const Error = error{InvalidBlock};

fn readBits(block: *const [16]u8, bit_offset: *u32, count: u32) u32 {
    var bits: u32 = 0;
    var total: u32 = 0;
    while (total < count) {
        const byte_bit = bit_offset.* & 7;
        const to_read = @min(count - total, 8 - byte_bit);
        var byte_bits: u32 = block[bit_offset.* >> 3] >> @intCast(byte_bit);
        byte_bits &= (@as(u32, 1) << @intCast(to_read)) - 1;
        bits |= byte_bits << @intCast(total);
        total += to_read;
        bit_offset.* += to_read;
    }
    return bits;
}

fn dequantPbit(val_in: u32, pbit: u32, bits: u32) u32 {
    var val = (val_in << 1) | pbit;
    val <<= @intCast(8 - (bits + 1));
    val |= val >> @intCast(bits + 1);
    return val;
}

fn dequant(val_in: u32, bits: u32) u32 {
    var val = val_in << @intCast(8 - bits);
    val |= val >> @intCast(bits);
    return val;
}

fn interp(l: u32, h: u32, w: u32, bits: u32) u32 {
    const weights: []const u32 = switch (bits) {
        2 => &tables.weights2,
        3 => &tables.weights3,
        4 => &tables.weights4,
        else => unreachable,
    };
    return (l * (64 - weights[w]) + h * weights[w] + 32) >> 6;
}

fn decodeMode0And2(mode: u32, block: *const [16]u8, pixels: *[16]Rgba) Error!void {
    const endpoints = 6;
    const comps = 3;
    const weight_bits: u32 = if (mode == 0) 3 else 2;
    const endpoint_bits: u32 = if (mode == 0) 4 else 5;
    const pbits_count: u32 = if (mode == 0) 6 else 0;
    const weight_vals: u32 = @as(u32, 1) << @intCast(weight_bits);

    var ofs: u32 = 0;
    if (readBits(block, &ofs, mode + 1) != (@as(u32, 1) << @intCast(mode))) return error.InvalidBlock;

    const part = readBits(block, &ofs, if (mode == 0) 4 else 6);

    var ep: [endpoints][4]u8 = undefined;
    for (0..comps) |c| {
        for (0..endpoints) |e| {
            ep[e][c] = @intCast(readBits(block, &ofs, endpoint_bits));
        }
    }

    var pbits: [6]u32 = undefined;
    for (0..pbits_count) |p| pbits[p] = readBits(block, &ofs, 1);

    var weights: [16]u32 = undefined;
    for (0..16) |i| {
        const n: u32 = if (i == 0 or i == tables.anchor_third_subset_1[part] or i == tables.anchor_third_subset_2[part])
            weight_bits - 1
        else
            weight_bits;
        weights[i] = readBits(block, &ofs, n);
    }

    for (0..endpoints) |e| {
        for (0..4) |c| {
            ep[e][c] = if (c == 3) 255 else if (pbits_count != 0)
                @intCast(dequantPbit(ep[e][c], pbits[e], endpoint_bits))
            else
                @intCast(dequant(ep[e][c], endpoint_bits));
        }
    }

    var block_colors: [3][8]Rgba = undefined;
    for (0..3) |s| {
        for (0..weight_vals) |i| {
            for (0..3) |c| {
                block_colors[s][i][c] = @intCast(interp(ep[s * 2][c], ep[s * 2 + 1][c], @intCast(i), weight_bits));
            }
            block_colors[s][i][3] = 255;
        }
    }

    for (0..16) |i| {
        pixels[i] = block_colors[tables.partition3[part * 16 + i]][weights[i]];
    }
}

fn decodeMode1And3And7(mode: u32, block: *const [16]u8, pixels: *[16]Rgba) Error!void {
    const endpoints = 4;
    const comps: u32 = if (mode == 7) 4 else 3;
    const weight_bits: u32 = if (mode == 1) 3 else 2;
    const endpoint_bits: u32 = if (mode == 7) 5 else if (mode == 1) 6 else 7;
    const pbits_count: u32 = if (mode == 1) 2 else 4;
    const shared_pbits = mode == 1;
    const weight_vals: u32 = @as(u32, 1) << @intCast(weight_bits);

    var ofs: u32 = 0;
    if (readBits(block, &ofs, mode + 1) != (@as(u32, 1) << @intCast(mode))) return error.InvalidBlock;

    const part = readBits(block, &ofs, 6);

    var ep: [endpoints][4]u8 = undefined;
    for (0..comps) |c| {
        for (0..endpoints) |e| {
            ep[e][c] = @intCast(readBits(block, &ofs, endpoint_bits));
        }
    }

    var pbits: [4]u32 = undefined;
    for (0..pbits_count) |p| pbits[p] = readBits(block, &ofs, 1);

    var weights: [16]u32 = undefined;
    for (0..16) |i| {
        const n: u32 = if (i == 0 or i == tables.anchor_second_subset[part]) weight_bits - 1 else weight_bits;
        weights[i] = readBits(block, &ofs, n);
    }

    for (0..endpoints) |e| {
        for (0..4) |c| {
            if (comps == 3 and c == 3) {
                ep[e][c] = 255;
            } else {
                const pbit_index: usize = if (shared_pbits) e >> 1 else e;
                ep[e][c] = @intCast(dequantPbit(ep[e][c], pbits[pbit_index], endpoint_bits));
            }
        }
    }

    var block_colors: [2][8]Rgba = undefined;
    for (0..2) |s| {
        for (0..weight_vals) |i| {
            for (0..comps) |c| {
                block_colors[s][i][c] = @intCast(interp(ep[s * 2][c], ep[s * 2 + 1][c], @intCast(i), weight_bits));
            }
            if (comps == 3) block_colors[s][i][3] = 255;
        }
    }

    for (0..16) |i| {
        pixels[i] = block_colors[tables.partition2[part * 16 + i]][weights[i]];
    }
}

fn decodeMode4And5(mode: u32, block: *const [16]u8, pixels: *[16]Rgba) Error!void {
    const endpoint_bits: u32 = if (mode == 4) 5 else 7;
    const a_endpoint_bits: u32 = if (mode == 4) 6 else 8;
    const colour_weight_bits: u32 = 2;
    const a_weight_bits: u32 = if (mode == 4) 3 else 2;

    var ofs: u32 = 0;
    if (readBits(block, &ofs, mode + 1) != (@as(u32, 1) << @intCast(mode))) return error.InvalidBlock;

    const comp_rot = readBits(block, &ofs, 2);
    const index_mode = if (mode == 4) readBits(block, &ofs, 1) else 0;

    var ep: [2][4]u8 = undefined;
    for (0..4) |c| {
        for (0..2) |e| {
            ep[e][c] = @intCast(readBits(block, &ofs, if (c == 3) a_endpoint_bits else endpoint_bits));
        }
    }

    const weight_bits = [2]u32{
        if (index_mode != 0) a_weight_bits else colour_weight_bits,
        if (index_mode != 0) colour_weight_bits else a_weight_bits,
    };

    var weights: [16]u32 = undefined;
    var a_weights: [16]u32 = undefined;

    for (0..16) |i| {
        const n = weight_bits[index_mode] - @as(u32, @intFromBool(i == 0));
        (if (index_mode != 0) &a_weights else &weights)[i] = readBits(block, &ofs, n);
    }
    for (0..16) |i| {
        const n = weight_bits[1 - index_mode] - @as(u32, @intFromBool(i == 0));
        (if (index_mode != 0) &weights else &a_weights)[i] = readBits(block, &ofs, n);
    }

    for (0..2) |e| {
        for (0..4) |c| {
            ep[e][c] = @intCast(dequant(ep[e][c], if (c == 3) a_endpoint_bits else endpoint_bits));
        }
    }

    var block_colors: [8]Rgba = undefined;
    for (0..(@as(usize, 1) << @intCast(weight_bits[0]))) |i| {
        for (0..3) |c| {
            block_colors[i][c] = @intCast(interp(ep[0][c], ep[1][c], @intCast(i), weight_bits[0]));
        }
    }
    for (0..(@as(usize, 1) << @intCast(weight_bits[1]))) |i| {
        block_colors[i][3] = @intCast(interp(ep[0][3], ep[1][3], @intCast(i), weight_bits[1]));
    }

    for (0..16) |i| {
        pixels[i] = block_colors[weights[i]];
        pixels[i][3] = block_colors[a_weights[i]][3];
        if (comp_rot >= 1) std.mem.swap(u8, &pixels[i][3], &pixels[i][comp_rot - 1]);
    }
}

fn decodeMode6(block: *const [16]u8, pixels: *[16]Rgba) Error!void {
    const lo = std.mem.readInt(u64, block[0..8], .little);
    const hi = std.mem.readInt(u64, block[8..16], .little);

    if ((lo & 0x7F) != 0x40) return error.InvalidBlock;

    const r0: u32 = @intCast((((lo >> 7) & 0x7F) << 1) | ((lo >> 63) & 1));
    const r1: u32 = @intCast((((lo >> 14) & 0x7F) << 1) | (hi & 1));
    const g0: u32 = @intCast((((lo >> 21) & 0x7F) << 1) | ((lo >> 63) & 1));
    const g1: u32 = @intCast((((lo >> 28) & 0x7F) << 1) | (hi & 1));
    const b0: u32 = @intCast((((lo >> 35) & 0x7F) << 1) | ((lo >> 63) & 1));
    const b1: u32 = @intCast((((lo >> 42) & 0x7F) << 1) | (hi & 1));
    const a0: u32 = @intCast((((lo >> 49) & 0x7F) << 1) | ((lo >> 63) & 1));
    const a1: u32 = @intCast((((lo >> 56) & 0x7F) << 1) | (hi & 1));

    var vals: [16]Rgba = undefined;
    for (0..16) |i| {
        const w = tables.weights4[i];
        const iw = 64 - w;
        vals[i] = .{
            @intCast((r0 * iw + r1 * w + 32) >> 6),
            @intCast((g0 * iw + g1 * w + 32) >> 6),
            @intCast((b0 * iw + b1 * w + 32) >> 6),
            @intCast((a0 * iw + a1 * w + 32) >> 6),
        };
    }

    for (0..16) |i| {
        const sel: u32 = if (i == 0)
            @intCast((hi >> 1) & 0x7)
        else
            @intCast((hi >> @intCast(4 * i)) & 0xF);
        pixels[i] = vals[sel];
    }
}

/// Decode one BC7 block. Returns `error.InvalidBlock` when no mode bit is set,
/// which is the only invalid block the reference decoder rejects.
pub fn decodeBlock(block: *const [16]u8, pixels: *[16]Rgba) Error!void {
    const first = block[0];
    var mode: u32 = 0;
    while (mode <= 7) : (mode += 1) {
        if ((first & (@as(u8, 1) << @intCast(mode))) != 0) {
            return switch (mode) {
                0, 2 => decodeMode0And2(mode, block, pixels),
                1, 3, 7 => decodeMode1And3And7(mode, block, pixels),
                4, 5 => decodeMode4And5(mode, block, pixels),
                6 => decodeMode6(block, pixels),
                else => unreachable,
            };
        }
    }
    return error.InvalidBlock;
}

/// The three published BC1 decode approximations, plus the round-to-four
/// variant rgbcx uses internally.
pub const Bc1Variant = enum {
    /// Exact 1/3 and 2/3 with truncating integer division.
    ideal,
    /// The same, with +1 before the division.
    ideal_round4,
    /// NVIDIA: raw 5-bit endpoints for red and blue, scaled 8-bit for green.
    nvidia,
    /// The AMD approximation, using the scaled 8-bit endpoints.
    amd,
};

fn scale5(v: u32) u32 {
    return (v << 3) | (v >> 2);
}

fn scale6(v: u32) u32 {
    return (v << 2) | (v >> 4);
}

fn interp5Nv(v0: u32, v1: u32) u32 {
    return ((2 * v0 + v1) * 22) / 8;
}

fn interp6Nv(c0: u32, c1: u32) u32 {
    const c0i: i32 = @intCast(c0);
    const c1i: i32 = @intCast(c1);
    const gdiff = c1i - c0i;
    return @intCast(@divTrunc(256 * c0i + @divTrunc(gdiff, 4) + 128 + gdiff * 80, 256));
}

fn interpHalf5Nv(v0: u32, v1: u32) u32 {
    return ((v0 + v1) * 33) / 8;
}

fn interpHalf6Nv(c0: u32, c1: u32) u32 {
    const c0i: i32 = @intCast(c0);
    const c1i: i32 = @intCast(c1);
    const gdiff = c1i - c0i;
    return @intCast(@divTrunc(256 * c0i + @divTrunc(gdiff, 4) + 128 + gdiff * 128, 256));
}

fn interp5_6Amd(c0: u32, c1: u32) u32 {
    return (c0 * 43 + c1 * 21 + 32) >> 6;
}

fn interpHalf5_6Amd(c0: u32, c1: u32) u32 {
    return (c0 + c1 + 1) >> 1;
}

/// A BC1 block's four palette colours, and whether the block is punch-through:
/// upstream's `unpack_bc1_block_colors`, which hands a caller the colours
/// without expanding them to texels.
pub const Bc1Colors = struct {
    colors: [4]Rgba,
    punchthrough: bool,
};

/// Decode one BC1 block's palette without its selectors.
pub fn decodeBc1Colors(block: *const [8]u8, variant: Bc1Variant) Bc1Colors {
    const low = std.mem.readInt(u16, block[0..2], .little);
    const high = std.mem.readInt(u16, block[2..4], .little);

    const cr0: u32 = (low >> 11) & 31;
    const cg0: u32 = (low >> 5) & 63;
    const cb0: u32 = low & 31;
    const cr1: u32 = (high >> 11) & 31;
    const cg1: u32 = (high >> 5) & 63;
    const cb1: u32 = high & 31;

    const r0 = scale5(cr0);
    const g0 = scale6(cg0);
    const b0 = scale5(cb0);
    const r1 = scale5(cr1);
    const g1 = scale6(cg1);
    const b1 = scale5(cb1);

    var palette: [4]Rgba = undefined;
    var punchthrough = false;

    if (low > high) {
        palette[0] = .{ @intCast(r0), @intCast(g0), @intCast(b0), 255 };
        palette[1] = .{ @intCast(r1), @intCast(g1), @intCast(b1), 255 };
        switch (variant) {
            .ideal => {
                palette[2] = .{ @intCast((r0 * 2 + r1) / 3), @intCast((g0 * 2 + g1) / 3), @intCast((b0 * 2 + b1) / 3), 255 };
                palette[3] = .{ @intCast((r1 * 2 + r0) / 3), @intCast((g1 * 2 + g0) / 3), @intCast((b1 * 2 + b0) / 3), 255 };
            },
            .ideal_round4 => {
                palette[2] = .{ @intCast((r0 * 2 + r1 + 1) / 3), @intCast((g0 * 2 + g1 + 1) / 3), @intCast((b0 * 2 + b1 + 1) / 3), 255 };
                palette[3] = .{ @intCast((r1 * 2 + r0 + 1) / 3), @intCast((g1 * 2 + g0 + 1) / 3), @intCast((b1 * 2 + b0 + 1) / 3), 255 };
            },
            .nvidia => {
                palette[2] = .{ @intCast(interp5Nv(cr0, cr1)), @intCast(interp6Nv(g0, g1)), @intCast(interp5Nv(cb0, cb1)), 255 };
                palette[3] = .{ @intCast(interp5Nv(cr1, cr0)), @intCast(interp6Nv(g1, g0)), @intCast(interp5Nv(cb1, cb0)), 255 };
            },
            .amd => {
                palette[2] = .{ @intCast(interp5_6Amd(r0, r1)), @intCast(interp5_6Amd(g0, g1)), @intCast(interp5_6Amd(b0, b1)), 255 };
                palette[3] = .{ @intCast(interp5_6Amd(r1, r0)), @intCast(interp5_6Amd(g1, g0)), @intCast(interp5_6Amd(b1, b0)), 255 };
            },
        }
    } else {
        palette[0] = .{ @intCast(r0), @intCast(g0), @intCast(b0), 255 };
        palette[1] = .{ @intCast(r1), @intCast(g1), @intCast(b1), 255 };
        switch (variant) {
            .ideal, .ideal_round4 => {
                palette[2] = .{ @intCast((r0 + r1) / 2), @intCast((g0 + g1) / 2), @intCast((b0 + b1) / 2), 255 };
            },
            .nvidia => {
                palette[2] = .{ @intCast(interpHalf5Nv(cr0, cr1)), @intCast(interpHalf6Nv(g0, g1)), @intCast(interpHalf5Nv(cb0, cb1)), 255 };
            },
            .amd => {
                palette[2] = .{ @intCast(interpHalf5_6Amd(r0, r1)), @intCast(interpHalf5_6Amd(g0, g1)), @intCast(interpHalf5_6Amd(b0, b1)), 255 };
            },
        }
        palette[3] = .{ 0, 0, 0, 0 };
        punchthrough = true;
    }

    return .{ .colors = palette, .punchthrough = punchthrough };
}

/// Decode one BC1 block (8 bytes) into 16 RGBA8 texels. Returns true when the
/// block uses the three-colour punch-through mode (selector 3 is transparent
/// black).
pub fn decodeBc1(block: *const [8]u8, pixels: *[16]Rgba, variant: Bc1Variant) bool {
    return decodeBc1Into(block, pixels, variant, true);
}

/// Decode a BC1 block and leave the alpha channel alone when `set_alpha` is
/// false: upstream's `unpack_bc1(pBlock, pPixels, set_alpha, mode)`, where a
/// caller compositing into an existing buffer keeps its alpha.
pub fn decodeBc1Into(block: *const [8]u8, pixels: *[16]Rgba, variant: Bc1Variant, set_alpha: bool) bool {
    const palette = decodeBc1Colors(block, variant);
    for (0..4) |y| {
        const row = block[4 + y];
        for (0..4) |x| {
            const sel = (row >> @intCast(x * 2)) & 3;
            const color = palette.colors[sel];
            if (set_alpha) {
                pixels[y * 4 + x] = color;
            } else {
                pixels[y * 4 + x][0] = color[0];
                pixels[y * 4 + x][1] = color[1];
                pixels[y * 4 + x][2] = color[2];
            }
        }
    }
    return palette.punchthrough;
}

fn bc4BlockValues(block: *const [8]u8, values: *[8]u8) void {
    const l: u32 = block[0];
    const h: u32 = block[1];

    if (l > h) {
        values[0] = @intCast(l);
        values[1] = @intCast(h);
        inline for (1..7) |i| {
            values[i + 1] = @intCast((l * (7 - i) + h * i) / 7);
        }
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

fn bc4SelectorBits(block: *const [8]u8) u64 {
    var bits: u64 = 0;
    for (0..6) |i| {
        bits |= @as(u64, block[2 + i]) << @intCast(i * 8);
    }
    return bits;
}

fn bc4Selectors(block: *const [8]u8, out: *[16]u8) void {
    const bits = bc4SelectorBits(block);
    for (0..16) |i| {
        out[i] = @intCast((bits >> @intCast(i * 3)) & 7);
    }
}

/// Decode one BC4 block (8 bytes) into 16 single-channel values.
pub fn decodeBc4Values(block: *const [8]u8, values: *[16]u8) void {
    var palette: [8]u8 = undefined;
    bc4BlockValues(block, &palette);
    var selectors: [16]u8 = undefined;
    bc4Selectors(block, &selectors);
    for (0..16) |i| values[i] = palette[selectors[i]];
}

/// Decode one BC4 block into RGBA8: red carries the value, green and blue are
/// zero, alpha is opaque.
pub fn decodeBc4(block: *const [8]u8, pixels: *[16]Rgba) void {
    pixels.* = @splat(.{ 0, 0, 0, 255 });
    decodeBc4Into(block, pixels);
}

/// Decode a BC4 block into the red channel only, leaving green, blue and alpha
/// as the caller's buffer held them: upstream's `unpack_bc4(pBlock, pPixels,
/// stride)` writes one channel and nothing else. `decodeBc4` is the
/// convenience that also fills the convention's zeros and an opaque alpha.
pub fn decodeBc4Into(block: *const [8]u8, pixels: *[16]Rgba) void {
    var values: [16]u8 = undefined;
    decodeBc4Values(block, &values);
    for (0..16) |i| pixels[i][0] = values[i];
}

/// Decode one BC3 block: BC4 alpha from bytes 0..7, then the BC1 colour half.
/// Returns the colour half's punch-through flag, as rgbcx's `unpack_bc3` does —
/// true when `colour0 <= colour1`, which a BC3 encoder should not emit but a
/// block from elsewhere can hold.
pub fn decodeBc3(block: *const [16]u8, pixels: *[16]Rgba, variant: Bc1Variant) bool {
    const punchthrough = decodeBc1(block[8..16], pixels, variant);
    var values: [16]u8 = undefined;
    decodeBc4Values(block[0..8], &values);
    for (0..16) |i| pixels[i][3] = values[i];
    return punchthrough;
}

/// Decode one BC5 block (16 bytes): two BC4 channels, red then green.
pub fn decodeBc5(block: *const [16]u8, pixels: *[16]Rgba) void {
    pixels.* = @splat(.{ 0, 0, 0, 255 });
    decodeBc5Channels(block, pixels, 0, 1);
}

/// Decode a BC5 block into two chosen channels, upstream's
/// `unpack_bc5(pBlock, pPixels, chan0, chan1, stride)`: only those two channels
/// are written, and the others keep whatever the caller's buffer held. A BC5
/// texture encoded from blue and alpha needs this to land its channels where
/// they came from; `decodeBc5` is the common red-and-green case with zeros and
/// an opaque alpha.
pub fn decodeBc5Channels(block: *const [16]u8, pixels: *[16]Rgba, chan0: usize, chan1: usize) void {
    std.debug.assert(chan0 < 4 and chan1 < 4);
    var first: [16]u8 = undefined;
    var second: [16]u8 = undefined;
    decodeBc4Values(block[0..8], &first);
    decodeBc4Values(block[8..16], &second);
    for (0..16) |i| {
        pixels[i][chan0] = first[i];
        pixels[i][chan1] = second[i];
    }
}

/// The layout errors the stride-taking decoders report: a stride that leaves
/// no room for sixteen samples in the buffer. `rgbcx.zig` declares the same
/// set for its encoders.
pub const StridedError = error{ StrideTooSmall, BufferTooShort };

/// Whether sixteen samples, one every `stride` bytes starting at `channel`,
/// fit in `bytes`. The arithmetic is checked, so a huge stride is a refusal
/// rather than an overflow.
fn stridedFits(bytes: []const u8, stride: usize, channel: usize) StridedError!void {
    if (stride == 0) return error.StrideTooSmall;
    const last = std.math.mul(usize, 15, stride) catch return error.BufferTooShort;
    const end = std.math.add(usize, last, channel + 1) catch return error.BufferTooShort;
    if (bytes.len < end) return error.BufferTooShort;
}

/// Decode one BC4 block into a caller's buffer one value every `stride` bytes:
/// upstream's `unpack_bc4(pBlockBits, pPixels, stride)`. Only those sixteen
/// bytes are written, so an interleaved buffer keeps its other channels.
pub fn decodeBc4Strided(block: *const [8]u8, pixels: []u8, stride: usize) StridedError!void {
    try stridedFits(pixels, stride, 0);
    var values: [16]u8 = undefined;
    decodeBc4Values(block, &values);
    for (0..16) |i| pixels[i * stride] = values[i];
}

/// Decode one BC5 block into two chosen channels of a caller's buffer, one
/// pixel every `stride` bytes: upstream's
/// `unpack_bc5(pBlockBits, pPixels, chan0, chan1, stride)`. The channels are
/// byte offsets inside a pixel, so any value below `stride` is valid; only
/// those two bytes per pixel are written.
pub fn decodeBc5Strided(
    block: *const [16]u8,
    pixels: []u8,
    chan0: usize,
    chan1: usize,
    stride: usize,
) StridedError!void {
    if (chan0 >= stride or chan1 >= stride) return error.StrideTooSmall;
    try stridedFits(pixels, stride, @max(chan0, chan1));
    var first: [16]u8 = undefined;
    var second: [16]u8 = undefined;
    decodeBc4Values(block[0..8], &first);
    decodeBc4Values(block[8..16], &second);
    for (0..16) |i| {
        const base = i * stride;
        pixels[base + chan0] = first[i];
        pixels[base + chan1] = second[i];
    }
}

test "the strided decoders write only their channels" {
    // Distinctive endpoints and selectors, so a misplaced byte shows up.
    const bc4 = [_]u8{ 200, 50, 0x88, 0x41, 0x22, 0x10, 0x08, 0x04 };
    const bc5 = bc4 ++ [_]u8{ 30, 220, 0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC };

    var values: [16]u8 = undefined;
    decodeBc4Values(&bc4, &values);

    for ([_]usize{ 1, 2, 3, 4, 8 }) |stride| {
        var buffer: [15 * 8 + 4]u8 = @splat(0xA5);
        const len = 15 * stride + 1;
        try decodeBc4Strided(&bc4, buffer[0..len], stride);
        // Only the sixteen channel bytes change. Checking buffer[1] alone
        // misses a write at offset 2 of a wider pixel, and a write into a
        // later pixel's padding.
        for (0..len) |b| {
            if (b % stride == 0) {
                try std.testing.expectEqual(values[b / stride], buffer[b]);
            } else {
                try std.testing.expectEqual(@as(u8, 0xA5), buffer[b]);
            }
        }
    }

    var rgba: [16]Rgba = undefined;
    decodeBc5Channels(&bc5, &rgba, 2, 3);
    for ([_]usize{ 4, 16 }) |stride| {
        var buffer: [16 * 16]u8 = @splat(0x5A);
        try decodeBc5Strided(&bc5, &buffer, 2, 3, stride);
        for (0..16) |i| {
            const base = i * stride;
            try std.testing.expectEqual(rgba[i][2], buffer[base + 2]);
            try std.testing.expectEqual(rgba[i][3], buffer[base + 3]);
            // Every byte that is not one of the two channels keeps its value,
            // including the bytes past the first four when the stride is wider.
            for (0..stride) |off| {
                if (off == 2 or off == 3) continue;
                try std.testing.expectEqual(@as(u8, 0x5A), buffer[base + off]);
            }
        }
    }

    // A stride too small for the channels, or too small for the block, is
    // refused instead of overlapping writes.
    var buffer: [16 * 4]u8 = @splat(0);
    try std.testing.expectError(error.StrideTooSmall, decodeBc5Strided(&bc5, &buffer, 0, 4, 4));
    try std.testing.expectError(error.StrideTooSmall, decodeBc4Strided(&bc4, &buffer, 0));
    try std.testing.expectError(error.BufferTooShort, decodeBc4Strided(&bc4, buffer[0..60], 4));
    try std.testing.expectError(error.BufferTooShort, decodeBc4Strided(&bc4, &buffer, 1 << 40));

    // The channels are byte offsets inside a pixel, not RGBA slots: a
    // sixteen-byte stride can carry the pair at 6 and 13, as upstream can.
    var wide: [16 * 16]u8 = @splat(0xA5);
    try decodeBc5Strided(&bc5, &wide, 6, 13, 16);
    for (0..16) |i| {
        try std.testing.expectEqual(rgba[i][2], wide[i * 16 + 6]);
        try std.testing.expectEqual(rgba[i][3], wide[i * 16 + 13]);
        // A decode that also fills the RGBA slots would leave 6 and 13 correct.
        for (0..16) |off| {
            if (off == 6 or off == 13) continue;
            try std.testing.expectEqual(@as(u8, 0xA5), wide[i * 16 + off]);
        }
    }
}

test "an all-zero block is rejected" {
    const block: [16]u8 = @splat(0);
    const stale: [16]Rgba = @splat(.{ 9, 9, 9, 9 });
    var pixels = stale;
    try std.testing.expectError(error.InvalidBlock, decodeBlock(&block, &pixels));
    try std.testing.expectEqual(stale, pixels);
}

test "a solid mode 5 block decodes to its colour" {
    const block = [_]u8{ 0x20, 0x00, 0x0d, 0x80, 0x06, 0x68, 0xfe, 0xff, 0xaf, 0xaa, 0xaa, 0xaa, 0x00, 0x00, 0x00, 0x00 };
    var pixels: [16]Rgba = undefined;
    try decodeBlock(&block, &pixels);
    for (pixels) |p| try std.testing.expectEqual(Rgba{ 17, 34, 51, 255 }, p);
}

test "every block of the encoder fixtures decodes, at the recorded quality" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    const w = 128;
    const h = 64;
    const blocks_x = w / 4;
    const blocks_y = h / 4;

    const cases = [_]struct { blocks: []const u8, min_psnr: f64 }{
        .{ .blocks = @embedFile("bc7e/fixtures/mixed_128x64_p0_linear.bc7"), .min_psnr = 50.9 },
        .{ .blocks = @embedFile("bc7e/fixtures/mixed_128x64_p6_linear.bc7"), .min_psnr = 58.0 },
        .{ .blocks = @embedFile("bc7e/fixtures/mixed_128x64_p6_perceptual.bc7"), .min_psnr = 50.0 },
    };

    for (cases) |case| {
        var se: u64 = 0;
        var count: u64 = 0;
        for (0..blocks_y) |by| {
            for (0..blocks_x) |bx| {
                const block = case.blocks[(by * blocks_x + bx) * 16 ..][0..16];
                var pixels: [16]Rgba = undefined;
                try decodeBlock(block, &pixels);
                for (0..4) |y| {
                    for (0..4) |x| {
                        const src = raw[((by * 4 + y) * w + bx * 4 + x) * 4 ..][0..4];
                        const dec = pixels[y * 4 + x];
                        for (0..3) |c| {
                            const d = @abs(@as(i32, src[c]) - @as(i32, dec[c]));
                            se += @intCast(d * d);
                            count += 1;
                        }
                    }
                }
            }
        }
        const mse = @as(f64, @floatFromInt(se)) / @as(f64, @floatFromInt(count));
        const psnr = 10.0 * std.math.log10((255.0 * 255.0) / mse);
        try std.testing.expect(psnr >= case.min_psnr);
    }
}

test "the BC1 palette call agrees with the texel decode, and BC3 reports its flag" {
    // `decodeBc1Colors` is upstream's `unpack_bc1_block_colors`: the same four
    // colours the texel decode indexes, with the punch-through flag.
    const blocks = @embedFile("decode/fixtures/bc1_blocks.bin");
    const count = blocks.len / 8;
    var saw_punchthrough = false;
    var saw_four_colour = false;
    for (0..count) |i| {
        const block = blocks[i * 8 ..][0..8];
        for ([_]Bc1Variant{ .ideal, .ideal_round4, .nvidia, .amd }) |variant| {
            const palette = decodeBc1Colors(block, variant);
            var pixels: [16]Rgba = undefined;
            const flag = decodeBc1(block, &pixels, variant);
            try std.testing.expectEqual(flag, palette.punchthrough);
            for (0..4) |y| {
                for (0..4) |x| {
                    const sel = (block[4 + y] >> @intCast(x * 2)) & 3;
                    try std.testing.expectEqualSlices(u8, &palette.colors[sel], &pixels[y * 4 + x]);
                }
            }
            if (flag) saw_punchthrough = true else saw_four_colour = true;
        }
    }
    try std.testing.expect(saw_punchthrough and saw_four_colour);

    // BC3's flag is the colour half's: a block whose colour0 <= colour1 reports
    // true, one with the usual order reports false.
    var bc3: [16]u8 = @splat(0);
    // Alpha half: a0 > a1 is irrelevant to the flag; give it a valid order.
    bc3[0] = 200;
    bc3[1] = 10;
    // Colour half: c0 = 0x0000, c1 = 0xFFFF means c0 <= c1.
    std.mem.writeInt(u16, bc3[8..10], 0x0000, .little);
    std.mem.writeInt(u16, bc3[10..12], 0xFFFF, .little);
    var pixels: [16]Rgba = undefined;
    try std.testing.expect(decodeBc3(&bc3, &pixels, .ideal));

    std.mem.writeInt(u16, bc3[8..10], 0xFFFF, .little);
    std.mem.writeInt(u16, bc3[10..12], 0x0000, .little);
    try std.testing.expect(!decodeBc3(&bc3, &pixels, .ideal));
}

test "BC1 matches the upstream decoder in every approximation" {
    const blocks = @embedFile("decode/fixtures/bc1_blocks.bin");
    const cases = [_]struct { variant: Bc1Variant, expected: []const u8 }{
        .{ .variant = .ideal, .expected = @embedFile("decode/fixtures/bc1_ideal_decoded.bin") },
        .{ .variant = .ideal_round4, .expected = @embedFile("decode/fixtures/bc1_ideal_round4_decoded.bin") },
        .{ .variant = .nvidia, .expected = @embedFile("decode/fixtures/bc1_nvidia_decoded.bin") },
        .{ .variant = .amd, .expected = @embedFile("decode/fixtures/bc1_amd_decoded.bin") },
    };

    for (cases) |case| {
        const count = blocks.len / 8;
        try std.testing.expectEqual(count * 16 * 4, case.expected.len);
        for (0..count) |i| {
            var pixels: [16]Rgba = undefined;
            _ = decodeBc1(blocks[i * 8 ..][0..8], &pixels, case.variant);
            try std.testing.expectEqualSlices(u8, case.expected[i * 64 ..][0..64], std.mem.sliceAsBytes(&pixels));
        }
    }
}

test "BC3 matches the upstream decoder in every approximation" {
    const blocks = @embedFile("decode/fixtures/bc3_blocks.bin");
    const cases = [_]struct { variant: Bc1Variant, expected: []const u8 }{
        .{ .variant = .ideal, .expected = @embedFile("decode/fixtures/bc3_ideal_decoded.bin") },
        .{ .variant = .ideal_round4, .expected = @embedFile("decode/fixtures/bc3_ideal_round4_decoded.bin") },
        .{ .variant = .nvidia, .expected = @embedFile("decode/fixtures/bc3_nvidia_decoded.bin") },
        .{ .variant = .amd, .expected = @embedFile("decode/fixtures/bc3_amd_decoded.bin") },
    };

    for (cases) |case| {
        const count = blocks.len / 16;
        try std.testing.expectEqual(count * 16 * 4, case.expected.len);
        for (0..count) |i| {
            var pixels: [16]Rgba = undefined;
            _ = decodeBc3(blocks[i * 16 ..][0..16], &pixels, case.variant);
            try std.testing.expectEqualSlices(u8, case.expected[i * 64 ..][0..64], std.mem.sliceAsBytes(&pixels));
        }
    }
}

test "the BC1 and BC4 entry points leave channels a caller did not name" {
    const bc1_blocks = @embedFile("decode/fixtures/bc1_blocks.bin");
    for (0..bc1_blocks.len / 8) |i| {
        const block = bc1_blocks[i * 8 ..][0..8];
        var keep: [16]Rgba = @splat(.{ 1, 2, 3, 4 });
        const flag = decodeBc1Into(block, &keep, .ideal, false);
        var full: [16]Rgba = undefined;
        try std.testing.expectEqual(flag, decodeBc1(block, &full, .ideal));
        for (full, keep) |a, b| {
            try std.testing.expectEqual(a[0], b[0]);
            try std.testing.expectEqual(a[1], b[1]);
            try std.testing.expectEqual(a[2], b[2]);
            // The caller's alpha survived, whatever the block's selector 3 means.
            try std.testing.expectEqual(@as(u8, 4), b[3]);
        }
    }

    const bc4_blocks = @embedFile("decode/fixtures/bc4_blocks.bin");
    for (0..bc4_blocks.len / 8) |i| {
        const block = bc4_blocks[i * 8 ..][0..8];
        var red_only: [16]Rgba = @splat(.{ 5, 6, 7, 8 });
        decodeBc4Into(block, &red_only);
        var full: [16]Rgba = undefined;
        decodeBc4(block, &full);
        for (full, red_only) |a, b| {
            try std.testing.expectEqual(a[0], b[0]);
            try std.testing.expectEqual(@as(u8, 6), b[1]);
            try std.testing.expectEqual(@as(u8, 7), b[2]);
            try std.testing.expectEqual(@as(u8, 8), b[3]);
        }
    }
}

test "BC5 decodes into the two channels a caller names" {
    const blocks = @embedFile("decode/fixtures/bc5_blocks.bin");
    const count = blocks.len / 16;
    for (0..count) |i| {
        const block = blocks[i * 16 ..][0..16];

        // Red and green against the plain decode, from an untouched buffer.
        var plain: [16]Rgba = undefined;
        decodeBc5(block, &plain);
        var with_channels: [16]Rgba = @splat(.{ 7, 7, 7, 7 });
        decodeBc5Channels(block, &with_channels, 0, 1);
        for (plain, with_channels) |a, b| {
            try std.testing.expectEqual(a[0], b[0]);
            try std.testing.expectEqual(a[1], b[1]);
        }

        // Blue and alpha land where they were asked to, and the channels the
        // caller did not name keep their old values, as upstream's unpack_bc5
        // leaves them.
        var shifted: [16]Rgba = @splat(.{ 9, 9, 9, 9 });
        decodeBc5Channels(block, &shifted, 2, 3);
        for (plain, shifted) |a, b| {
            try std.testing.expectEqual(a[0], b[2]);
            try std.testing.expectEqual(a[1], b[3]);
            try std.testing.expectEqual(@as(u8, 9), b[0]);
            try std.testing.expectEqual(@as(u8, 9), b[1]);
        }
    }
}

test "BC4 and BC5 match the upstream decoder" {
    {
        const blocks = @embedFile("decode/fixtures/bc4_blocks.bin");
        const expected = @embedFile("decode/fixtures/bc4_decoded.bin");
        const count = blocks.len / 8;
        for (0..count) |i| {
            var pixels: [16]Rgba = undefined;
            decodeBc4(blocks[i * 8 ..][0..8], &pixels);
            try std.testing.expectEqualSlices(u8, expected[i * 64 ..][0..64], std.mem.sliceAsBytes(&pixels));
        }
    }
    {
        const blocks = @embedFile("decode/fixtures/bc5_blocks.bin");
        const expected = @embedFile("decode/fixtures/bc5_decoded.bin");
        const count = blocks.len / 16;
        for (0..count) |i| {
            var pixels: [16]Rgba = undefined;
            decodeBc5(blocks[i * 16 ..][0..16], &pixels);
            try std.testing.expectEqualSlices(u8, expected[i * 64 ..][0..64], std.mem.sliceAsBytes(&pixels));
        }
    }
}

test "arbitrary bytes decode or are rejected, never trap" {
    // A deterministic sweep over inputs no encoder would emit: every decoder
    // reads only its own 8 or 16 bytes, so the only permitted outcomes are 16
    // texels or, for BC7, the one invalid prefix.
    //
    // The two BC7 decoders are compared texel for texel rather than only
    // called: they are separate ports, so agreement on arbitrary blocks —
    // endpoint orders, partition combinations and selector patterns the
    // encoders never emit — is the claim, and a divergence is a defect in one
    // of them. The mode bits of a random block are uniform over the eight
    // modes, and the sweep asserts every mode was reached.
    var state: u64 = 0x9e3779b97f4a7c15;
    const fast = @import("decode_fast.zig");
    var modes_seen: [8]bool = @splat(false);

    for (0..4096) |_| {
        var block: [16]u8 = undefined;
        for (&block) |*byte| {
            state = state *% 6364136223846793005 +% 1442695040888963407;
            byte.* = @truncate(state >> 33);
        }
        var pixels: [16]Rgba = undefined;

        for ([_]Bc1Variant{ .ideal, .ideal_round4, .nvidia, .amd }) |variant| {
            _ = decodeBc1(block[0..8], &pixels, variant);
            _ = decodeBc3(block[0..16], &pixels, variant);
        }
        decodeBc4(block[0..8], &pixels);
        decodeBc5(block[0..16], &pixels);

        if (block[0] == 0) {
            try std.testing.expectError(error.InvalidBlock, decodeBlock(block[0..16], &pixels));
            try std.testing.expectError(error.InvalidBlock, fast.decodeBlockFast(block[0..16], &pixels));
        } else {
            var ref_pixels: [16]Rgba = undefined;
            var fast_pixels: [16]Rgba = undefined;
            try decodeBlock(block[0..16], &ref_pixels);
            try fast.decodeBlockFast(block[0..16], &fast_pixels);
            try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&ref_pixels), std.mem.sliceAsBytes(&fast_pixels));
            modes_seen[@ctz(block[0])] = true;
        }
    }

    for (modes_seen, 0..) |seen, mode| {
        if (!seen) std.debug.print("the sweep never reached mode {d}\n", .{mode});
        try std.testing.expect(seen);
    }
}

/// The scalar reference decoder and the bc7decomp.cpp port must produce the
/// same texels, or the same rejection. They are separate reads of the same
/// 128 bits; a disagreement is a defect in one of them, and a read past the
/// block is a trap.
fn expectBc7DecodersAgree(block: *const [16]u8) !void {
    const fast = @import("decode_fast.zig");
    var ref_pixels: [16]Rgba = undefined;
    var fast_pixels: [16]Rgba = undefined;
    if (decodeBlock(block, &ref_pixels)) |_| {
        try fast.decodeBlockFast(block, &fast_pixels);
        try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&ref_pixels), std.mem.sliceAsBytes(&fast_pixels));
    } else |err| {
        try std.testing.expectError(err, fast.decodeBlockFast(block, &fast_pixels));
        // bc7decomp.cpp zeroes the texels before rejecting an empty prefix.
        if (block[0] == 0) {
            for (fast_pixels) |pixel| try std.testing.expectEqual(Rgba{ 0, 0, 0, 0 }, pixel);
        }
    }
}

fn agreeOnBc7Blocks(bytes: []const u8) !void {
    if (bytes.len < 16) {
        var block: [16]u8 = @splat(0);
        @memcpy(block[0..bytes.len], bytes);
        try expectBc7DecodersAgree(&block);
        return;
    }
    var offset: usize = 0;
    while (offset + 16 <= bytes.len) : (offset += 16) {
        try expectBc7DecodersAgree(bytes[offset..][0..16]);
    }
}

fn fuzzBc7Block(_: void, smith: *std.testing.Smith) !void {
    // Corpus entries are raw blocks. While fuzzing, the input is one block of
    // at most 16 bytes; a short one is a truncated block, zero-padded.
    if (smith.in) |in| {
        try agreeOnBc7Blocks(in);
        return;
    }
    var buf: [16]u8 = undefined;
    const n = smith.slice(&buf);
    try agreeOnBc7Blocks(buf[0..n]);
}

test "fuzz: the two BC7 decoders agree on any block" {
    // The solid mode-5 block from the unit test, the blocks both decoders were
    // checked against upstream, and one encoder output. The runner also feeds
    // the empty input, which is a zero block.
    const mode5 = [_]u8{ 0x20, 0x00, 0x0d, 0x80, 0x06, 0x68, 0xfe, 0xff, 0xaf, 0xaa, 0xaa, 0xaa, 0x00, 0x00, 0x00, 0x00 };
    const corpus = [_][]const u8{
        &mode5,
        @embedFile("decode_fast/fixtures/blocks.bin"),
        @embedFile("bc7e/fixtures/mixed_128x64_p6_linear.bc7"),
    };
    try std.testing.fuzz({}, fuzzBc7Block, .{ .corpus = &corpus });
}

/// One fuzz input: 16 arbitrary bytes through every block decoder. BC1 to BC5
/// must return, and the two BC7 decoders must agree texel for texel, or both
/// reject the one invalid prefix. A divergence is a defect in one port.
fn fuzzBlock(_: void, smith: *std.testing.Smith) !void {
    var block: [16]u8 = undefined;
    smith.bytes(&block);
    const fast = @import("decode_fast.zig");
    var pixels: [16]Rgba = undefined;

    for ([_]Bc1Variant{ .ideal, .ideal_round4, .nvidia, .amd }) |variant| {
        _ = decodeBc1(block[0..8], &pixels, variant);
        _ = decodeBc3(block[0..16], &pixels, variant);
    }
    decodeBc4(block[0..8], &pixels);
    decodeBc5(block[0..16], &pixels);

    if (block[0] == 0) {
        try std.testing.expectError(error.InvalidBlock, decodeBlock(block[0..16], &pixels));
        try std.testing.expectError(error.InvalidBlock, fast.decodeBlockFast(block[0..16], &pixels));
        return;
    }
    var ref_pixels: [16]Rgba = undefined;
    var fast_pixels: [16]Rgba = undefined;
    try decodeBlock(block[0..16], &ref_pixels);
    try fast.decodeBlockFast(block[0..16], &fast_pixels);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&ref_pixels), std.mem.sliceAsBytes(&fast_pixels));
}

test "fuzz: arbitrary blocks decode or are rejected, and the two BC7 decoders agree" {
    // One byte per mode; the rest of the block is zero. The empty input, run
    // with these, is the invalid prefix.
    try std.testing.fuzz({}, fuzzBlock, .{
        .corpus = &.{
            "\x01",
            "\x02",
            "\x04",
            "\x08",
            "\x10",
            "\x20",
            "\x40",
            "\x80",
        },
    });
}

test "every generated block matches both upstream BC7 decoders" {
    const fast = @import("decode_fast.zig");
    const blocks = @embedFile("decode_fast/fixtures/blocks.bin");
    const ref_expected = @embedFile("decode_fast/fixtures/ref_decoded.bin");
    const fast_expected = @embedFile("decode_fast/fixtures/fast_decoded.bin");

    const count = blocks.len / 16;
    try std.testing.expectEqual(count * 16 * 4, ref_expected.len);
    try std.testing.expectEqual(count * 16 * 4, fast_expected.len);

    var modes_seen: [8]bool = @splat(false);
    for (0..count) |i| {
        const block = blocks[i * 16 ..][0..16];
        const mode = @ctz(block[0]);
        if (mode > 7) return error.InvalidBlock;
        modes_seen[mode] = true;

        var ref_pixels: [16]Rgba = undefined;
        var fast_pixels: [16]Rgba = undefined;
        try decodeBlock(block, &ref_pixels);
        try fast.decodeBlockFast(block, &fast_pixels);

        try std.testing.expectEqualSlices(u8, ref_expected[i * 64 ..][0..64], std.mem.sliceAsBytes(&ref_pixels));
        try std.testing.expectEqualSlices(u8, fast_expected[i * 64 ..][0..64], std.mem.sliceAsBytes(&fast_pixels));
        try std.testing.expectEqualSlices(u8, ref_expected[i * 64 ..][0..64], fast_expected[i * 64 ..][0..64]);
    }

    for (modes_seen) |seen| try std.testing.expect(seen);
}
