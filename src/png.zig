//! PNG reader and RGBA writer for the command-line tool.
//!
//! Reads every standard PNG colour type at the depths the specification
//! allows: grey at 1, 2, 4, 8 or 16 bits, truecolour and the two alpha types
//! at 8 or 16, and palette at 1, 2, 4 or 8. Files may be non-interlaced or
//! Adam7. The result is RGBA8, row-major, top row first.
//! 16-bit samples are reduced to 8 bits with rounding; sub-8-bit samples are
//! scaled to the full 0..255 range.
//!
//! Writes 8-bit RGBA with filter-0 rows in consecutive IDAT chunks of at most
//! 1 MiB each, for `--unpack`. PNG is the only
//! input format, per docs/decisions/0004-tool-inputs-containers.md. Both
//! directions are new Zig code, MIT: see LICENSE; lodepng is not ported.

const std = @import("std");
const image = @import("image.zig");

pub const Rgba8 = image.Rgba8;

pub const DecodedImage = struct {
    width: usize,
    height: usize,
    pixels: []Rgba8,
    /// True when the PNG carries alpha (colour types 4 and 6, or a tRNS
    /// chunk), even if every alpha value happens to be 255.
    has_alpha: bool,

    pub fn deinit(self: DecodedImage, allocator: std.mem.Allocator) void {
        allocator.free(self.pixels);
    }
};

const ColorType = enum(u8) {
    grey = 0,
    rgb = 2,
    palette = 3,
    grey_alpha = 4,
    rgba = 6,
};

/// Texels `decode` will allocate. 2^30 RGBA8 texels are 4 GiB, a 32768x32768
/// texture. A larger count is `OutOfMemory` before the buffer exists. The
/// expansion check only verifies that the IDAT is large enough to hold the
/// scanlines. A valid stream can still expand to more than this cap.
const max_pixel_count: usize = 1 << 30;

// A deflate match emits at most 258 bytes using at least one bit each for
// its length and distance codes. Literals and stored bytes expand less.
const max_deflate_expansion: usize = 1032;

fn channels(color_type: ColorType) usize {
    return switch (color_type) {
        .grey, .palette => 1,
        .rgb => 3,
        .grey_alpha => 2,
        .rgba => 4,
    };
}

fn validDepth(color_type: ColorType, depth: u8) bool {
    return switch (color_type) {
        .grey => depth == 1 or depth == 2 or depth == 4 or depth == 8 or depth == 16,
        .rgb, .grey_alpha, .rgba => depth == 8 or depth == 16,
        .palette => depth == 1 or depth == 2 or depth == 4 or depth == 8,
    };
}

fn rowBytes(width: usize, color_type: ColorType, depth: u8) usize {
    return (width * channels(color_type) * depth + 7) / 8;
}

fn filterUnit(color_type: ColorType, depth: u8) usize {
    return @max(1, (channels(color_type) * depth) / 8);
}

fn readBe32(bytes: []const u8) u32 {
    return std.mem.readInt(u32, bytes[0..4], .big);
}

const Adam7 = struct {
    x0: usize,
    y0: usize,
    dx: usize,
    dy: usize,
};

const adam7 = [7]Adam7{
    .{ .x0 = 0, .y0 = 0, .dx = 8, .dy = 8 },
    .{ .x0 = 4, .y0 = 0, .dx = 8, .dy = 8 },
    .{ .x0 = 0, .y0 = 4, .dx = 4, .dy = 8 },
    .{ .x0 = 2, .y0 = 0, .dx = 4, .dy = 4 },
    .{ .x0 = 0, .y0 = 2, .dx = 2, .dy = 4 },
    .{ .x0 = 1, .y0 = 0, .dx = 2, .dy = 2 },
    .{ .x0 = 0, .y0 = 1, .dx = 1, .dy = 2 },
};

fn passSize(total: usize, start: usize, step: usize) usize {
    if (total <= start) return 0;
    return (total - start + step - 1) / step;
}

fn expectedRawSize(width: usize, height: usize, color_type: ColorType, depth: u8, interlaced: bool) usize {
    if (!interlaced) {
        return height * (1 + rowBytes(width, color_type, depth));
    }
    var total: usize = 0;
    for (adam7) |pass| {
        const pw = passSize(width, pass.x0, pass.dx);
        const ph = passSize(height, pass.y0, pass.dy);
        if (pw == 0 or ph == 0) continue;
        total += ph * (1 + rowBytes(pw, color_type, depth));
    }
    return total;
}

fn paeth(a: u8, b: u8, c: u8) u8 {
    const ai: i32 = a;
    const bi: i32 = b;
    const ci: i32 = c;
    const p = ai + bi - ci;
    const pa = @abs(p - ai);
    const pb = @abs(p - bi);
    const pc = @abs(p - ci);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

fn unfilter(filter: u8, row: []u8, prev: []const u8, bpp: usize) !void {
    switch (filter) {
        0 => {},
        1 => {
            var i: usize = bpp;
            while (i < row.len) : (i += 1) row[i] +%= row[i - bpp];
        },
        2 => {
            for (row, prev) |*v, p| v.* +%= p;
        },
        3 => {
            var i: usize = 0;
            while (i < row.len) : (i += 1) {
                const left: u16 = if (i >= bpp) row[i - bpp] else 0;
                const up: u16 = prev[i];
                row[i] +%= @intCast((left + up) / 2);
            }
        },
        4 => {
            var i: usize = 0;
            while (i < row.len) : (i += 1) {
                const left: u8 = if (i >= bpp) row[i - bpp] else 0;
                const up: u8 = prev[i];
                const up_left: u8 = if (i >= bpp) prev[i - bpp] else 0;
                row[i] +%= paeth(left, up, up_left);
            }
        },
        else => return error.InvalidFilter,
    }
}

fn scaleSample(raw: u32, depth: u8) u8 {
    return switch (depth) {
        1 => @intCast(raw * 255),
        2 => @intCast(raw * 85),
        4 => @intCast(raw * 17),
        8 => @intCast(raw),
        16 => @intCast((raw + 128) / 257),
        else => unreachable,
    };
}

fn sampleAt(row: []const u8, index: usize, depth: u8) u32 {
    return switch (depth) {
        8 => row[index],
        16 => std.mem.readInt(u16, row[index * 2 ..][0..2], .big),
        else => blk: {
            const bit = index * depth;
            const byte = row[bit / 8];
            const shift: u3 = @intCast(8 - depth - (bit % 8));
            break :blk (byte >> shift) & ((@as(u8, 1) << @intCast(depth)) - 1);
        },
    };
}

fn readInflated(reader: *std.Io.Reader, dest: []u8) error{InvalidData}!void {
    // A short or corrupt zlib stream is the same refusal as an inflated
    // buffer whose length is not the image's row layout.
    reader.readSliceAll(dest) catch return error.InvalidData;
}

fn decodePass(
    reader: *std.Io.Reader,
    checksum: *std.hash.Adler32,
    remaining: *usize,
    row_storage: []u8,
    prev: []u8,
    width: usize,
    height: usize,
    color_type: ColorType,
    depth: u8,
    pass: Adam7,
    palette: []const [3]u8,
    palette_len: usize,
    trns: []const u8,
    pixels: []Rgba8,
    out_width: usize,
) !void {
    const rb = rowBytes(width, color_type, depth);
    const bpp = filterUnit(color_type, depth);
    // Unreachable while `expectedRawSize` and this walk agree on the pass
    // geometry; kept so a future change to either says so with a name
    // rather than reading past the inflated stream. `docs/contracts/png-input.md`
    // lists it as that.
    if (rb > prev.len or 1 + rb > row_storage.len) return error.TruncatedData;

    const prior = prev[0..rb];
    @memset(prior, 0);

    const transparent_color: ?[3]u16 = switch (color_type) {
        .grey => if (trns.len >= 2) .{ std.mem.readInt(u16, trns[0..2], .big), 0, 0 } else null,
        .rgb => if (trns.len >= 6) .{
            std.mem.readInt(u16, trns[0..2], .big),
            std.mem.readInt(u16, trns[2..4], .big),
            std.mem.readInt(u16, trns[4..6], .big),
        } else null,
        else => null,
    };

    var j: usize = 0;
    while (j < height) : (j += 1) {
        const need = 1 + rb;
        if (need > remaining.*) return error.TruncatedData;
        const scanline = row_storage[0..need];
        try readInflated(reader, scanline);
        checksum.update(scanline);
        remaining.* -= need;
        const filter = row_storage[0];
        const row = row_storage[1..][0..rb];
        try unfilter(filter, row, prior, bpp);

        for (0..width) |x| {
            const px = pass.x0 + x * pass.dx;
            const py = pass.y0 + j * pass.dy;
            pixels[py * out_width + px] = try decodePixel(row, x, color_type, depth, palette, palette_len, trns, transparent_color);
        }
        @memcpy(prior, row);
    }
}

fn decodePixel(
    row: []const u8,
    x: usize,
    color_type: ColorType,
    depth: u8,
    palette: []const [3]u8,
    palette_len: usize,
    trns: []const u8,
    transparent_color: ?[3]u16,
) !Rgba8 {
    switch (color_type) {
        .grey => {
            const raw = sampleAt(row, x, depth);
            const g = scaleSample(raw, depth);
            var alpha: u8 = 255;
            if (transparent_color) |key| {
                if (raw == key[0]) alpha = 0;
            }
            return .{ g, g, g, alpha };
        },
        .rgb => {
            const raw_r = sampleAt(row, x * 3 + 0, depth);
            const raw_g = sampleAt(row, x * 3 + 1, depth);
            const raw_b = sampleAt(row, x * 3 + 2, depth);
            var alpha: u8 = 255;
            if (transparent_color) |key| {
                if (raw_r == key[0] and raw_g == key[1] and raw_b == key[2]) alpha = 0;
            }
            return .{
                scaleSample(raw_r, depth),
                scaleSample(raw_g, depth),
                scaleSample(raw_b, depth),
                alpha,
            };
        },
        .palette => {
            const index: usize = @intCast(sampleAt(row, x, depth));
            if (index >= palette_len) return error.BadPalette;
            const entry = palette[index];
            const alpha: u8 = if (index < trns.len) trns[index] else 255;
            return .{ entry[0], entry[1], entry[2], alpha };
        },
        .grey_alpha => {
            const g = scaleSample(sampleAt(row, x * 2 + 0, depth), depth);
            const a = scaleSample(sampleAt(row, x * 2 + 1, depth), depth);
            return .{ g, g, g, a };
        },
        .rgba => {
            return .{
                scaleSample(sampleAt(row, x * 4 + 0, depth), depth),
                scaleSample(sampleAt(row, x * 4 + 1, depth), depth),
                scaleSample(sampleAt(row, x * 4 + 2, depth), depth),
                scaleSample(sampleAt(row, x * 4 + 3, depth), depth),
            };
        },
    }
}

/// A chunk type is four ASCII letters, and the third byte's reserved bit must
/// be clear (the letter uppercase), so a file cannot smuggle in a name that a
/// later PNG revision would give meaning. Ancillary chunks that pass this test
/// are skipped; their payloads are not interpreted.
fn validChunkType(name: []const u8) bool {
    if (name.len != 4) return false;
    for (name) |c| {
        if (!std.ascii.isAlphabetic(c)) return false;
    }
    return (name[2] & 0x20) == 0;
}

/// Join the payloads of a validated run of consecutive IDAT chunks.
fn joinIdat(allocator: std.mem.Allocator, chunks: []const u8, length: usize) ![]const u8 {
    if (chunks.len == 12 + length) return chunks[8..][0..length];

    const joined = try allocator.alloc(u8, length);
    var rest = chunks;
    var written: usize = 0;
    while (rest.len != 0) {
        const size = readBe32(rest);
        @memcpy(joined[written..][0..size], rest[8..][0..size]);
        written += size;
        rest = rest[12 + size ..];
    }
    return joined;
}

/// Decode a PNG file to RGBA8. Caller owns `DecodedImage.pixels`.
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) !DecodedImage {
    if (bytes.len < 8 or !std.mem.eql(u8, bytes[0..8], "\x89PNG\r\n\x1a\n")) return error.NotPng;

    var width: usize = 0;
    var height: usize = 0;
    var depth: u8 = 0;
    var color_type: ColorType = .grey;
    var interlaced = false;
    var have_header = false;
    var have_palette = false;
    var have_trns = false;
    var palette: [256][3]u8 = undefined;
    var palette_len: usize = 0;
    // Keep the IDAT concatenation, tRNS copy and scanline buffers in scratch
    // storage so they can all be released before returning the pixels, even
    // when the caller uses an arena.
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const temp = scratch.allocator();
    var trns: []const u8 = &.{};

    var idat_start: usize = 0;
    var idat_end: usize = 0;
    var idat_len: usize = 0;
    var seen_iend = false;
    var seen_idat = false;
    var idat_closed = false;

    var pos: usize = 8;
    while (pos + 12 <= bytes.len) {
        const length: usize = readBe32(bytes[pos..]);
        if (length > bytes.len - pos - 12) return error.TruncatedChunk;
        const chunk_type = bytes[pos + 4 .. pos + 8];
        const data = bytes[pos + 8 .. pos + 8 + length];
        const crc = readBe32(bytes[pos + 8 + length ..]);
        const actual_crc = std.hash.Crc32.hash(bytes[pos + 4 .. pos + 8 + length]);
        if (crc != actual_crc) return error.BadCrc;
        if (!validChunkType(chunk_type)) return error.BadChunkType;
        pos += 12 + length;

        if (std.mem.eql(u8, chunk_type, "IHDR")) {
            if (pos - 12 - length != 8) return error.BadHeader; // IHDR must be first
            if (have_header or data.len != 13) return error.BadHeader;
            have_header = true;
            width = readBe32(data[0..4]);
            height = readBe32(data[4..8]);
            if (width == 0 or height == 0) return error.BadHeader;
            if (width > 1 << 24 or height > 1 << 24) return error.BadHeader;
            depth = data[8];
            color_type = std.enums.fromInt(ColorType, data[9]) orelse return error.BadHeader;
            if (!validDepth(color_type, depth)) return error.BadHeader;
            if (data[10] != 0 or data[11] != 0) return error.Unsupported;
            if (data[12] > 1) return error.BadHeader;
            interlaced = data[12] == 1;
        } else if (!have_header) {
            return error.BadHeader;
        } else if (std.mem.eql(u8, chunk_type, "PLTE")) {
            if (seen_idat or have_palette or have_trns) return error.BadPalette;
            if (color_type == .grey or color_type == .grey_alpha) return error.BadPalette;
            if (data.len == 0 or data.len % 3 != 0 or data.len > 768) return error.BadPalette;
            const entries = data.len / 3;
            if (color_type == .palette and entries > (@as(usize, 1) << @intCast(depth))) return error.BadPalette;
            palette_len = entries;
            for (0..palette_len) |i| palette[i] = .{ data[i * 3], data[i * 3 + 1], data[i * 3 + 2] };
            have_palette = true;
        } else if (std.mem.eql(u8, chunk_type, "tRNS")) {
            if (seen_idat or have_trns) return error.BadTransparency;
            have_trns = true;
            switch (color_type) {
                .grey => {
                    if (data.len != 2) return error.BadTransparency;
                    const key = std.mem.readInt(u16, data[0..2], .big);
                    if (depth < 16 and key >= (@as(u32, 1) << @intCast(depth))) return error.BadTransparency;
                },
                .rgb => {
                    if (data.len != 6) return error.BadTransparency;
                    if (depth < 16) {
                        for (0..3) |i| {
                            const key = std.mem.readInt(u16, data[i * 2 ..][0..2], .big);
                            if (key >= (@as(u32, 1) << @intCast(depth))) return error.BadTransparency;
                        }
                    }
                },
                .palette => {
                    if (!have_palette or data.len == 0 or data.len > palette_len) return error.BadTransparency;
                },
                .grey_alpha, .rgba => return error.BadTransparency,
            }
            trns = try temp.dupe(u8, data);
        } else if (std.mem.eql(u8, chunk_type, "IDAT")) {
            if (idat_closed) return error.BadChunkOrder;
            if (!seen_idat) idat_start = pos - 12 - length;
            seen_idat = true;
            idat_end = pos;
            idat_len += length;
        } else if (std.mem.eql(u8, chunk_type, "IEND")) {
            if (length != 0) return error.BadChunk;
            seen_iend = true;
            if (pos != bytes.len) return error.TrailingData;
            break;
        } else {
            if (seen_idat) idat_closed = true;
            // The first byte's bit 5 is clear for critical chunks.
            if ((chunk_type[0] & 0x20) == 0) return error.UnknownCriticalChunk;
        }

        if (seen_idat and !std.mem.eql(u8, chunk_type, "IDAT")) idat_closed = true;
    }
    if (!have_header) return error.BadHeader;
    if (!seen_iend) return error.MissingChunk;
    if (color_type == .palette and !have_palette) return error.MissingChunk;
    if (color_type == .palette and palette_len > (@as(usize, 1) << @intCast(depth))) return error.BadPalette;
    if (idat_len == 0) return error.MissingChunk;

    // Reject an RGBA allocation larger than this IDAT could possibly fill.
    // Deflate expands by at most 1032:1. The densest row this reader turns
    // into RGBA is 1-bit grey, eight texels to a byte once the filter byte is
    // amortized, which is about 8256 texels per IDAT byte. 16384 is twice
    // that, so a stream zlib can produce still passes, and a header that
    // names a picture the IDAT cannot hold is refused here instead of
    // committing the buffer. An IDAT of 2^50 bytes or more makes that product
    // not fit in usize; the byte cap below still applies.
    const pixel_count = std.math.mul(usize, width, height) catch return error.BadHeader;
    const max_pixels = std.math.mul(usize, idat_len, 16384) catch std.math.maxInt(usize);
    if (pixel_count > max_pixels) return error.InvalidData;
    if (pixel_count > max_pixel_count) return error.OutOfMemory;

    // The pixel check allows for one-bit images. Check the actual scanline
    // layout before allocating, including the filter bytes and Adam7 passes.
    const expected = expectedRawSize(width, height, color_type, depth, interlaced);
    if (expected > idat_len *| max_deflate_expansion) return error.InvalidData;

    const compressed = try joinIdat(temp, bytes[idat_start..idat_end], idat_len);

    // The inflater checks CMF but ignores the flag byte. A zlib header must
    // be divisible by 31, and PNG does not allow a preset dictionary.
    if (compressed.len < 2 or std.mem.readInt(u16, compressed[0..2], .big) % 31 != 0 or
        compressed[1] & 0x20 != 0) return error.InvalidData;

    var input: std.Io.Reader = .fixed(compressed);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var decompress = std.compress.flate.Decompress.init(&input, .zlib, &window);
    var checksum: std.hash.Adler32 = .{};

    // Allocator.alloc and free can poison the full buffer in safety builds.
    // Leave untouched pages alone if inflation fails partway. Each pass
    // initializes its texels, and together the passes cover the whole image
    // before pixels are returned.
    const alignment: std.mem.Alignment = .of(Rgba8);
    const pixel_bytes_len = pixel_count * @sizeOf(Rgba8);
    const bytes_ptr = allocator.rawAlloc(pixel_bytes_len, alignment, @returnAddress()) orelse return error.OutOfMemory;
    errdefer allocator.rawFree(bytes_ptr[0..pixel_bytes_len], alignment, @returnAddress());
    const pixels = std.mem.bytesAsSlice(Rgba8, bytes_ptr[0..pixel_bytes_len]);

    // One scanline, not the inflated image. The row is discarded with
    // `scratch` before this returns, so a caller that keeps the pixels does
    // not also keep the filtered bytes.
    const max_rb = rowBytes(width, color_type, depth);
    const row_storage = try temp.alloc(u8, 1 + max_rb);
    const prev = try temp.alloc(u8, max_rb);
    var remaining: usize = expected;
    if (interlaced) {
        for (adam7) |pass| {
            const pw = passSize(width, pass.x0, pass.dx);
            const ph = passSize(height, pass.y0, pass.dy);
            if (pw == 0 or ph == 0) continue;
            try decodePass(&decompress.reader, &checksum, &remaining, row_storage, prev, pw, ph, color_type, depth, pass, palette[0..palette_len], palette_len, trns, pixels, width);
        }
    } else {
        try decodePass(&decompress.reader, &checksum, &remaining, row_storage, prev, width, height, color_type, depth, .{ .x0 = 0, .y0 = 0, .dx = 1, .dy = 1 }, palette[0..palette_len], palette_len, trns, pixels, width);
    }
    if (remaining != 0) return error.InvalidData;
    // The compressed datastream is the IDAT contents and nothing more, so the
    // stream must end where the chunks do: a byte left over means a second
    // stream or trailing data. Reading one more byte from the decompressor also
    // confirms the zlib footer was reached rather than the output merely
    // matching the expected size.
    if (decompress.reader.takeByte()) |_| {
        return error.InvalidData;
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => return error.InvalidData,
    }
    if (input.bufferedLen() != 0) return error.InvalidData;
    // The inflater reads the footer but leaves checksum validation to us.
    if (checksum.adler != decompress.container_metadata.zlib.adler) return error.InvalidData;

    const has_alpha = color_type == .grey_alpha or color_type == .rgba or trns.len != 0;
    return .{ .width = width, .height = height, .pixels = pixels, .has_alpha = has_alpha };
}

test "PNG fixtures decode to the expected RGBA8" {
    const allocator = std.testing.allocator;
    const cases = [_]struct {
        width: usize,
        height: usize,
        has_alpha: bool,
        png: []const u8,
        expected: []const u8,
    }{
        .{ .width = 5, .height = 4, .has_alpha = true, .png = @embedFile("png/fixtures/rgba8_5x4.png"), .expected = @embedFile("png/fixtures/rgba8_5x4.rgba") },
        .{ .width = 4, .height = 3, .has_alpha = false, .png = @embedFile("png/fixtures/rgb8_4x3.png"), .expected = @embedFile("png/fixtures/rgb8_4x3.rgba") },
        .{ .width = 5, .height = 3, .has_alpha = false, .png = @embedFile("png/fixtures/grey8_5x3.png"), .expected = @embedFile("png/fixtures/grey8_5x3.rgba") },
        .{ .width = 8, .height = 3, .has_alpha = false, .png = @embedFile("png/fixtures/grey1_8x3.png"), .expected = @embedFile("png/fixtures/grey1_8x3.rgba") },
        .{ .width = 4, .height = 2, .has_alpha = false, .png = @embedFile("png/fixtures/grey16_4x2.png"), .expected = @embedFile("png/fixtures/grey16_4x2.rgba") },
        .{ .width = 4, .height = 2, .has_alpha = true, .png = @embedFile("png/fixtures/grey8_trns_4x2.png"), .expected = @embedFile("png/fixtures/grey8_trns_4x2.rgba") },
        .{ .width = 3, .height = 2, .has_alpha = true, .png = @embedFile("png/fixtures/grey16_trns_3x2.png"), .expected = @embedFile("png/fixtures/grey16_trns_3x2.rgba") },
        .{ .width = 3, .height = 2, .has_alpha = true, .png = @embedFile("png/fixtures/rgb8_trns_3x2.png"), .expected = @embedFile("png/fixtures/rgb8_trns_3x2.rgba") },
        .{ .width = 4, .height = 3, .has_alpha = true, .png = @embedFile("png/fixtures/palette8_trns_4x3.png"), .expected = @embedFile("png/fixtures/palette8_trns_4x3.rgba") },
        .{ .width = 4, .height = 3, .has_alpha = true, .png = @embedFile("png/fixtures/greyalpha8_4x3.png"), .expected = @embedFile("png/fixtures/greyalpha8_4x3.rgba") },
        .{ .width = 3, .height = 2, .has_alpha = true, .png = @embedFile("png/fixtures/rgba16_3x2.png"), .expected = @embedFile("png/fixtures/rgba16_3x2.rgba") },
        .{ .width = 7, .height = 5, .has_alpha = false, .png = @embedFile("png/fixtures/rgb8_filters_7x5.png"), .expected = @embedFile("png/fixtures/rgb8_filters_7x5.rgba") },
        .{ .width = 8, .height = 3, .has_alpha = false, .png = @embedFile("png/fixtures/grey2_8x3.png"), .expected = @embedFile("png/fixtures/grey2_8x3.rgba") },
        .{ .width = 6, .height = 3, .has_alpha = false, .png = @embedFile("png/fixtures/palette2_6x3.png"), .expected = @embedFile("png/fixtures/palette2_6x3.rgba") },
        .{ .width = 4, .height = 3, .has_alpha = true, .png = @embedFile("png/fixtures/palette8_trns_short_4x3.png"), .expected = @embedFile("png/fixtures/palette8_trns_short_4x3.rgba") },
        .{ .width = 7, .height = 5, .has_alpha = false, .png = @embedFile("png/fixtures/rgb8_interlaced_filters_7x5.png"), .expected = @embedFile("png/fixtures/rgb8_interlaced_filters_7x5.rgba") },
        .{ .width = 9, .height = 9, .has_alpha = false, .png = @embedFile("png/fixtures/rgb8_interlaced_9x9.png"), .expected = @embedFile("png/fixtures/rgb8_interlaced_9x9.rgba") },
        .{ .width = 6, .height = 5, .has_alpha = false, .png = @embedFile("png/fixtures/rgb8_interlaced_6x5.png"), .expected = @embedFile("png/fixtures/rgb8_interlaced_6x5.rgba") },
        .{ .width = 9, .height = 9, .has_alpha = false, .png = @embedFile("png/fixtures/grey1_interlaced_9x9.png"), .expected = @embedFile("png/fixtures/grey1_interlaced_9x9.rgba") },
        .{ .width = 5, .height = 3, .has_alpha = true, .png = @embedFile("png/fixtures/rgba16_interlaced_5x3.png"), .expected = @embedFile("png/fixtures/rgba16_interlaced_5x3.rgba") },
        .{ .width = 7, .height = 5, .has_alpha = true, .png = @embedFile("png/fixtures/palette4_trns_interlaced_7x5.png"), .expected = @embedFile("png/fixtures/palette4_trns_interlaced_7x5.rgba") },
    };

    for (cases) |case| {
        const decoded = try decode(allocator, case.png);
        defer decoded.deinit(allocator);
        try std.testing.expectEqual(case.width, decoded.width);
        try std.testing.expectEqual(case.height, decoded.height);
        try std.testing.expectEqual(case.has_alpha, decoded.has_alpha);
        try std.testing.expectEqualSlices(u8, case.expected, std.mem.sliceAsBytes(decoded.pixels));
    }
}

test "a file that is not a PNG is rejected" {
    try std.testing.expectError(error.NotPng, decode(std.testing.allocator, "not a png"));
    try std.testing.expectError(error.BadHeader, decode(std.testing.allocator, "\x89PNG\r\n\x1a\nshort"));
}

test "a zlib stream split across IDAT chunks decodes with empty chunks" {
    const allocator = std.testing.allocator;
    const base = @embedFile("png/fixtures/rgba8_5x4.png");
    const idat_start = std.mem.indexOf(u8, base, "IDAT").? - 4;
    const length = readBe32(base[idat_start..]);
    const data = base[idat_start + 8 ..][0..length];
    var out = std.Io.Writer.Allocating.init(allocator);
    defer out.deinit();

    try out.writer.writeAll(base[0..idat_start]);
    try writeChunk(&out.writer, "IDAT", "");
    try writeChunk(&out.writer, "IDAT", data[0..1]);
    try writeChunk(&out.writer, "IDAT", "");
    try writeChunk(&out.writer, "IDAT", data[1..]);
    try writeChunk(&out.writer, "IDAT", "");
    try out.writer.writeAll(base[idat_start + 12 + length ..]);

    const decoded = try decode(allocator, out.written());
    defer decoded.deinit(allocator);
    try std.testing.expectEqualSlices(u8, @embedFile("png/fixtures/rgba8_5x4.rgba"), std.mem.sliceAsBytes(decoded.pixels));
}

test "compressed data past the end of the zlib stream is rejected" {
    // The IDAT contents are the zlib datastream and nothing more. A second
    // stream, or four bytes after the footer, must not decode: the inflater
    // reaches its end before the chunks do, and that difference is the rule.
    const base = @embedFile("png/fixtures/rgba8_5x4.png");
    const iend_at = std.mem.lastIndexOf(u8, base, "IEND").? - 4;

    const buf = try std.testing.allocator.alloc(u8, base.len + 16);
    defer std.testing.allocator.free(buf);
    @memcpy(buf[0..iend_at], base[0..iend_at]);
    const payload = [_]u8{ 0, 0, 0, 0 };
    std.mem.writeInt(u32, buf[iend_at..][0..4], payload.len, .big);
    @memcpy(buf[iend_at + 4 ..][0..4], "IDAT");
    @memcpy(buf[iend_at + 8 ..][0..4], &payload);
    const crc = std.hash.Crc32.hash(buf[iend_at + 4 ..][0 .. 4 + payload.len]);
    std.mem.writeInt(u32, buf[iend_at + 8 + payload.len ..][0..4], crc, .big);
    @memcpy(buf[iend_at + 12 + payload.len ..][0 .. base.len - iend_at], base[iend_at..]);

    try std.testing.expectError(error.InvalidData, decode(std.testing.allocator, buf[0 .. base.len + 16]));

    // The same bytes without the inserted chunk still decode. Width alone
    // matches a header parse that returns no texels.
    const ok = try decode(std.testing.allocator, base);
    defer ok.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 5), ok.width);
    try std.testing.expectEqual(@as(usize, 4), ok.height);
    try std.testing.expectEqualSlices(u8, @embedFile("png/fixtures/rgba8_5x4.rgba"), std.mem.sliceAsBytes(ok.pixels));
}

test "a bad zlib checksum is rejected even with a valid IDAT CRC" {
    const allocator = std.testing.allocator;
    const base = @embedFile("png/fixtures/rgba8_5x4.png");
    var corrupt = base[0..base.len].*;
    const idat = std.mem.indexOf(u8, base, "IDAT").?;
    const payload_end = idat + 4 + readBe32(base[idat - 4 ..]);
    corrupt[payload_end - 1] ^= 1;
    repairCrcs(&corrupt);

    const decoded = decode(allocator, &corrupt);
    defer if (decoded) |valid| valid.deinit(allocator) else |_| {};
    try std.testing.expectError(error.InvalidData, decoded);
}

test "invalid zlib header flags with a bad header check are rejected" {
    try expectZlibFlagsRejected(0xdb);
}

test "invalid zlib header flags with a preset dictionary are rejected" {
    // With CMF 0x78, this passes FCHECK and sets FDICT.
    try expectZlibFlagsRejected(0xf9);
}

fn expectZlibFlagsRejected(flags: u8) !void {
    const allocator = std.testing.allocator;
    const base = @embedFile("png/fixtures/rgba8_5x4.png");
    const idat = std.mem.indexOf(u8, base, "IDAT").?;
    var corrupt = base[0..base.len].*;
    corrupt[idat + 5] = flags;
    repairCrcs(&corrupt);

    const decoded = decode(allocator, &corrupt);
    defer if (decoded) |valid| valid.deinit(allocator) else |_| {};
    try std.testing.expectError(error.InvalidData, decoded);
}

/// A one-texel grey IHDR. Callers overwrite the compression byte or leave it.
fn oneTexelGreyHeader() [13]u8 {
    return .{ 0, 0, 0, 1, 0, 0, 0, 1, 8, 0, 0, 0, 0 };
}

test "an unknown compression, a missing image and a bad filter are refused" {
    const allocator = std.testing.allocator;
    const signature = [_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A };

    // Compression method 1 is not deflate. The refusal is the method byte,
    // before any pixel is produced.
    {
        var ihdr = oneTexelGreyHeader();
        ihdr[10] = 1;
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        try out.writer.writeAll(&signature);
        try writeChunk(&out.writer, "IHDR", &ihdr);
        try writeChunk(&out.writer, "IEND", "");
        try std.testing.expectError(error.Unsupported, decode(allocator, out.written()));
    }

    // A finished file with no IDAT has nothing to decode.
    {
        const ihdr = oneTexelGreyHeader();
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        try out.writer.writeAll(&signature);
        try writeChunk(&out.writer, "IHDR", &ihdr);
        try writeChunk(&out.writer, "IEND", "");
        try std.testing.expectError(error.MissingChunk, decode(allocator, out.written()));
    }

    // Filter types are 0..4. A stored row whose filter byte is 5 must be
    // named, not decoded as None: that would publish the filter byte as a texel.
    {
        var compressed = try std.Io.Writer.Allocating.initCapacity(allocator, 64);
        defer compressed.deinit();
        var window: [flate.max_window_len]u8 = undefined;
        var zlib = try flate.Compress.init(&compressed.writer, &window, .zlib, .default);
        try zlib.writer.writeAll(&[_]u8{ 5, 0x40 });
        try zlib.finish();

        const ihdr = oneTexelGreyHeader();
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        try out.writer.writeAll(&signature);
        try writeChunk(&out.writer, "IHDR", &ihdr);
        try writeChunk(&out.writer, "IDAT", compressed.written());
        try writeChunk(&out.writer, "IEND", "");
        try std.testing.expectError(error.InvalidFilter, decode(allocator, out.written()));
    }

    // One IDAT byte cannot expand to 2^20 by 2^20 grey texels, so the 4 TiB
    // RGBA buffer is never allocated.
    {
        var ihdr = oneTexelGreyHeader();
        std.mem.writeInt(u32, ihdr[0..4], 1 << 20, .big);
        std.mem.writeInt(u32, ihdr[4..8], 1 << 20, .big);
        var huge = std.Io.Writer.Allocating.init(allocator);
        defer huge.deinit();
        try huge.writer.writeAll(&signature);
        try writeChunk(&huge.writer, "IHDR", &ihdr);
        try writeChunk(&huge.writer, "IDAT", &[_]u8{0x01});
        try writeChunk(&huge.writer, "IEND", "");
        try std.testing.expectError(error.InvalidData, decode(allocator, huge.written()));
    }
}

test "a PNG whose scanlines exceed deflate expansion is refused before allocation" {
    var ihdr = oneTexelGreyHeader();
    std.mem.writeInt(u32, ihdr[0..4], 256, .big);
    std.mem.writeInt(u32, ihdr[4..8], 128, .big);
    ihdr[8] = 16;
    ihdr[9] = @backingInt(ColorType.rgba);

    var png_bytes: [64]u8 = undefined;
    var out: std.Io.Writer = .fixed(&png_bytes);
    try out.writeAll("\x89PNG\r\n\x1a\n");
    try writeChunk(&out, "IHDR", &ihdr);
    // Two bytes pass the pixel-count check but cannot supply these scanlines.
    try writeChunk(&out, "IDAT", "\x78\x01");
    try writeChunk(&out, "IEND", "");

    try std.testing.expectError(error.InvalidData, decode(std.testing.failing_allocator, out.buffered()));
}

test "a short PNG stream leaves undecoded texels untouched" {
    var png_bytes: [64]u8 = undefined;
    var out: std.Io.Writer = .fixed(&png_bytes);
    try out.writeAll("\x89PNG\r\n\x1a\n");
    try writeChunk(&out, "IHDR", &oneTexelGreyHeader());
    try writeChunk(&out, "IDAT", "\x78");
    try writeChunk(&out, "IEND", "");

    var pixel_bytes: [@sizeOf(Rgba8)]u8 = @splat(0x42);
    var fixed = std.heap.FixedBufferAllocator.init(&pixel_bytes);
    try std.testing.expectError(error.InvalidData, decode(fixed.allocator(), out.buffered()));
    try std.testing.expectEqual(@as(usize, 0), fixed.end_index);
    try std.testing.expectEqualSlices(u8, &@as([@sizeOf(Rgba8)]u8, @splat(0x42)), &pixel_bytes);
}

test "IDAT too short for a 16-bit RGBA scanline is refused before allocation" {
    var ihdr = oneTexelGreyHeader();
    std.mem.writeInt(u32, ihdr[0..4], 8192, .big);
    ihdr[8] = 16;
    ihdr[9] = @backingInt(ColorType.rgba);

    var png_bytes: [80]u8 = undefined;
    var out: std.Io.Writer = .fixed(&png_bytes);
    try out.writeAll("\x89PNG\r\n\x1a\n");
    try writeChunk(&out, "IHDR", &ihdr);
    try writeChunk(&out, "IDAT", "\x78\x01");
    try writeChunk(&out, "IEND", "");
    try std.testing.expectError(error.InvalidData, decode(std.testing.failing_allocator, out.buffered()));
}

test "a picture past 4 GiB of RGBA is refused before allocation" {
    const allocator = std.testing.allocator;
    // Keep both headers inside the per-axis and IDAT expansion bounds.
    const width: u32 = 1 << 16;
    const at_limit: u32 = 1 << 14;
    const over_limit = at_limit + 1;
    const raw_size = @as(usize, over_limit) * (1 + @as(usize, width));
    const idat_len = (raw_size + max_deflate_expansion - 1) / max_deflate_expansion;
    const idat = try allocator.alloc(u8, idat_len);
    defer allocator.free(idat);
    @memset(idat, 0);
    idat[0..2].* = .{ 0x78, 0x01 }; // Valid zlib header, checked before allocation.

    const signature = [_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A };
    for ([_]u32{ at_limit, over_limit }) |height| {
        var ihdr = oneTexelGreyHeader();
        std.mem.writeInt(u32, ihdr[0..4], width, .big);
        std.mem.writeInt(u32, ihdr[4..8], height, .big);
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        try out.writer.writeAll(&signature);
        try writeChunk(&out.writer, "IHDR", &ihdr);
        try writeChunk(&out.writer, "IDAT", idat);
        try writeChunk(&out.writer, "IEND", "");

        // At 4 GiB the allocator causes OutOfMemory. Above 4 GiB the cap must
        // return the same error without asking the allocator for pixels.
        var pixels = std.testing.FailingAllocator.init(allocator, .{ .fail_index = 0 });
        try std.testing.expectError(error.OutOfMemory, decode(pixels.allocator(), out.written()));
        try std.testing.expectEqual(height == at_limit, pixels.has_induced_failure);
    }
}

test "malformed PNGs are rejected with the specific error" {
    const cases = [_]struct { png: []const u8, want: anyerror }{
        .{ .png = @embedFile("png/fixtures/bad_palette_index.png"), .want = error.BadPalette },
        .{ .png = @embedFile("png/fixtures/bad_trns_crc.png"), .want = error.BadCrc },
        .{ .png = @embedFile("png/fixtures/bad_critical_chunk.png"), .want = error.UnknownCriticalChunk },
        .{ .png = @embedFile("png/fixtures/bad_plte_before_ihdr.png"), .want = error.BadHeader },
        .{ .png = @embedFile("png/fixtures/bad_duplicate_plte.png"), .want = error.BadPalette },
        .{ .png = @embedFile("png/fixtures/bad_nonconsecutive_idat.png"), .want = error.BadChunkOrder },
        .{ .png = @embedFile("png/fixtures/bad_iend_nonempty.png"), .want = error.BadChunk },
        .{ .png = @embedFile("png/fixtures/bad_trns_grey_short.png"), .want = error.BadTransparency },
        .{ .png = @embedFile("png/fixtures/bad_trns_rgba.png"), .want = error.BadTransparency },
        .{ .png = @embedFile("png/fixtures/bad_palette_too_large.png"), .want = error.BadPalette },
        .{ .png = @embedFile("png/fixtures/bad_trns_palette_empty.png"), .want = error.BadTransparency },
        .{ .png = @embedFile("png/fixtures/bad_trailing_data.png"), .want = error.TrailingData },
        .{ .png = @embedFile("png/fixtures/bad_plte_after_trns.png"), .want = error.BadPalette },
        .{ .png = @embedFile("png/fixtures/bad_chunk_name.png"), .want = error.BadChunkType },
        .{ .png = @embedFile("png/fixtures/bad_chunk_reserved_bit.png"), .want = error.BadChunkType },
    };
    for (cases) |case| {
        try std.testing.expectError(case.want, decode(std.testing.allocator, case.png));
    }
}

test "truncated and mutated PNGs never panic or leak" {
    const allocator = std.testing.allocator;
    const corpus = [_][]const u8{
        @embedFile("png/fixtures/rgba8_5x4.png"),
        @embedFile("png/fixtures/palette8_trns_4x3.png"),
        @embedFile("png/fixtures/rgb8_interlaced_9x9.png"),
        @embedFile("png/fixtures/rgba16_3x2.png"),
    };

    var prng = std.Random.DefaultPrng.init(0x5eed_1234);
    const random = prng.random();

    for (corpus) |original| {
        // Every prefix: a chunk cut short must be reported, not read past.
        for (0..original.len) |len| {
            if (decode(allocator, original[0..len])) |decoded| {
                decoded.deinit(allocator);
            } else |_| {}
        }

        // Single- and two-byte mutations over a file-sized buffer. Dimensions
        // are held small so a mutated header cannot ask for a large allocation;
        // every other header byte is fair game.
        var bytes: [4096]u8 = undefined;
        const base = original[0..@min(original.len, bytes.len)];
        for (0..512) |round| {
            @memcpy(bytes[0..base.len], base);
            const changes = 1 + round % 2;
            for (0..changes) |_| {
                const at = random.uintLessThan(usize, base.len);
                bytes[at] = random.int(u8);
            }
            if (!dimsWithin(bytes[0..base.len], 64)) continue;
            if (decode(allocator, bytes[0..base.len])) |decoded| {
                decoded.deinit(allocator);
            } else |_| {}
        }
    }
}

fn dimsWithin(bytes: []const u8, limit: u32) bool {
    if (bytes.len < 24) return true;
    return readBe32(bytes[16..20]) <= limit and readBe32(bytes[20..24]) <= limit;
}

// --- Encoding ---

/// Write `pixels` as an 8-bit RGBA PNG: one filter-0 row per image row,
/// zlib-compressed into consecutive IDAT chunks of at most 1 MiB. New code,
/// MIT: the tool's unpacked PNG.
pub fn encode(
    allocator: std.mem.Allocator,
    writer: *std.Io.Writer,
    width: usize,
    height: usize,
    pixels: []const Rgba8,
) !void {
    // The same bound the reader and the containers use, so the tool cannot
    // write a PNG its own reader would refuse.
    if (width == 0 or height == 0 or width > (1 << 24) or height > (1 << 24)) return error.InvalidDimensions;
    if (pixels.len != width * height) return error.LengthMismatch;

    // Compress before writing anything, so a failure here does not leave the
    // caller a signature and an IHDR. The buffer reports a failed growth as
    // WriteFailed; that is the allocator running out, not the caller's writer.
    var compressed = try std.Io.Writer.Allocating.initCapacity(allocator, 4096);
    defer compressed.deinit();
    var window: [flate.max_window_len]u8 = undefined;
    var zlib = flate.Compress.init(&compressed.writer, &window, .zlib, .default) catch return error.OutOfMemory;
    for (0..height) |y| {
        zlib.writer.writeAll(&[_]u8{0}) catch return error.OutOfMemory; // filter type 0 (None)
        zlib.writer.writeAll(std.mem.sliceAsBytes(pixels[y * width ..][0..width])) catch return error.OutOfMemory;
    }
    zlib.finish() catch return error.OutOfMemory;

    try writer.writeAll(&[_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A });

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], @intCast(width), .big);
    std.mem.writeInt(u32, ihdr[4..8], @intCast(height), .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // colour type: truecolour with alpha
    ihdr[10] = 0; // compression
    ihdr[11] = 0; // filter method
    ihdr[12] = 0; // no interlace
    try writeChunk(writer, "IHDR", &ihdr);

    try writeData(writer, "IDAT", compressed.written(), max_chunk_len);
    try writeChunk(writer, "IEND", "");
}

/// PNG limits a chunk's data to 2^31-1 bytes, and a large compressed stream
/// should not rely on staying under it. Split into bounded chunks; consecutive
/// IDAT chunks are one stream per the format.
const max_chunk_len: usize = 1 << 20;

fn writeData(writer: *std.Io.Writer, tag: *const [4]u8, data: []const u8, limit: usize) !void {
    std.debug.assert(limit > 0);
    if (data.len == 0) {
        try writeChunk(writer, tag, "");
        return;
    }
    var offset: usize = 0;
    while (offset < data.len) {
        const n = @min(limit, data.len - offset);
        try writeChunk(writer, tag, data[offset..][0..n]);
        offset += n;
    }
}

fn writeChunk(writer: *std.Io.Writer, tag: *const [4]u8, data: []const u8) !void {
    std.debug.assert(data.len <= 0x7FFFFFFF);
    try writer.writeInt(u32, @intCast(data.len), .big);
    try writer.writeAll(tag);
    try writer.writeAll(data);
    var crc = Crc32.init();
    crc.update(tag);
    crc.update(data);
    try writer.writeInt(u32, crc.final(), .big);
}

test "the PNG encoder round-trips through the reader" {
    const allocator = std.testing.allocator;
    const width = 5;
    const height = 3;
    var pixels: [width * height]Rgba8 = undefined;
    for (&pixels, 0..) |*pixel, i| pixel.* = .{
        @intCast((i * 37 + 11) & 0xFF),
        @intCast((i * 53 + 7) & 0xFF),
        @intCast((i * 17 + 3) & 0xFF),
        @intCast((i * 29 + 199) & 0xFF),
    };

    var out = std.Io.Writer.Allocating.init(allocator);
    defer out.deinit();
    try encode(allocator, &out.writer, width, height, &pixels);

    const decoded = try decode(allocator, out.written());
    defer decoded.deinit(allocator);
    try std.testing.expectEqual(width, decoded.width);
    try std.testing.expectEqual(height, decoded.height);
    try std.testing.expectEqualSlices(Rgba8, &pixels, decoded.pixels);
    try std.testing.expect(decoded.has_alpha);

    try std.testing.expectError(error.InvalidDimensions, encode(allocator, &out.writer, 0, 1, &pixels));
    try std.testing.expectError(error.InvalidDimensions, encode(allocator, &out.writer, (1 << 24) + 1, 1, &pixels));
    try std.testing.expectError(error.LengthMismatch, encode(allocator, &out.writer, 4, 4, &pixels));
}

test "chunked writes respect the limit and keep their CRCs" {
    const allocator = std.testing.allocator;
    const data = "0123456789";
    var out = std.Io.Writer.Allocating.init(allocator);
    defer out.deinit();
    try writeData(&out.writer, "IDAT", data, 4);

    const bytes = out.written();
    var offset: usize = 0;
    var joined: [data.len]u8 = undefined;
    var joined_len: usize = 0;
    var chunks: usize = 0;
    while (offset < bytes.len) {
        const length = readBe32(bytes[offset..][0..4]);
        try std.testing.expect(length <= 4);
        const tag = bytes[offset + 4 ..][0..4];
        try std.testing.expectEqualStrings("IDAT", tag);
        const chunk = bytes[offset + 8 ..][0..length];
        var crc = Crc32.init();
        crc.update(tag);
        crc.update(chunk);
        try std.testing.expectEqual(crc.final(), readBe32(bytes[offset + 8 + length ..][0..4]));
        @memcpy(joined[joined_len..][0..length], chunk);
        joined_len += length;
        offset += 12 + length;
        chunks += 1;
    }
    try std.testing.expectEqual(@as(usize, 3), chunks);
    try std.testing.expectEqualStrings(data, joined[0..joined_len]);
}

const flate = std.compress.flate;
const Crc32 = std.hash.Crc32;

test "a writer allocation failure is returned, not leaked" {
    const pixels = [_]Rgba8{
        .{ 1, 2, 3, 255 },    .{ 4, 5, 6, 255 },    .{ 7, 8, 9, 255 },    .{ 10, 11, 12, 255 }, .{ 13, 14, 15, 255 },
        .{ 16, 17, 18, 255 }, .{ 19, 20, 21, 255 }, .{ 22, 23, 24, 255 }, .{ 25, 26, 27, 255 }, .{ 28, 29, 30, 255 },
        .{ 31, 32, 33, 255 }, .{ 34, 35, 36, 255 }, .{ 37, 38, 39, 255 }, .{ 40, 41, 42, 255 }, .{ 43, 44, 45, 255 },
        .{ 46, 47, 48, 255 }, .{ 49, 50, 51, 255 }, .{ 52, 53, 54, 255 }, .{ 55, 56, 57, 255 }, .{ 58, 59, 60, 255 },
    };
    // The caller's writer here is allocating too, so a failure while copying
    // the finished PNG is still `WriteFailed`. A failure while compressing is
    // `OutOfMemory`. Either must come back, and nothing may leak.
    var fail_index: usize = 0;
    while (true) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = fail_index });
        const allocator = failing.allocator();
        var out = std.Io.Writer.Allocating.init(allocator);
        defer out.deinit();
        if (encode(allocator, &out.writer, 5, 4, &pixels)) |_| {
            break; // Every allocation this call makes has been failed once.
        } else |err| {
            try std.testing.expect(err == error.WriteFailed or err == error.OutOfMemory);
        }
    }
}

test "compressing into a fixed buffer reports an allocator failure as OutOfMemory" {
    const pixels = [_]Rgba8{
        .{ 1, 2, 3, 255 },    .{ 4, 5, 6, 255 },    .{ 7, 8, 9, 255 },    .{ 10, 11, 12, 255 }, .{ 13, 14, 15, 255 },
        .{ 16, 17, 18, 255 }, .{ 19, 20, 21, 255 }, .{ 22, 23, 24, 255 }, .{ 25, 26, 27, 255 }, .{ 28, 29, 30, 255 },
        .{ 31, 32, 33, 255 }, .{ 34, 35, 36, 255 }, .{ 37, 38, 39, 255 }, .{ 40, 41, 42, 255 }, .{ 43, 44, 45, 255 },
        .{ 46, 47, 48, 255 }, .{ 49, 50, 51, 255 }, .{ 52, 53, 54, 255 }, .{ 55, 56, 57, 255 }, .{ 58, 59, 60, 255 },
    };
    // Large enough that the caller's writer cannot be what fails.
    var storage: [1 << 16]u8 = undefined;
    var fail_index: usize = 0;
    var saw_oom = false;
    while (true) : (fail_index += 1) {
        var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = fail_index });
        var out = std.Io.Writer.fixed(&storage);
        if (encode(failing.allocator(), &out, 5, 4, &pixels)) |_| {
            break;
        } else |err| {
            try std.testing.expectEqual(error.OutOfMemory, err);
            try std.testing.expectEqual(@as(usize, 0), out.buffered().len);
            saw_oom = true;
        }
    }
    try std.testing.expect(saw_oom);
}

test "an allocation failure while decoding is returned, not leaked" {
    const Harness = struct {
        // The failing allocator supplies the returned RGBA buffer. Scanline
        // storage is shared across Adam7 passes and uses the scratch arena.
        fn run(allocator: std.mem.Allocator) !void {
            const decoded = try decode(allocator, @embedFile("png/fixtures/rgba16_interlaced_5x3.png"));
            defer allocator.free(decoded.pixels);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Harness.run, .{});
}

/// Rewrite every chunk's CRC to match its bytes, as far as the chunk structure
/// can be walked, so a mutated file is judged by the parser and not turned
/// away at the checksum.
fn repairCrcs(file: []u8) void {
    var pos: usize = 8;
    while (pos + 12 <= file.len) {
        const length = std.mem.readInt(u32, file[pos..][0..4], .big);
        if (length > file.len - pos - 12) return;
        std.mem.writeInt(u32, file[pos + 8 + length ..][0..4], Crc32.hash(file[pos + 4 .. pos + 8 + length]), .big);
        pos += 12 + length;
    }
}

/// One fuzz input: a fixture with mutations the fuzzer chooses — a byte, a
/// 32-bit field such as a length or a dimension, a cut — and, usually, its
/// checksums repaired. Whatever comes out, the reader returns an image or an
/// error; a trap, a leak or an out-of-bounds read fails the test.
fn fuzzDecode(_: void, smith: *std.testing.Smith) anyerror!void {
    return mutateAndDecode(smith);
}

/// The fuzzer's choices drawn from a seeded generator instead, with the same
/// method names, for a sweep that runs without the fuzzer.
const SeededChoices = struct {
    random: std.Random,

    fn index(self: *SeededChoices, len: usize) usize {
        return self.random.uintLessThan(usize, len);
    }
    fn value(self: *SeededChoices, T: type) T {
        return self.random.int(T);
    }
    fn valueRangeAtMost(self: *SeededChoices, T: type, at_least: T, at_most: T) T {
        return self.random.intRangeAtMost(T, at_least, at_most);
    }
    fn boolWeighted(self: *SeededChoices, false_weight: u64, true_weight: u64) bool {
        return self.random.uintLessThan(u64, false_weight + true_weight) >= false_weight;
    }
    /// One time in four, so a file gets three mutations on average.
    fn eos(self: *SeededChoices) bool {
        return self.random.uintLessThan(u8, 4) == 0;
    }
};

fn mutateAndDecode(smith: anytype) anyerror!void {
    const seeds = [_][]const u8{
        @embedFile("png/fixtures/rgb8_filters_7x5.png"),
        @embedFile("png/fixtures/rgb8_interlaced_6x5.png"),
        @embedFile("png/fixtures/palette4_trns_interlaced_7x5.png"),
        @embedFile("png/fixtures/palette8_trns_4x3.png"),
        @embedFile("png/fixtures/grey16_trns_3x2.png"),
        @embedFile("png/fixtures/grey1_interlaced_9x9.png"),
        @embedFile("png/fixtures/greyalpha8_4x3.png"),
    };
    var file: [1024]u8 = undefined;
    const seed = seeds[smith.index(seeds.len)];
    @memcpy(file[0..seed.len], seed);
    var len = seed.len;

    while (!smith.eos()) {
        switch (smith.valueRangeAtMost(u8, 0, 2)) {
            0 => file[smith.index(len)] = smith.value(u8),
            1 => {
                const at = smith.index(len);
                const field = std.mem.toBytes(smith.value(u32));
                const n = @min(4, len - at);
                @memcpy(file[at..][0..n], field[0..n]);
            },
            else => len = 1 + smith.index(len),
        }
    }
    if (smith.boolWeighted(1, 7)) repairCrcs(file[0..len]);

    const decoded = decode(std.testing.allocator, file[0..len]) catch return;
    defer decoded.deinit(std.testing.allocator);
    // A decoded image is the rectangle the header named, and nothing else.
    try std.testing.expect(decoded.width > 0 and decoded.height > 0);
    try std.testing.expect(decoded.width <= (1 << 24) and decoded.height <= (1 << 24));
    try std.testing.expectEqual(decoded.width * decoded.height, decoded.pixels.len);
}

test "fuzz: the reader returns an image or an error for any mutated file" {
    try std.testing.fuzz({}, fuzzDecode, .{});
}

test "a seeded sweep through the fuzz target finds no trap or leak" {
    // The same target, fed seeded choices instead of the fuzzer's: no coverage
    // feedback, but seven inputs in eight have their checksums repaired, which
    // the byte-flip sweeps above never get past.
    var prng = std.Random.DefaultPrng.init(0x706e67);
    var choices: SeededChoices = .{ .random = prng.random() };
    for (0..20_000) |_| try mutateAndDecode(&choices);
}
