//! DDS writer and header parser with a DX10 header.
//!
//! Every format is written with the DX10 header, per
//! docs/decisions/0004-tool-inputs-containers.md. Level 0 comes first, then
//! each smaller level, all row-major over the block grid.
//!
//! New code, MIT: see LICENSE.

const std = @import("std");

pub const Format = enum {
    /// BC1 with no alpha; Vulkan BC1_RGB.
    bc1,
    /// BC1 with punch-through alpha; Vulkan BC1_RGBA. DDS uses the same DXGI
    /// value as bc1.
    bc1_rgba,
    bc3,
    bc4,
    bc5,
    bc7,
};

pub const Level = struct {
    width: usize,
    height: usize,
    /// `ceil(width/4) * ceil(height/4) * blockBytes(format)` bytes.
    blocks: []const u8,
};

pub const Header = struct {
    width: usize,
    height: usize,
    mip_count: usize,
    dxgi_format: u32,
    data_offset: usize,
};

pub const data_offset = 148;

pub fn dxgiFormat(format: Format, srgb: bool) u32 {
    return switch (format) {
        .bc1, .bc1_rgba => if (srgb) 72 else 71, // BC1_UNORM_SRGB / BC1_UNORM
        .bc3 => if (srgb) 78 else 77, // BC3_UNORM_SRGB / BC3_UNORM
        .bc4 => 80, // BC4_UNORM; no sRGB variant
        .bc5 => 83, // BC5_UNORM
        .bc7 => if (srgb) 99 else 98, // BC7_UNORM_SRGB / BC7_UNORM
    };
}

pub fn blockBytes(format: Format) usize {
    return switch (format) {
        .bc1, .bc1_rgba, .bc4 => 8,
        .bc3, .bc5, .bc7 => 16,
    };
}

/// The byte size of one level: its block count times the block size.
///
/// A raw helper: the multiplication is unchecked, so callers must keep both
/// dimensions at or below `max_dimension`, which bounds the product well below
/// the 64-bit range. `validateChain` enforces that bound, and
/// `linearSizeFits` reports whether the result is representable in the DDS
/// header.
pub fn levelSize(format: Format, width: usize, height: usize) usize {
    std.debug.assert(width <= max_dimension and height <= max_dimension);
    return ((width + 3) / 4) * ((height + 3) / 4) * blockBytes(format);
}

/// The largest width or height `validateChain` accepts, in texels. A square
/// BC7 image at this bound is 2^48 bytes, so the limit is on each axis rather
/// than on a size anyone encodes.
pub const max_dimension: usize = 1 << 24;

/// Whether a level's payload fits `dwPitchOrLinearSize`, which is a u32. The
/// DDS header cannot describe a larger level, so the writer must refuse it
/// before writing anything. KTX2 has 64-bit level sizes and needs no such
/// check.
pub fn linearSizeFits(format: Format, width: usize, height: usize) bool {
    if (width == 0 or height == 0 or width > max_dimension or height > max_dimension) return false;
    return levelSize(format, width, height) <= std.math.maxInt(u32);
}

/// Check that a level list is a valid mip chain for `format`: every level has
/// positive dimensions and a payload of exactly its block count, and each
/// level after the first is half the previous size (rounded down, never below
/// 1). A chain may stop before 1x1.
pub fn validateChain(format: Format, levels: []const Level) !void {
    if (levels.len == 0) return error.NoLevels;
    var prev_w: usize = 0;
    var prev_h: usize = 0;
    for (levels, 0..) |level, i| {
        if (level.width == 0 or level.height == 0) return error.BadDimensions;
        if (level.width > max_dimension or level.height > max_dimension) return error.BadDimensions;
        if (level.blocks.len != levelSize(format, level.width, level.height)) return error.LengthMismatch;
        if (i != 0) {
            if (prev_w == 1 and prev_h == 1) return error.BadMipChain;
            const want_w = @max(@as(usize, 1), prev_w / 2);
            const want_h = @max(@as(usize, 1), prev_h / 2);
            if (level.width != want_w or level.height != want_h) return error.BadMipChain;
        }
        prev_w = level.width;
        prev_h = level.height;
    }
}

/// Write a complete DDS file: the 148-byte DX10 header, then each level.
pub fn write(
    writer: *std.Io.Writer,
    format: Format,
    width: usize,
    height: usize,
    srgb: bool,
    levels: []const Level,
) !void {
    try validateChain(format, levels);
    if (levels[0].width != width or levels[0].height != height) return error.LengthMismatch;
    // dwPitchOrLinearSize is 32 bits; a larger level has no valid header.
    if (!linearSizeFits(format, width, height)) return error.LevelTooLarge;

    var header: [data_offset]u8 = @splat(0);

    @memcpy(header[0..4], "DDS ");
    std.mem.writeInt(u32, header[4..8], 124, .little); // dwSize
    // DDSD_CAPS | DDSD_HEIGHT | DDSD_WIDTH | DDSD_PIXELFORMAT | MIPMAPCOUNT | LINEARSIZE
    std.mem.writeInt(u32, header[8..12], 0x1 | 0x2 | 0x4 | 0x1000 | 0x20000 | 0x80000, .little);
    std.mem.writeInt(u32, header[12..16], @intCast(height), .little);
    std.mem.writeInt(u32, header[16..20], @intCast(width), .little);
    std.mem.writeInt(u32, header[20..24], @intCast(levelSize(format, width, height)), .little);
    std.mem.writeInt(u32, header[24..28], 0, .little); // depth
    std.mem.writeInt(u32, header[28..32], @intCast(levels.len), .little);

    // DDS_PIXELFORMAT at offset 76.
    std.mem.writeInt(u32, header[76..80], 32, .little); // dwSize
    std.mem.writeInt(u32, header[80..84], 0x4, .little); // DDPF_FOURCC
    @memcpy(header[84..88], "DX10");

    var caps: u32 = 0x1000; // DDSCAPS_TEXTURE
    if (levels.len > 1) caps |= 0x8 | 0x400000; // COMPLEX | MIPMAP
    std.mem.writeInt(u32, header[108..112], caps, .little);

    // DDS_HEADER_DXT10 at offset 128.
    std.mem.writeInt(u32, header[128..132], dxgiFormat(format, srgb), .little);
    std.mem.writeInt(u32, header[132..136], 3, .little); // D3D10_RESOURCE_DIMENSION_TEXTURE2D
    std.mem.writeInt(u32, header[136..140], 0, .little); // miscFlag
    std.mem.writeInt(u32, header[140..144], 1, .little); // arraySize
    std.mem.writeInt(u32, header[144..148], 0, .little); // miscFlags2

    try writer.writeAll(&header);
    for (levels) |level| try writer.writeAll(level.blocks);
}

/// Parse the header this writer emits. Used by the tests and by callers that
/// read the tool's output back. The header is checked for the fields a reader
/// would otherwise trust: the file and pixel-format structure sizes, the DX10
/// fourCC, a known DXGI format, positive dimensions, a level count a chain can
/// have, a 2D texture with one array slice, no cube map, and a linear size
/// that is the first level's own byte count.
pub fn parseHeader(bytes: []const u8) !Header {
    if (bytes.len < data_offset) return error.Truncated;
    if (!std.mem.eql(u8, bytes[0..4], "DDS ")) return error.NotDds;
    if (std.mem.readInt(u32, bytes[4..8], .little) != 124) return error.BadHeader;
    if (!std.mem.eql(u8, bytes[84..88], "DX10")) return error.Unsupported;
    // DDS_PIXELFORMAT is 32 bytes in every header version that has a DX10
    // extension.
    if (std.mem.readInt(u32, bytes[76..80], .little) != 32) return error.BadHeader;

    const width = std.mem.readInt(u32, bytes[16..20], .little);
    const height = std.mem.readInt(u32, bytes[12..16], .little);
    const mip_count = std.mem.readInt(u32, bytes[28..32], .little);
    const dxgi_format = std.mem.readInt(u32, bytes[128..132], .little);
    const dimension = std.mem.readInt(u32, bytes[132..136], .little);
    const misc_flag = std.mem.readInt(u32, bytes[136..140], .little);
    const array_size = std.mem.readInt(u32, bytes[140..144], .little);
    const linear_size = std.mem.readInt(u32, bytes[20..24], .little);

    if (width == 0 or height == 0 or width > max_dimension or height > max_dimension) return error.BadDimensions;
    if (mip_count == 0 or mip_count > max_levels) return error.BadMipCount;
    // A file cannot claim more levels than its base dimensions can halve to.
    if (mip_count > levelsFromDimensions(width, height)) return error.BadMipCount;
    const format = fromDxgiFormat(dxgi_format) orelse return error.Unsupported;
    const depth = std.mem.readInt(u32, bytes[24..28], .little);
    if (dimension != 3) return error.Unsupported; // TEXTURE2D
    if (array_size != 1) return error.Unsupported;
    if (depth != 0) return error.Unsupported; // not a volume texture
    // D3D10_RESOURCE_MISC_TEXTURECUBE: one face can be a cube face, but the
    // header claims a single 2D surface, and a cube map's levels are six.
    if (misc_flag & 0x4 != 0) return error.Unsupported;
    // dwPitchOrLinearSize is the first level's payload for a block-compressed
    // texture, which is what every format here is.
    if (linear_size != levelSize(format, width, height)) return error.BadHeader;

    return .{
        .width = width,
        .height = height,
        .mip_count = mip_count,
        .dxgi_format = dxgi_format,
        .data_offset = data_offset,
    };
}

/// The most levels a chain from a dimension of 2^24 can have.
const max_levels = 25;

/// The levels a full chain from these dimensions has: the larger axis halved
/// down to 1.
pub fn levelsFromDimensions(width: usize, height: usize) usize {
    var largest = @max(width, height);
    var count: usize = 1;
    while (largest > 1) : (count += 1) largest /= 2;
    return count;
}

/// The block format a DXGI identifier names. BC1_RGBA shares BC1's identifiers,
/// but both store the same 8-byte block, which is all a reader of this header
/// needs; BC4 and BC5 have no sRGB form.
fn fromDxgiFormat(value: u32) ?Format {
    return switch (value) {
        71, 72 => .bc1,
        77, 78 => .bc3,
        80 => .bc4,
        83 => .bc5,
        98, 99 => .bc7,
        else => null,
    };
}

test "the header parser rejects fields a reader would trust" {
    var level0: [64]u8 = @splat(0xAA);
    const levels = [_]Level{.{ .width = 8, .height = 8, .blocks = &level0 }};

    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    try write(&out.writer, .bc7, 8, 8, false, &levels);
    const good = out.written();
    try std.testing.expectEqual(@as(u32, 98), (try parseHeader(good)).dxgi_format);

    var bytes: [data_offset]u8 = undefined;
    @memcpy(&bytes, good[0..data_offset]);

    @memcpy(bytes[16..20], &[_]u8{ 0, 0, 0, 0 }); // width 0
    try std.testing.expectError(error.BadDimensions, parseHeader(&bytes));
    @memcpy(&bytes, good[0..data_offset]);

    std.mem.writeInt(u32, bytes[16..20], (1 << 24) + 1, .little); // width past the bound
    try std.testing.expectError(error.BadDimensions, parseHeader(&bytes));
    @memcpy(&bytes, good[0..data_offset]);

    @memcpy(bytes[28..32], &[_]u8{ 0, 0, 0, 0 }); // no levels
    try std.testing.expectError(error.BadMipCount, parseHeader(&bytes));
    @memcpy(bytes[28..32], &[_]u8{ 26, 0, 0, 0 });
    try std.testing.expectError(error.BadMipCount, parseHeader(&bytes));
    @memcpy(&bytes, good[0..data_offset]);

    // More levels than an 8x8 base can halve to: four is the full chain.
    @memcpy(bytes[28..32], &[_]u8{ 5, 0, 0, 0 });
    try std.testing.expectError(error.BadMipCount, parseHeader(&bytes));
    @memcpy(bytes[28..32], &[_]u8{ 4, 0, 0, 0 });
    try std.testing.expectEqual(@as(u32, 4), (try parseHeader(&bytes)).mip_count);
    @memcpy(&bytes, good[0..data_offset]);

    @memcpy(bytes[128..132], &[_]u8{ 0, 0, 0, 0 }); // unknown DXGI format
    try std.testing.expectError(error.Unsupported, parseHeader(&bytes));
    @memcpy(&bytes, good[0..data_offset]);

    @memcpy(bytes[132..136], &[_]u8{ 2, 0, 0, 0 }); // not a 2D texture
    try std.testing.expectError(error.Unsupported, parseHeader(&bytes));
    @memcpy(&bytes, good[0..data_offset]);

    @memcpy(bytes[140..144], &[_]u8{ 2, 0, 0, 0 }); // two array slices
    try std.testing.expectError(error.Unsupported, parseHeader(&bytes));
    @memcpy(&bytes, good[0..data_offset]);

    @memcpy(bytes[24..28], &[_]u8{ 4, 0, 0, 0 }); // a volume texture
    try std.testing.expectError(error.Unsupported, parseHeader(&bytes));
    @memcpy(&bytes, good[0..data_offset]);

    // DDS_PIXELFORMAT's own size is part of the header's structure.
    std.mem.writeInt(u32, bytes[76..80], 24, .little);
    try std.testing.expectError(error.BadHeader, parseHeader(&bytes));
    @memcpy(&bytes, good[0..data_offset]);

    // D3D10_RESOURCE_MISC_TEXTURECUBE: six faces, not the single surface the
    // rest of the header describes.
    std.mem.writeInt(u32, bytes[136..140], 0x4, .little);
    try std.testing.expectError(error.Unsupported, parseHeader(&bytes));
    @memcpy(&bytes, good[0..data_offset]);

    // dwPitchOrLinearSize is the first level's byte count: 4x4 blocks of 16.
    @memcpy(bytes[20..24], &[_]u8{ 65, 0, 0, 0 });
    try std.testing.expectError(error.BadHeader, parseHeader(&bytes));
    @memcpy(bytes[20..24], &[_]u8{ 128, 0, 0, 0 });
    try std.testing.expectError(error.BadHeader, parseHeader(&bytes));
    @memcpy(&bytes, good[0..data_offset]);
}

test "the header carries size, format and mip count" {
    var level0: [64]u8 = @splat(0xAA);
    var level1: [16]u8 = @splat(0xBB);
    const levels = [_]Level{
        .{ .width = 8, .height = 8, .blocks = &level0 },
        .{ .width = 4, .height = 4, .blocks = &level1 },
    };

    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();
    try write(&out.writer, .bc7, 8, 8, false, &levels);
    const bytes = out.written();

    try std.testing.expectEqual(@as(usize, data_offset + 80), bytes.len);
    const header = try parseHeader(bytes);
    try std.testing.expectEqual(@as(usize, 8), header.width);
    try std.testing.expectEqual(@as(usize, 8), header.height);
    try std.testing.expectEqual(@as(usize, 2), header.mip_count);
    try std.testing.expectEqual(@as(u32, 98), header.dxgi_format);
    try std.testing.expectEqual(@as(u32, 4 * 16), std.mem.readInt(u32, bytes[20..24], .little));
    // The levels are uniform, so the first byte of each would match even if
    // the rest of the level was left zero.
    try std.testing.expectEqualSlices(u8, &level0, bytes[data_offset..][0..level0.len]);
    try std.testing.expectEqualSlices(u8, &level1, bytes[data_offset + level0.len ..][0..level1.len]);
}

test "every format has its DXGI values" {
    try std.testing.expectEqual(@as(u32, 71), dxgiFormat(.bc1, false));
    try std.testing.expectEqual(@as(u32, 72), dxgiFormat(.bc1, true));
    try std.testing.expectEqual(@as(u32, 71), dxgiFormat(.bc1_rgba, false));
    try std.testing.expectEqual(@as(u32, 77), dxgiFormat(.bc3, false));
    try std.testing.expectEqual(@as(u32, 78), dxgiFormat(.bc3, true));
    try std.testing.expectEqual(@as(u32, 80), dxgiFormat(.bc4, true));
    try std.testing.expectEqual(@as(u32, 83), dxgiFormat(.bc5, true));
    try std.testing.expectEqual(@as(u32, 98), dxgiFormat(.bc7, false));
    try std.testing.expectEqual(@as(u32, 99), dxgiFormat(.bc7, true));
}

test "invalid mip chains are rejected before writing" {
    var block: [64]u8 = @splat(0);
    const same_size = [_]Level{
        .{ .width = 8, .height = 8, .blocks = &block },
        .{ .width = 8, .height = 8, .blocks = &block },
    };
    try std.testing.expectError(error.BadMipChain, validateChain(.bc7, &same_size));

    var small: [16]u8 = @splat(0);
    const skipped = [_]Level{
        .{ .width = 8, .height = 8, .blocks = &block },
        .{ .width = 2, .height = 2, .blocks = &small },
    };
    try std.testing.expectError(error.BadMipChain, validateChain(.bc7, &skipped));

    const zero = [_]Level{.{ .width = 0, .height = 4, .blocks = &block }};
    try std.testing.expectError(error.BadDimensions, validateChain(.bc7, &zero));

    const short = [_]Level{.{ .width = 8, .height = 8, .blocks = block[0..32] }};
    try std.testing.expectError(error.LengthMismatch, validateChain(.bc7, &short));

    const extra_after_one = [_]Level{
        .{ .width = 1, .height = 1, .blocks = &small },
        .{ .width = 1, .height = 1, .blocks = &small },
    };
    try std.testing.expectError(error.BadMipChain, validateChain(.bc7, &extra_after_one));

    const good = [_]Level{
        .{ .width = 8, .height = 8, .blocks = &block },
        .{ .width = 4, .height = 4, .blocks = &small },
        .{ .width = 2, .height = 2, .blocks = &small },
    };
    try validateChain(.bc7, &good);
}

test "the writer rejects a chain it cannot describe" {
    var block: [64]u8 = @splat(0xAA);
    const levels = [_]Level{.{ .width = 8, .height = 8, .blocks = &block }};

    var out = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer out.deinit();

    // The declared size must be the chain's own first level.
    try std.testing.expectError(error.LengthMismatch, write(&out.writer, .bc7, 4, 4, false, &levels));
    try std.testing.expectError(error.NoLevels, write(&out.writer, .bc7, 8, 8, false, &.{}));
}

test "the DDS linear size must fit its 32-bit header field" {
    // A BC7 level of 65536x65536 is exactly 2^32 bytes, one more than the
    // header can describe; the same grid at BC1's 8 bytes per block fits.
    try std.testing.expect(!linearSizeFits(.bc7, 65536, 65536));
    try std.testing.expect(linearSizeFits(.bc1, 65536, 65536));
    try std.testing.expect(!linearSizeFits(.bc1, 131072, 65536));
    try std.testing.expect(linearSizeFits(.bc7, 32768, 32768));
    try std.testing.expect(linearSizeFits(.bc7, 1, 1));

    // Zero and out-of-range dimensions have no representable size either.
    try std.testing.expect(!linearSizeFits(.bc7, 0, 4));
    try std.testing.expect(!linearSizeFits(.bc7, max_dimension + 1, 4));

    // The size itself is the block count times the block size.
    try std.testing.expectEqual(@as(usize, 16384 * 16384 * 16), levelSize(.bc7, 65536, 65536));
}
