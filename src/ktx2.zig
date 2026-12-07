//! KTX2 writer.
//!
//! One 2D surface, no arrays or cubemaps, no supercompression. The data format
//! descriptor describes one 128-bit BC7 sample (or the BC1-BC5 blocks) with
//! BT.709 primaries and either linear or sRGB transfer, following the Khronos
//! Data Format Specification and the KTX 2.0 specification.
//!
//! Level data is written smallest first, as KTX2 requires; the level index
//! remains indexed by level, with level 0 the largest.
//!
//! New code, MIT: see LICENSE.

const std = @import("std");
const texture = @import("compressed_texture.zig");

pub const Format = texture.Format;
pub const Level = texture.Level;

const identifier = "\xABKTX 20\xBB\r\n\x1A\n";
pub const identifier_bytes = identifier;
pub const header_size = 80;
pub const level_index_size = 24;

fn sampleCount(format: Format) usize {
    return switch (format) {
        .bc1, .bc1_rgba, .bc4, .bc7 => 1,
        .bc3, .bc5 => 2,
    };
}

/// DFD total size: 4-byte totalSize, 4-byte vendor/type, 4-byte
/// version/descriptorBlockSize, 16-byte basic block, 16 bytes per sample.
pub fn dfdLength(format: Format) usize {
    return 28 + 16 * sampleCount(format);
}

fn descriptorBlockSize(format: Format) u16 {
    return @intCast(24 + 16 * sampleCount(format));
}

pub fn vkFormat(format: Format, srgb: bool) u32 {
    return switch (format) {
        .bc1 => if (srgb) 132 else 131, // BC1_RGB_UNORM(_SRGB)_BLOCK
        .bc1_rgba => if (srgb) 134 else 133, // BC1_RGBA_UNORM(_SRGB)_BLOCK
        .bc3 => if (srgb) 138 else 137, // BC3_UNORM(_SRGB)_BLOCK
        .bc4 => 139, // BC4_UNORM_BLOCK
        .bc5 => 141, // BC5_UNORM_BLOCK
        .bc7 => if (srgb) 146 else 145, // BC7_UNORM(_SRGB)_BLOCK
    };
}

/// Whether the format has an sRGB variant to declare. BC4 and BC5 have only
/// a UNORM form, so `--srgb` cannot change their declaration.
pub fn hasSrgbVariant(format: Format) bool {
    return switch (format) {
        .bc1, .bc1_rgba, .bc3, .bc7 => true,
        .bc4, .bc5 => false,
    };
}

fn colorModel(format: Format) u8 {
    return switch (format) {
        .bc1, .bc1_rgba => 128, // KHR_DF_MODEL_BC1A
        .bc3 => 130, // KHR_DF_MODEL_BC3
        .bc4 => 131, // KHR_DF_MODEL_BC4
        .bc5 => 132, // KHR_DF_MODEL_BC5
        .bc7 => 134, // KHR_DF_MODEL_BC7
    };
}

const Sample = struct {
    bit_offset: u16,
    bit_length: u8,
    channel: u8,
};

fn samplesFor(format: Format, srgb: bool) [2]Sample {
    // KHR_DF_SAMPLE_DATATYPE_LINEAR: the sample is linear even though the DFD
    // transfer is sRGB, which is how a BC3 alpha channel is described: BC3
    // stores alpha as plain 8-bit codes, so the transfer curve does not apply
    // to it. BC1A's punch-through alpha is *not* marked linear: libktx's
    // `ktx validate` expects qualifierLinear 0 for VK_FORMAT_BC1_RGBA_SRGB_BLOCK
    // and rejects the file (error-6028) when the bit is set.
    const linear: u8 = 0x10;
    return switch (format) {
        // BC1_RGB has one colour sample; BC1_RGBA declares the BC1A
        // transparency channel instead.
        .bc1 => .{ .{ .bit_offset = 0, .bit_length = 63, .channel = 0 }, undefined },
        .bc1_rgba => .{ .{ .bit_offset = 0, .bit_length = 63, .channel = 1 }, undefined },
        // BC3 records alpha first (linear), then colour.
        .bc3 => .{ .{ .bit_offset = 0, .bit_length = 63, .channel = 15 | (if (srgb) linear else 0) }, .{ .bit_offset = 64, .bit_length = 63, .channel = 0 } },
        .bc4 => .{ .{ .bit_offset = 0, .bit_length = 63, .channel = 0 }, undefined },
        .bc5 => .{ .{ .bit_offset = 0, .bit_length = 63, .channel = 0 }, .{ .bit_offset = 64, .bit_length = 63, .channel = 1 } },
        .bc7 => .{ .{ .bit_offset = 0, .bit_length = 127, .channel = 0 }, undefined },
    };
}

fn buildDfd(format: Format, srgb: bool) [60]u8 {
    const length = dfdLength(format);
    const block_size = descriptorBlockSize(format);
    var dfd: [60]u8 = @splat(0);
    std.mem.writeInt(u32, dfd[0..4], @intCast(length), .little); // totalSize
    std.mem.writeInt(u32, dfd[4..8], 0, .little); // vendorId, descriptorType
    std.mem.writeInt(u16, dfd[8..10], 2, .little); // versionNumber
    std.mem.writeInt(u16, dfd[10..12], block_size, .little);
    dfd[12] = colorModel(format);
    dfd[13] = 1; // KHR_DF_PRIMARIES_BT709
    // The transfer describes the declared format: a format without an sRGB
    // variant keeps LINEAR even when the image is sRGB, because there is no
    // sRGB format for a reader to decode through.
    dfd[14] = if (srgb and hasSrgbVariant(format)) 2 else 1; // KHR_DF_TRANSFER_SRGB / LINEAR
    dfd[15] = 0; // KHR_DF_FLAG_ALPHA_STRAIGHT
    dfd[16] = 3; // texel block dimension 0: 4 texels (stored minus one)
    dfd[17] = 3; // dimension 1: 4 texels
    dfd[18] = 0;
    dfd[19] = 0;
    dfd[20] = @intCast(texture.blockBytes(format)); // bytesPlane0
    // bytesPlane1..7 remain zero, through byte 27.

    const samples = samplesFor(format, srgb);
    for (0..sampleCount(format)) |index| {
        const base = 28 + index * 16;
        const sample = samples[index];
        std.mem.writeInt(u16, dfd[base..][0..2], sample.bit_offset, .little);
        dfd[base + 2] = sample.bit_length;
        dfd[base + 3] = sample.channel;
        // samplePosition base+4..base+7, sampleLower base+8..base+11 remain zero.
        std.mem.writeInt(u32, dfd[base + 12 ..][0..4], 0xFFFFFFFF, .little); // sampleUpper
    }
    return dfd;
}

/// Write a complete KTX2 file.
pub fn write(
    writer: *std.Io.Writer,
    format: Format,
    width: usize,
    height: usize,
    srgb: bool,
    levels: []const Level,
) !void {
    try texture.validateChain(format, levels);
    if (levels[0].width != width or levels[0].height != height) return error.LengthMismatch;

    const alignment = @max(@as(usize, 4), texture.blockBytes(format));
    const level_count = levels.len;
    const dfd_offset = header_size + level_index_size * level_count;
    const dfd_length = dfdLength(format);
    const base_data = dfd_offset + dfd_length;

    if (level_count > 32) return error.TooManyLevels;
    var offsets_storage: [32]usize = undefined;
    const offsets = offsets_storage[0..level_count];

    var cursor = std.mem.alignForward(usize, base_data, alignment);
    var p: usize = level_count;
    while (p > 0) {
        p -= 1;
        offsets[p] = cursor;
        cursor += levels[p].blocks.len;
    }

    var header: [header_size]u8 = @splat(0);
    @memcpy(header[0..identifier.len], identifier);
    std.mem.writeInt(u32, header[12..16], vkFormat(format, srgb), .little);
    std.mem.writeInt(u32, header[16..20], 1, .little); // typeSize
    std.mem.writeInt(u32, header[20..24], @intCast(width), .little);
    std.mem.writeInt(u32, header[24..28], @intCast(height), .little);
    std.mem.writeInt(u32, header[28..32], 0, .little); // pixelDepth
    std.mem.writeInt(u32, header[32..36], 0, .little); // layerCount
    std.mem.writeInt(u32, header[36..40], 1, .little); // faceCount
    std.mem.writeInt(u32, header[40..44], @intCast(level_count), .little);
    std.mem.writeInt(u32, header[44..48], 0, .little); // supercompressionScheme
    std.mem.writeInt(u32, header[48..52], @intCast(dfd_offset), .little);
    std.mem.writeInt(u32, header[52..56], @intCast(dfd_length), .little);
    // kvd and sgd are zero.

    try writer.writeAll(&header);

    var index: [level_index_size]u8 = undefined;
    for (0..level_count) |level| {
        std.mem.writeInt(u64, index[0..8], offsets[level], .little);
        std.mem.writeInt(u64, index[8..16], levels[level].blocks.len, .little);
        std.mem.writeInt(u64, index[16..24], levels[level].blocks.len, .little);
        try writer.writeAll(&index);
    }

    const dfd = buildDfd(format, srgb);
    try writer.writeAll(dfd[0..dfd_length]);

    const zeroes: [16]u8 = @splat(0);
    var pos = base_data;
    p = level_count;
    while (p > 0) {
        p -= 1;
        const padding = offsets[p] - pos;
        if (padding != 0) {
            std.debug.assert(padding <= zeroes.len);
            try writer.writeAll(zeroes[0..padding]);
            pos += padding;
        }
        try writer.writeAll(levels[p].blocks);
        pos += levels[p].blocks.len;
    }
}

pub const Header = struct {
    vk_format: u32,
    width: usize,
    height: usize,
    level_count: usize,
    dfd_offset: usize,
    dfd_length: usize,
    base_data: usize,
};

/// Parse the header this writer emits. The fields a reader would otherwise
/// trust are checked: the identifier, a known Vulkan format, positive
/// dimensions, a level count a chain can have, a single face, no
/// supercompression, no supercompression global data, a key/value block that
/// lies inside the file, a DFD whose own size agrees with the header and whose
/// shape agrees with the format, and the DFD's bounds. The individual level
/// index entries are not read here; a caller that reads a level checks that
/// entry's offset and length (see `tools/psnr.zig`).
pub fn parseHeader(bytes: []const u8) !Header {
    if (bytes.len < header_size) return error.Truncated;
    if (!std.mem.eql(u8, bytes[0..identifier.len], identifier)) return error.NotKtx2;

    const vk_format = std.mem.readInt(u32, bytes[12..16], .little);
    const width = std.mem.readInt(u32, bytes[20..24], .little);
    const height = std.mem.readInt(u32, bytes[24..28], .little);
    const face_count = std.mem.readInt(u32, bytes[36..40], .little);
    const level_count = std.mem.readInt(u32, bytes[40..44], .little);
    const scheme = std.mem.readInt(u32, bytes[44..48], .little);
    const dfd_offset = std.mem.readInt(u32, bytes[48..52], .little);
    const dfd_length = std.mem.readInt(u32, bytes[52..56], .little);
    const kvd_offset = std.mem.readInt(u32, bytes[56..60], .little);
    const kvd_length = std.mem.readInt(u32, bytes[60..64], .little);
    const sgd_offset = std.mem.readInt(u64, bytes[64..72], .little);
    const sgd_length = std.mem.readInt(u64, bytes[72..80], .little);

    const type_size = std.mem.readInt(u32, bytes[16..20], .little);
    const pixel_depth = std.mem.readInt(u32, bytes[28..32], .little);
    const layer_count = std.mem.readInt(u32, bytes[32..36], .little);

    if (width == 0 or height == 0 or width > texture.max_dimension or height > texture.max_dimension) return error.BadDimensions;
    const resolved = resolveVkFormat(vk_format) orelse return error.Unsupported;
    if (face_count != 1 or scheme != 0) return error.Unsupported;
    // The writer emits one 2D surface of block-compressed texels: a type size
    // of 1, no array layers and no depth. A reader would misparse an array.
    if (type_size != 1 or layer_count != 0 or pixel_depth != 0) return error.Unsupported;
    if (level_count == 0 or level_count > texture.max_levels) return error.BadMipCount;
    if (level_count > texture.levelsFromDimensions(width, height)) return error.BadMipCount;

    const index_end = header_size + level_index_size * @as(usize, level_count);
    if (dfd_offset < index_end) return error.BadHeader;
    const dfd_end = @as(usize, dfd_offset) + @as(usize, dfd_length);
    if (dfd_end > bytes.len) return error.Truncated;
    // The DFD carries its own size, and it must agree with the header's.
    if (dfd_length < 4) return error.BadHeader;
    if (std.mem.readInt(u32, bytes[dfd_offset..][0..4], .little) != dfd_length) return error.BadHeader;

    // No supercompression scheme is read, so a scheme with global data is not
    // a file this reader can take apart. With scheme 0 the spec requires both
    // fields to be zero.
    if (sgd_length != 0 or sgd_offset != 0) return error.Unsupported;

    var metadata_end = dfd_end;
    if (kvd_length == 0) {
        // The spec requires the offset to be zero when nothing is there.
        if (kvd_offset != 0) return error.BadHeader;
    } else {
        // A key/value block is skipped, not read, but it must lie in the file,
        // follow the DFD, and start on the boundary the spec gives it.
        const kvd_end = @as(usize, kvd_offset) + @as(usize, kvd_length);
        if (kvd_end > bytes.len) return error.Truncated;
        if (@as(usize, kvd_offset) < dfd_end or kvd_offset % 4 != 0) return error.BadHeader;
        metadata_end = @max(metadata_end, kvd_end);
    }

    // The DFD must describe the format the header names. The sample count is
    // fixed per format, and the shape is the format's colour model, block
    // dimensions and block size, which the writer derives from it.
    if (dfd_length != dfdLength(resolved.format)) return error.BadHeader;
    const expected = buildDfd(resolved.format, resolved.srgb);
    const got_shape = dfdShape(bytes[dfd_offset..]);
    const want_shape = dfdShape(&expected);
    if (!std.mem.eql(u8, &got_shape, &want_shape)) return error.BadFormat;

    if (metadata_end > bytes.len) return error.Truncated;

    return .{
        .vk_format = vk_format,
        .width = width,
        .height = height,
        .level_count = level_count,
        .dfd_offset = dfd_offset,
        .dfd_length = dfd_length,
        .base_data = metadata_end,
    };
}

/// The part of a DFD that a format determines: the descriptor block size, the
/// colour model, the four block dimensions and the first plane's block size.
/// Primaries, transfer function and the sample qualifiers can vary between
/// writers of the same format; these bytes cannot.
fn dfdShape(dfd: []const u8) [8]u8 {
    return .{ dfd[10], dfd[11], dfd[12], dfd[16], dfd[17], dfd[18], dfd[19], dfd[20] };
}

const Resolved = struct { format: Format, srgb: bool };

/// The format and transfer a Vulkan format names.
fn resolveVkFormat(value: u32) ?Resolved {
    for ([_]Format{ .bc1, .bc1_rgba, .bc3, .bc4, .bc5, .bc7 }) |format| {
        if (value == vkFormat(format, false)) return .{ .format = format, .srgb = false };
        if (value == vkFormat(format, true)) return .{ .format = format, .srgb = true };
    }
    return null;
}

test "the header parser rejects fields a reader would trust" {
    var level0: [64]u8 = @splat(0xAA);
    const level1: [16]u8 = @splat(0xBB);
    const levels = [_]Level{
        .{ .width = 8, .height = 8, .blocks = &level0 },
        .{ .width = 4, .height = 4, .blocks = &level1 },
    };

    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    try write(&out.writer, .bc7, 8, 8, false, &levels);
    const good = out.written();
    const header = try parseHeader(good);
    try std.testing.expectEqual(@as(usize, 2), header.level_count);

    const copy = try std.testing.allocator.dupe(u8, good);
    defer std.testing.allocator.free(copy);

    // A DFD whose own size disagrees with the header's is refused.
    {
        const copy3 = try std.testing.allocator.dupe(u8, good);
        defer std.testing.allocator.free(copy3);
        const dfd_offset = std.mem.readInt(u32, copy3[48..52], .little);
        std.mem.writeInt(u32, copy3[dfd_offset..][0..4], 40, .little);
        try std.testing.expectError(error.BadHeader, parseHeader(copy3));
    }

    // More levels than the 8x8 base can halve to.
    {
        const copy2 = try std.testing.allocator.dupe(u8, good);
        defer std.testing.allocator.free(copy2);
        std.mem.writeInt(u32, copy2[40..44], 5, .little);
        try std.testing.expectError(error.BadMipCount, parseHeader(copy2));
    }

    const mutations = [_]struct { offset: usize, value: u32, want: anyerror }{
        .{ .offset = 12, .value = 0, .want = error.Unsupported }, // vkFormat
        .{ .offset = 20, .value = 0, .want = error.BadDimensions }, // width
        .{ .offset = 20, .value = (1 << 24) + 1, .want = error.BadDimensions }, // width past the bound
        .{ .offset = 36, .value = 2, .want = error.Unsupported }, // faceCount
        .{ .offset = 16, .value = 2, .want = error.Unsupported }, // typeSize
        .{ .offset = 28, .value = 1, .want = error.Unsupported }, // pixelDepth
        .{ .offset = 32, .value = 1, .want = error.Unsupported }, // layerCount
        .{ .offset = 40, .value = 0, .want = error.BadMipCount }, // levelCount
        .{ .offset = 44, .value = 1, .want = error.Unsupported }, // supercompression
        .{ .offset = 48, .value = header_size, .want = error.BadHeader }, // DFD over the index
        .{ .offset = 52, .value = 1 << 30, .want = error.Truncated }, // DFD past the file
        .{ .offset = 56, .value = 4, .want = error.BadHeader }, // kvd offset with no kvd
        .{ .offset = 60, .value = 1 << 30, .want = error.Truncated }, // kvd past the file
        .{ .offset = 60, .value = 2, .want = error.BadHeader }, // kvd before the DFD
        .{ .offset = 72, .value = 1, .want = error.Unsupported }, // sgd with no scheme
        .{ .offset = 64, .value = 8, .want = error.Unsupported }, // sgd offset
    };
    for (mutations) |m| {
        @memcpy(copy, good);
        std.mem.writeInt(u32, copy[m.offset..][0..4], m.value, .little);
        try std.testing.expectError(m.want, parseHeader(copy));
    }

    // A DFD that describes another format than the header names is refused,
    // even though its own size and the header's length agree: here a BC7 file
    // declares BC1's colour model.
    {
        const copy4 = try std.testing.allocator.dupe(u8, good);
        defer std.testing.allocator.free(copy4);
        const dfd_offset = std.mem.readInt(u32, copy4[48..52], .little);
        copy4[dfd_offset + 12] = 128;
        try std.testing.expectError(error.BadFormat, parseHeader(copy4));

        // The block size is part of the shape too: BC7 stores 16 bytes a block.
        @memcpy(copy4, good);
        copy4[dfd_offset + 20] = 8;
        try std.testing.expectError(error.BadFormat, parseHeader(copy4));

        // So is the sample count, which the DFD's length carries.
        @memcpy(copy4, good);
        copy4[dfd_offset + 10] = 56; // a two-sample descriptor block
        try std.testing.expectError(error.BadFormat, parseHeader(copy4));
    }

    // A key/value block that fits is skipped, and level data may follow it.
    {
        const copy5 = try std.testing.allocator.dupe(u8, good);
        defer std.testing.allocator.free(copy5);
        // One key/value pair after the DFD, in front of the level data.
        const kvd_offset = std.mem.readInt(u32, copy5[52..56], .little) + std.mem.readInt(u32, copy5[48..52], .little);
        std.mem.writeInt(u32, copy5[56..60], kvd_offset, .little);
        std.mem.writeInt(u32, copy5[60..64], 4, .little);
        try std.testing.expectEqual(kvd_offset + 4, (try parseHeader(copy5)).base_data);
    }
}

test "the DFD describes BC7 as one 128-bit sample" {
    const dfd = buildDfd(.bc7, false);
    try std.testing.expectEqual(@as(u32, 44), std.mem.readInt(u32, dfd[0..4], .little));
    try std.testing.expectEqual(@as(u16, 2), std.mem.readInt(u16, dfd[8..10], .little));
    try std.testing.expectEqual(@as(u16, 40), std.mem.readInt(u16, dfd[10..12], .little));
    try std.testing.expectEqual(@as(u8, 134), dfd[12]);
    try std.testing.expectEqual(@as(u8, 1), dfd[13]);
    try std.testing.expectEqual(@as(u8, 1), dfd[14]);
    try std.testing.expectEqual(@as(u8, 3), dfd[16]);
    try std.testing.expectEqual(@as(u8, 3), dfd[17]);
    try std.testing.expectEqual(@as(u8, 16), dfd[20]);
    try std.testing.expectEqual(@as(u8, 127), dfd[30]);
    try std.testing.expectEqual(@as(u32, 0xFFFFFFFF), std.mem.readInt(u32, dfd[40..44], .little));
}

test "BC5 has two 64-bit samples" {
    const dfd = buildDfd(.bc5, false);
    const length = dfdLength(.bc5);
    try std.testing.expectEqual(@as(u32, 60), std.mem.readInt(u32, dfd[0..4], .little));
    try std.testing.expectEqual(@as(u16, 56), std.mem.readInt(u16, dfd[10..12], .little));
    try std.testing.expectEqual(@as(u8, 132), dfd[12]);
    try std.testing.expectEqual(@as(u16, 0), std.mem.readInt(u16, dfd[28..30], .little));
    try std.testing.expectEqual(@as(u8, 63), dfd[30]);
    try std.testing.expectEqual(@as(u8, 0), dfd[31]);
    try std.testing.expectEqual(@as(u16, 64), std.mem.readInt(u16, dfd[44..46], .little));
    try std.testing.expectEqual(@as(u8, 63), dfd[46]);
    try std.testing.expectEqual(@as(u8, 1), dfd[47]);
    try std.testing.expectEqual(@as(usize, 60), length);
}

test "BC1 has a colour sample and BC3 a linear alpha sample" {
    const bc1 = buildDfd(.bc1, false);
    try std.testing.expectEqual(@as(u32, 44), std.mem.readInt(u32, bc1[0..4], .little));
    try std.testing.expectEqual(@as(u8, 128), bc1[12]);
    try std.testing.expectEqual(@as(u8, 0), bc1[31]);

    const bc3 = buildDfd(.bc3, false);
    try std.testing.expectEqual(@as(u32, 60), std.mem.readInt(u32, bc3[0..4], .little));
    try std.testing.expectEqual(@as(u8, 130), bc3[12]);
    try std.testing.expectEqual(@as(u8, 15), bc3[31]);
    try std.testing.expectEqual(@as(u8, 0), bc3[47]);

    const bc3_srgb = buildDfd(.bc3, true);
    try std.testing.expectEqual(@as(u8, 2), bc3_srgb[14]);
    try std.testing.expectEqual(@as(u8, 15 | 0x10), bc3_srgb[31]);
    try std.testing.expectEqual(@as(u8, 0), bc3_srgb[47]);

    // BC1_RGBA declares the punch-through alpha channel, and it keeps
    // qualifierLinear 0 in an sRGB DFD: libktx expects exactly that.
    try std.testing.expectEqual(@as(u8, 1), buildDfd(.bc1_rgba, false)[31]);
    try std.testing.expectEqual(@as(u8, 1), buildDfd(.bc1_rgba, true)[31]);
    try std.testing.expectEqual(@as(u8, 2), buildDfd(.bc1_rgba, true)[14]);
}

test "levels are written smallest first and indexed by level" {
    const level0: [64]u8 = @splat(0xAA); // 8x8 BC7
    const level1: [16]u8 = @splat(0xBB); // 4x4 BC7
    const levels = [_]Level{
        .{ .width = 8, .height = 8, .blocks = &level0 },
        .{ .width = 4, .height = 4, .blocks = &level1 },
    };

    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    try write(&out.writer, .bc7, 8, 8, false, &levels);
    const bytes = out.written();

    try std.testing.expectEqual(@as(usize, header_size + 2 * level_index_size + dfdLength(.bc7) + 4 + 64 + 16), bytes.len);
    const header = try parseHeader(bytes);
    try std.testing.expectEqual(@as(u32, 145), header.vk_format);
    try std.testing.expectEqual(@as(usize, 8), header.width);
    try std.testing.expectEqual(@as(usize, 2), header.level_count);

    // Level 0 is largest and its data comes last; level 1 comes first.
    const level0_offset = std.mem.readInt(u64, bytes[80..88], .little);
    const level1_offset = std.mem.readInt(u64, bytes[104..112], .little);
    try std.testing.expectEqual(@as(u64, 176), level1_offset);
    try std.testing.expectEqual(@as(u64, 192), level0_offset);
    // The levels are uniform, so the first byte of each would match even if
    // the rest of the level was left zero.
    try std.testing.expectEqualSlices(u8, &level1, bytes[@intCast(level1_offset)..][0..level1.len]);
    try std.testing.expectEqualSlices(u8, &level0, bytes[@intCast(level0_offset)..][0..level0.len]);
    try std.testing.expectEqual(@as(usize, 0), level1_offset % 16);
    try std.testing.expectEqual(@as(usize, 0), level0_offset % 16);
}

test "a BC1 chain is aligned to its 8-byte block and rejected if mismatched" {
    var level0: [128]u8 = @splat(0xAA); // 16x16 BC1
    var level1: [32]u8 = @splat(0xBB); // 8x8 BC1
    const levels = [_]Level{
        .{ .width = 16, .height = 16, .blocks = &level0 },
        .{ .width = 8, .height = 8, .blocks = &level1 },
    };

    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    try write(&out.writer, .bc1, 16, 16, false, &levels);
    const bytes = out.written();

    const header = try parseHeader(bytes);
    try std.testing.expectEqual(@as(u32, 131), header.vk_format);
    const level0_offset: usize = @intCast(std.mem.readInt(u64, bytes[header_size..][0..8], .little));
    const level1_offset: usize = @intCast(std.mem.readInt(u64, bytes[header_size + level_index_size ..][0..8], .little));
    // BC1's block is 8 bytes, so the level data is 8-aligned, and the smaller
    // level sits before the larger one.
    try std.testing.expectEqual(@as(usize, 0), level0_offset % 8);
    try std.testing.expectEqual(@as(usize, 0), level1_offset % 8);
    try std.testing.expect(level1_offset < level0_offset);
    try std.testing.expectEqualSlices(u8, &level1, bytes[level1_offset..][0..level1.len]);
    try std.testing.expectEqualSlices(u8, &level0, bytes[level0_offset..][0..level0.len]);

    // A declared size that is not the chain's first level is refused.
    const written_len = bytes.len;
    try std.testing.expectError(error.LengthMismatch, write(&out.writer, .bc1, 8, 8, false, &levels));
    try std.testing.expectEqual(written_len, out.written().len);
    try std.testing.expectError(error.NoLevels, write(&out.writer, .bc1, 16, 16, false, &.{}));
    try std.testing.expectEqual(written_len, out.written().len);

    var short_tail = levels;
    short_tail[1].blocks = level1[0 .. level1.len - 1];
    try std.testing.expectError(error.LengthMismatch, write(&out.writer, .bc1, 16, 16, false, &short_tail));
    try std.testing.expectEqual(written_len, out.written().len);
}

test "sRGB selects the SRGB Vulkan formats" {
    try std.testing.expectEqual(@as(u32, 145), vkFormat(.bc7, false));
    try std.testing.expectEqual(@as(u32, 146), vkFormat(.bc7, true));
    try std.testing.expectEqual(@as(u32, 131), vkFormat(.bc1, false));
    try std.testing.expectEqual(@as(u32, 132), vkFormat(.bc1, true));
    try std.testing.expectEqual(@as(u32, 133), vkFormat(.bc1_rgba, false));
    try std.testing.expectEqual(@as(u32, 134), vkFormat(.bc1_rgba, true));
    try std.testing.expectEqual(@as(u32, 137), vkFormat(.bc3, false));
    try std.testing.expectEqual(@as(u32, 138), vkFormat(.bc3, true));
    try std.testing.expectEqual(@as(u32, 139), vkFormat(.bc4, true));
    try std.testing.expectEqual(@as(u32, 141), vkFormat(.bc5, true));
}

test "the transfer follows the declared format, not the input" {
    // A format with an sRGB variant declares sRGB transfer.
    try std.testing.expectEqual(@as(u8, 2), buildDfd(.bc7, true)[14]);
    try std.testing.expectEqual(@as(u8, 2), buildDfd(.bc1, true)[14]);
    try std.testing.expectEqual(@as(u8, 2), buildDfd(.bc3, true)[14]);
    // BC4 and BC5 have only a UNORM form; the declaration stays linear even
    // when the mips were averaged in linear light.
    try std.testing.expectEqual(@as(u8, 1), buildDfd(.bc4, true)[14]);
    try std.testing.expectEqual(@as(u8, 1), buildDfd(.bc5, true)[14]);
    // Without sRGB everything is linear.
    try std.testing.expectEqual(@as(u8, 1), buildDfd(.bc7, false)[14]);
}

// The mutation tests exercise both container parsers.
const dds = @import("dds.zig");

test "mutated container headers are rejected or parsed, never trapped" {
    var level: [64]u8 = @splat(0xAA);
    const levels = [_]Level{.{ .width = 8, .height = 8, .blocks = &level }};

    var ktx_out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer ktx_out.deinit();
    try write(&ktx_out.writer, .bc7, 8, 8, false, &levels);
    const ktx_valid = ktx_out.written();

    var dds_out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer dds_out.deinit();
    try dds.write(&dds_out.writer, .bc7, 8, 8, false, &levels);
    const dds_valid = dds_out.written();

    var prng = std.Random.DefaultPrng.init(0x5253_4544);
    const random = prng.random();

    // Flip one to three bytes of a valid file, on a copy, and require a header
    // or an error: an index or a length must never be trusted into a trap.
    for (0..2048) |round| {
        const valid = if (round % 2 == 0) ktx_valid else dds_valid;
        const copy = try std.testing.allocator.dupe(u8, valid);
        defer std.testing.allocator.free(copy);
        const changes = 1 + random.uintLessThan(usize, 3);
        for (0..changes) |_| {
            const at = random.uintLessThan(usize, copy.len);
            copy[at] = random.int(u8);
        }
        // A parse has to be a header a reader can use. Discarding it accepts a
        // width of zero, a level count the dimensions cannot hold, or a DFD
        // that does not describe the format the header names.
        try checkContainer(copy);
    }

    // Every prefix of a valid file, including none of it.
    for (0..ktx_valid.len) |len| try checkContainer(ktx_valid[0..len]);
    for (0..dds_valid.len) |len| try checkContainer(dds_valid[0..len]);
}

fn writeKtxSample(buf: []u8, format: Format, srgb: bool, levels: []const Level) ![]u8 {
    var w = std.Io.Writer.fixed(buf);
    try write(&w, format, levels[0].width, levels[0].height, srgb, levels);
    return w.buffered();
}

fn writeDdsSample(buf: []u8, format: Format, srgb: bool, levels: []const Level) ![]u8 {
    var w = std.Io.Writer.fixed(buf);
    try dds.write(&w, format, levels[0].width, levels[0].height, srgb, levels);
    return w.buffered();
}

/// A header the parser accepted has to be one a reader can use: dimensions and
/// level count inside the bounds the parser claims, and every offset it
/// returns inside the file that produced it.
fn expectKtxHeader(bytes: []const u8, header: Header) !void {
    const resolved = resolveVkFormat(header.vk_format) orelse return error.TestUnexpectedResult;
    try std.testing.expect(header.width >= 1 and header.width <= texture.max_dimension);
    try std.testing.expect(header.height >= 1 and header.height <= texture.max_dimension);
    try std.testing.expect(header.level_count >= 1 and header.level_count <= texture.max_levels);
    try std.testing.expect(header.level_count <= texture.levelsFromDimensions(header.width, header.height));
    try std.testing.expectEqual(dfdLength(resolved.format), header.dfd_length);
    try std.testing.expect(header.dfd_offset >= header_size);
    const dfd_end = header.dfd_offset + header.dfd_length;
    try std.testing.expect(dfd_end <= bytes.len);
    try std.testing.expect(header.dfd_length >= 4);
    try std.testing.expectEqual(header.dfd_length, @as(usize, std.mem.readInt(u32, bytes[header.dfd_offset..][0..4], .little)));
    try std.testing.expect(header.base_data >= dfd_end and header.base_data <= bytes.len);
}

fn expectDdsHeader(bytes: []const u8, header: dds.Header) !void {
    try std.testing.expect(bytes.len >= dds.data_offset);
    try std.testing.expectEqual(dds.data_offset, header.data_offset);
    try std.testing.expect(header.width >= 1 and header.width <= dds.max_dimension);
    try std.testing.expect(header.height >= 1 and header.height <= dds.max_dimension);
    try std.testing.expect(header.mip_count >= 1);
    try std.testing.expect(header.mip_count <= dds.levelsFromDimensions(header.width, header.height));
    try std.testing.expect(header.mip_count <= dds.levelsFromDimensions(dds.max_dimension, 1));
    const format: dds.Format = switch (header.dxgi_format) {
        71, 72 => .bc1,
        77, 78 => .bc3,
        80 => .bc4,
        83 => .bc5,
        98, 99 => .bc7,
        else => return error.TestUnexpectedResult,
    };
    const linear = std.mem.readInt(u32, bytes[20..24], .little);
    try std.testing.expectEqual(linear, @as(u32, @intCast(dds.levelSize(format, header.width, header.height))));
}

fn checkContainer(bytes: []const u8) !void {
    if (parseHeader(bytes)) |header| {
        try expectKtxHeader(bytes, header);
    } else |_| {}
    if (dds.parseHeader(bytes)) |header| {
        try expectDdsHeader(bytes, header);
    } else |_| {}
}

fn fuzzContainerHeader(_: void, smith: *std.testing.Smith) !void {
    if (smith.in) |in| {
        try checkContainer(in);
        return;
    }
    // Long enough for a two-level 8×8 file, short enough that a run stays on
    // the header and the data-format descriptor.
    var buf: [512]u8 = undefined;
    smith.bytes(&buf);
    try checkContainer(&buf);
}

test "fuzz: a DDS or KTX2 header parses or is refused" {
    var pixels: [64]u8 = @splat(0xA5);
    var small: [16]u8 = @splat(0x5A);
    const block4 = [_]Level{.{ .width = 4, .height = 4, .blocks = pixels[0..16] }};
    const bc1 = [_]Level{.{ .width = 4, .height = 4, .blocks = pixels[0..8] }};
    const mips = [_]Level{
        .{ .width = 8, .height = 8, .blocks = pixels[0..] },
        .{ .width = 4, .height = 4, .blocks = small[0..] },
    };

    var storage: [8][512]u8 = undefined;
    const ktx_bc7 = try writeKtxSample(&storage[0], .bc7, false, &block4);
    const ktx_bc1 = try writeKtxSample(&storage[1], .bc1, true, &bc1);
    const ktx_bc5 = try writeKtxSample(&storage[2], .bc5, false, &block4);
    const ktx_mips = try writeKtxSample(&storage[3], .bc7, true, &mips);
    const dds_bc7 = try writeDdsSample(&storage[4], .bc7, false, &block4);
    const dds_mips = try writeDdsSample(&storage[5], .bc3, false, &mips);

    @memcpy(storage[6][0..ktx_bc7.len], ktx_bc7);
    std.mem.writeInt(u32, storage[6][20..24], 0, .little);
    const ktx_zero_width = storage[6][0..ktx_bc7.len];

    const corpus = [_][]const u8{
        ktx_bc7,
        ktx_bc1,
        ktx_bc5,
        ktx_mips,
        dds_bc7,
        dds_mips,
        ktx_zero_width,
        ktx_bc7[0..12],
        dds_bc7[0..8],
    };
    try std.testing.fuzz({}, fuzzContainerHeader, .{ .corpus = &corpus });
}

/// One fuzz input: a file this writer emits, with mutations the fuzzer
/// chooses — a byte, a 32-bit field such as an offset or a dimension, a cut.
/// A header that parses must name the file's own fields, and every span it
/// returns must lie inside the file. A trap or an out-of-bounds read fails.
fn fuzzParse(_: void, smith: *std.testing.Smith) !void {
    const bc7_blocks: [64]u8 = @splat(0xAA);
    const bc1_blocks: [8]u8 = @splat(0x11);
    const which = smith.index(2);

    var file: [256]u8 = undefined;
    var writer = std.Io.Writer.fixed(&file);
    if (which == 0) {
        const levels = [_]Level{.{ .width = 8, .height = 8, .blocks = &bc7_blocks }};
        try write(&writer, .bc7, 8, 8, false, &levels);
    } else {
        const levels = [_]Level{.{ .width = 4, .height = 4, .blocks = &bc1_blocks }};
        try write(&writer, .bc1, 4, 4, false, &levels);
    }
    var len = writer.end;

    while (!smith.eos()) {
        switch (smith.valueRangeAtMost(u8, 0, 2)) {
            0 => file[smith.index(len)] = smith.value(u8),
            1 => {
                const at = smith.index(len);
                const field = std.mem.toBytes(smith.value(u32));
                const n = @min(@as(usize, 4), len - at);
                @memcpy(file[at..][0..n], field[0..n]);
            },
            else => len = 1 + smith.index(len),
        }
    }

    const header = parseHeader(file[0..len]) catch return;
    try expectParsedHeader(file[0..len], header);
}

/// The header is the file's fields, not a value the parser invented, and the
/// DFD it points at has the shape of the format it names.
fn expectParsedHeader(file: []const u8, header: Header) !void {
    try std.testing.expect(file.len >= header_size);
    try std.testing.expectEqual(std.mem.readInt(u32, file[12..16], .little), header.vk_format);
    try std.testing.expectEqual(@as(usize, std.mem.readInt(u32, file[20..24], .little)), header.width);
    try std.testing.expectEqual(@as(usize, std.mem.readInt(u32, file[24..28], .little)), header.height);
    try std.testing.expectEqual(@as(usize, std.mem.readInt(u32, file[40..44], .little)), header.level_count);
    try std.testing.expectEqual(@as(usize, std.mem.readInt(u32, file[48..52], .little)), header.dfd_offset);
    try std.testing.expectEqual(@as(usize, std.mem.readInt(u32, file[52..56], .little)), header.dfd_length);

    try std.testing.expect(header.width > 0 and header.width <= texture.max_dimension);
    try std.testing.expect(header.height > 0 and header.height <= texture.max_dimension);
    try std.testing.expect(header.level_count > 0);
    try std.testing.expect(header.level_count <= texture.levelsFromDimensions(header.width, header.height));
    const index_end = header_size + level_index_size * header.level_count;
    try std.testing.expect(header.dfd_offset >= index_end);
    const dfd_end = std.math.add(usize, header.dfd_offset, header.dfd_length) catch return error.Overflow;
    try std.testing.expect(dfd_end <= file.len);
    try std.testing.expect(header.base_data >= dfd_end and header.base_data <= file.len);

    const resolved = resolveVkFormat(header.vk_format) orelse return error.Unsupported;
    try std.testing.expectEqual(dfdLength(resolved.format), header.dfd_length);
    try std.testing.expectEqual(header.dfd_length, @as(usize, std.mem.readInt(u32, file[header.dfd_offset..][0..4], .little)));
    const expected = buildDfd(resolved.format, resolved.srgb);
    try std.testing.expectEqualSlices(u8, &dfdShape(&expected), &dfdShape(file[header.dfd_offset..]));
}

test "fuzz: a mutated KTX2 header parses or errors, and a parse matches the file" {
    try std.testing.fuzz({}, fuzzParse, .{
        .corpus = &.{
            // The BC1 seed, unmutated: eos on the first choice.
            "\x01\x00\x00\x00\x00\x00\x00\x00\x01",
            // The BC7 seed, cut down to one byte.
            "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01",
        },
    });
}
