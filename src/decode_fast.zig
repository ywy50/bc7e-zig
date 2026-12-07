//! BC7 block decoder, ported from bc7decomp.cpp.
//!
//! Original: bc7decomp.cpp, Copyright (c) 2020 Richard Geldreich, Jr.,
//! MIT licence or public domain. See LICENSES/MIT.txt, LICENSES/Unlicense.txt
//! and NOTICE.
//!
//! This is the second upstream decoder. Where `decode.zig` follows the scalar
//! reference decoder (`bc7decomp_ref.cpp`), this one follows bc7decomp.cpp: it
//! pulls each channel's endpoints out of one shifted 64-bit word and splices
//! the zero anchor index back into the packed index stream instead of reading
//! the fields one at a time. The SSE2 intrinsics are not ported; the shared
//! integer arithmetic below is the C++ scalar fallback, which is what the SIMD
//! path computes as well.

const std = @import("std");
const tables = @import("bc7e/tables.zig");

pub const Rgba = [4]u8;

const Error = error{InvalidBlock};

fn lowChunk(block: *const [16]u8) u64 {
    return std.mem.readInt(u64, block[0..8], .little);
}

fn highChunk(block: *const [16]u8) u64 {
    return std.mem.readInt(u64, block[8..16], .little);
}

fn shiftRight(value: u64, amount: u32) u64 {
    return value >> @intCast(amount);
}

fn shiftLeft(value: u64, amount: u32) u64 {
    return value << @intCast(amount);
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

/// `insert_weight_zero` in bc7decomp.cpp: splice a zero bit into the packed
/// index stream at `offset`, which is how the encoder leaves the anchor
/// index's high bit out.
fn insertWeightZero(index_bits: u64, bits_per_index: u32, offset: u32) u64 {
    const low_bit_count = bits_per_index * (offset + 1) - 1;
    const low_mask = (@as(u64, 1) << @intCast(low_bit_count)) - 1;
    return (shiftLeft(index_bits & ~low_mask, 1)) | (index_bits & low_mask);
}

fn decodeMode0And2(mode: u32, block: *const [16]u8, pixels: *[16]Rgba) void {
    const endpoints = 6;
    const comps = 3;
    const weight_bits: u32 = if (mode == 0) 3 else 2;
    const weight_mask: u32 = (@as(u32, 1) << @intCast(weight_bits)) - 1;
    const endpoint_bits: u32 = if (mode == 0) 4 else 5;
    const endpoint_mask: u32 = (@as(u32, 1) << @intCast(endpoint_bits)) - 1;
    const pbits_count: u32 = if (mode == 0) 6 else 0;
    const weight_vals: u32 = @as(u32, 1) << @intCast(weight_bits);
    const part_bits: u32 = if (mode == 0) 4 else 6;
    const part_mask: u32 = (@as(u32, 1) << @intCast(part_bits)) - 1;

    const lo = lowChunk(block);
    const hi = highChunk(block);

    const part: u32 = @intCast(shiftRight(lo, mode + 1) & part_mask);

    var channel_chunks: [3]u64 = undefined;
    if (mode == 0) {
        channel_chunks[0] = shiftRight(lo, 5);
        channel_chunks[1] = shiftRight(lo, 29);
        channel_chunks[2] = shiftRight(lo, 53) | shiftLeft(hi, 11);
    } else {
        channel_chunks[0] = shiftRight(lo, 9);
        channel_chunks[1] = shiftRight(lo, 39) | shiftLeft(hi, 25);
        channel_chunks[2] = shiftRight(hi, 5);
    }

    var ep: [endpoints][4]u8 = undefined;
    for (0..comps) |c| {
        var channel_read_chunk = channel_chunks[c];
        for (0..endpoints) |e| {
            ep[e][c] = @intCast(channel_read_chunk & endpoint_mask);
            channel_read_chunk >>= @intCast(endpoint_bits);
        }
    }

    var pbits: [6]u32 = undefined;
    if (mode == 0) {
        const p_bits_chunk: u8 = @truncate(shiftRight(hi, 13) & 0xff);
        for (0..pbits_count) |p| pbits[p] = (p_bits_chunk >> @intCast(p)) & 1;
    }

    var weights_read_chunk = shiftRight(hi, 67 - 16 * weight_bits);
    weights_read_chunk = insertWeightZero(weights_read_chunk, weight_bits, 0);
    const anchor1: u32 = tables.anchor_third_subset_1[part];
    const anchor2: u32 = tables.anchor_third_subset_2[part];
    weights_read_chunk = insertWeightZero(weights_read_chunk, weight_bits, @min(anchor1, anchor2));
    weights_read_chunk = insertWeightZero(weights_read_chunk, weight_bits, @max(anchor1, anchor2));

    var weights: [16]u32 = undefined;
    for (0..16) |i| {
        weights[i] = @intCast(weights_read_chunk & weight_mask);
        weights_read_chunk >>= @intCast(weight_bits);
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

fn decodeMode1And3And7(mode: u32, block: *const [16]u8, pixels: *[16]Rgba) void {
    const endpoints = 4;
    const comps: u32 = if (mode == 7) 4 else 3;
    const weight_bits: u32 = if (mode == 1) 3 else 2;
    const weight_mask: u32 = (@as(u32, 1) << @intCast(weight_bits)) - 1;
    const endpoint_bits: u32 = if (mode == 7) 5 else if (mode == 1) 6 else 7;
    const endpoint_mask: u32 = (@as(u32, 1) << @intCast(endpoint_bits)) - 1;
    const pbits_count: u32 = if (mode == 1) 2 else 4;
    const shared_pbits = mode == 1;
    const weight_vals: u32 = @as(u32, 1) << @intCast(weight_bits);

    const lo = lowChunk(block);
    const hi = highChunk(block);

    const part: u32 = @intCast(shiftRight(lo, mode + 1) & 0x3f);

    var channel_chunks: [4]u64 = .{ 0, 0, 0, 0 };
    var p_read_chunk: u64 = 0;
    var weight_read_chunk: u64 = undefined;

    channel_chunks[0] = shiftRight(lo, mode + 7);
    switch (mode) {
        1 => {
            channel_chunks[1] = shiftRight(lo, 32);
            channel_chunks[2] = shiftRight(lo, 56) | shiftLeft(hi, 8);
            p_read_chunk = shiftRight(hi, 16);
            weight_read_chunk = shiftRight(hi, 18);
        },
        3 => {
            channel_chunks[1] = shiftRight(lo, 38) | shiftLeft(hi, 26);
            channel_chunks[2] = shiftRight(hi, 2);
            p_read_chunk = shiftRight(hi, 30);
            weight_read_chunk = shiftRight(hi, 34);
        },
        7 => {
            channel_chunks[1] = shiftRight(lo, 34);
            channel_chunks[2] = shiftRight(lo, 54) | shiftLeft(hi, 10);
            channel_chunks[3] = shiftRight(hi, 10);
            p_read_chunk = shiftRight(hi, 30);
            weight_read_chunk = shiftRight(hi, 34);
        },
        else => unreachable,
    }

    var ep: [endpoints][4]u8 = undefined;
    for (0..comps) |c| {
        var channel_read_chunk = channel_chunks[c];
        for (0..endpoints) |e| {
            ep[e][c] = @intCast(channel_read_chunk & endpoint_mask);
            channel_read_chunk >>= @intCast(endpoint_bits);
        }
    }

    var pbits: [4]u32 = undefined;
    for (0..pbits_count) |p| pbits[p] = @intCast(shiftRight(p_read_chunk, @intCast(p)) & 1);

    weight_read_chunk = insertWeightZero(weight_read_chunk, weight_bits, 0);
    weight_read_chunk = insertWeightZero(weight_read_chunk, weight_bits, @as(u32, tables.anchor_second_subset[part]));

    var weights: [16]u32 = undefined;
    for (0..16) |i| {
        weights[i] = @intCast(weight_read_chunk & weight_mask);
        weight_read_chunk >>= @intCast(weight_bits);
    }

    for (0..endpoints) |e| {
        for (0..4) |c| {
            ep[e][c] = if (mode != 7 and c == 3)
                255
            else
                @intCast(dequantPbit(ep[e][c], pbits[if (shared_pbits) e >> 1 else e], endpoint_bits));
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

fn decodeMode4And5(mode: u32, block: *const [16]u8, pixels: *[16]Rgba) void {
    const endpoints = 2;
    const weight_bits: u32 = 2;
    const weight_mask: u32 = (@as(u32, 1) << @intCast(weight_bits)) - 1;
    const a_weight_bits: u32 = if (mode == 4) 3 else 2;
    const a_weight_mask: u32 = (@as(u32, 1) << @intCast(a_weight_bits)) - 1;
    const endpoint_bits: u32 = if (mode == 4) 5 else 7;
    const endpoint_mask: u32 = (@as(u32, 1) << @intCast(endpoint_bits)) - 1;
    const a_endpoint_bits: u32 = if (mode == 4) 6 else 8;
    const a_endpoint_mask: u32 = (@as(u32, 1) << @intCast(a_endpoint_bits)) - 1;

    const lo = lowChunk(block);
    const hi = highChunk(block);

    const comp_rot: u32 = @intCast(shiftRight(lo, mode + 1) & 0x3);
    const index_mode: u32 = if (mode == 4) @intCast(shiftRight(lo, 7) & 1) else 0;

    var color_read_bits = shiftRight(lo, 8);

    var ep: [endpoints][4]u8 = undefined;
    for (0..3) |c| {
        for (0..endpoints) |e| {
            ep[e][c] = @intCast(color_read_bits & endpoint_mask);
            color_read_bits >>= @intCast(endpoint_bits);
        }
    }

    var rgb_weights_chunk: u64 = undefined;
    var a_weights_chunk: u64 = undefined;
    if (mode == 4) {
        ep[0][3] = @intCast(color_read_bits & a_endpoint_mask);
        ep[1][3] = @intCast(shiftRight(color_read_bits, a_endpoint_bits) & a_endpoint_mask);
        rgb_weights_chunk = shiftRight(lo, 50) | shiftLeft(hi, 14);
        a_weights_chunk = shiftRight(hi, 17);
    } else {
        ep[0][3] = @intCast(color_read_bits & a_endpoint_mask);
        ep[1][3] = @intCast((shiftRight(lo, 58) | shiftLeft(hi, 6)) & a_endpoint_mask);
        rgb_weights_chunk = shiftRight(hi, 2);
        a_weights_chunk = shiftRight(hi, 33);
    }

    rgb_weights_chunk = insertWeightZero(rgb_weights_chunk, weight_bits, 0);
    a_weights_chunk = insertWeightZero(a_weights_chunk, a_weight_bits, 0);

    const weight_bits_by_plane = [2]u32{
        if (index_mode != 0) a_weight_bits else weight_bits,
        if (index_mode != 0) weight_bits else a_weight_bits,
    };
    const weight_mask_by_plane = [2]u32{
        if (index_mode != 0) a_weight_mask else weight_mask,
        if (index_mode != 0) weight_mask else a_weight_mask,
    };

    var weights: [16]u32 = undefined;
    var a_weights: [16]u32 = undefined;

    if (index_mode != 0) std.mem.swap(u64, &rgb_weights_chunk, &a_weights_chunk);

    for (0..16) |i| {
        weights[i] = @intCast(rgb_weights_chunk & weight_mask_by_plane[0]);
        rgb_weights_chunk >>= @intCast(weight_bits_by_plane[0]);
    }

    for (0..16) |i| {
        a_weights[i] = @intCast(a_weights_chunk & weight_mask_by_plane[1]);
        a_weights_chunk >>= @intCast(weight_bits_by_plane[1]);
    }

    for (0..endpoints) |e| {
        for (0..4) |c| {
            ep[e][c] = @intCast(dequant(ep[e][c], if (c == 3) a_endpoint_bits else endpoint_bits));
        }
    }

    var block_colors: [8]Rgba = undefined;
    for (0..(@as(usize, 1) << @intCast(weight_bits_by_plane[0]))) |i| {
        for (0..3) |c| {
            block_colors[i][c] = @intCast(interp(ep[0][c], ep[1][c], @intCast(i), weight_bits_by_plane[0]));
        }
    }
    for (0..(@as(usize, 1) << @intCast(weight_bits_by_plane[1]))) |i| {
        block_colors[i][3] = @intCast(interp(ep[0][3], ep[1][3], @intCast(i), weight_bits_by_plane[1]));
    }

    for (0..16) |i| {
        pixels[i] = block_colors[weights[i]];
        pixels[i][3] = block_colors[a_weights[i]][3];
        if (comp_rot >= 1) std.mem.swap(u8, &pixels[i][3], &pixels[i][comp_rot - 1]);
    }
}

fn decodeMode6(block: *const [16]u8, pixels: *[16]Rgba) void {
    const lo = lowChunk(block);
    const hi = highChunk(block);

    // The mode prefix is already known to be exactly 0x40: dispatch reads the
    // lowest set bit of the first byte, so bits 0..5 are zero and bit 6 is set.
    const r0: u32 = @intCast((shiftRight(lo, 7) & 0x7F) << 1 | (shiftRight(lo, 63) & 1));
    const r1: u32 = @intCast((shiftRight(lo, 14) & 0x7F) << 1 | (hi & 1));
    const g0: u32 = @intCast((shiftRight(lo, 21) & 0x7F) << 1 | (shiftRight(lo, 63) & 1));
    const g1: u32 = @intCast((shiftRight(lo, 28) & 0x7F) << 1 | (hi & 1));
    const b0: u32 = @intCast((shiftRight(lo, 35) & 0x7F) << 1 | (shiftRight(lo, 63) & 1));
    const b1: u32 = @intCast((shiftRight(lo, 42) & 0x7F) << 1 | (hi & 1));
    const a0: u32 = @intCast((shiftRight(lo, 49) & 0x7F) << 1 | (shiftRight(lo, 63) & 1));
    const a1: u32 = @intCast((shiftRight(lo, 56) & 0x7F) << 1 | (hi & 1));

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
            @intCast(shiftRight(hi, 1) & 0x7)
        else
            @intCast(shiftRight(hi, @intCast(4 * i)) & 0xF);
        pixels[i] = vals[sel];
    }
}

/// Decode one BC7 block with the bc7decomp.cpp algorithm. Returns
/// `error.InvalidBlock` when the first byte has no mode bit set, which is the
/// only pattern bc7decomp.cpp rejects; like that decoder, the 16 texels are
/// zeroed before the error is returned, so a caller that ignores the error
/// reads upstream's zeros rather than whatever the buffer held. `decode.zig`'s
/// reference decoder follows `bc7decomp_ref.cpp`, which leaves the buffer
/// untouched.
pub fn decodeBlockFast(block: *const [16]u8, pixels: *[16]Rgba) Error!void {
    const first = block[0];
    // g_bc7_first_byte_to_mode: the lowest set bit, and 8 (invalid) for zero.
    if (first == 0) {
        @memset(pixels, .{ 0, 0, 0, 0 });
        return error.InvalidBlock;
    }
    const mode: u32 = @ctz(first);
    switch (mode) {
        0, 2 => decodeMode0And2(mode, block, pixels),
        1, 3, 7 => decodeMode1And3And7(mode, block, pixels),
        4, 5 => decodeMode4And5(mode, block, pixels),
        6 => decodeMode6(block, pixels),
        else => unreachable,
    }
}

test "an all-zero block clears the fast decoder output" {
    const block: [16]u8 = @splat(0);
    const stale: [16]Rgba = @splat(.{ 9, 9, 9, 9 });
    var pixels: [16]Rgba = stale;
    try std.testing.expectError(error.InvalidBlock, decodeBlockFast(&block, &pixels));
    // bc7decomp.cpp zeroes the texels before returning false; the reference
    // decoder leaves them as they were.
    for (pixels) |p| try std.testing.expectEqualSlices(u8, &[_]u8{ 0, 0, 0, 0 }, &p);
}
