//! Block formats and mip-chain rules shared by the container writers.
//!
//! New code, MIT: see LICENSE.

const std = @import("std");

pub const Format = enum {
    /// BC1 with no alpha.
    bc1,
    /// BC1 with punch-through alpha.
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

/// Per-axis limit in texels. A square BC7 level at this bound is 2^48 bytes.
pub const max_dimension: usize = 1 << 24;
pub const max_levels = levelsFromDimensions(max_dimension, 1);

pub fn blockBytes(format: Format) usize {
    return switch (format) {
        .bc1, .bc1_rgba, .bc4 => 8,
        .bc3, .bc5, .bc7 => 16,
    };
}

/// Payload size in bytes for dimensions at or below `max_dimension`.
pub fn levelSize(format: Format, width: usize, height: usize) usize {
    std.debug.assert(width <= max_dimension and height <= max_dimension);
    return ((width + 3) / 4) * ((height + 3) / 4) * blockBytes(format);
}

/// Check each level's dimensions and payload, and require each successive
/// level to halve both axes (rounded down, never below 1).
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

/// Count the levels in a full chain by halving the larger axis down to 1.
pub fn levelsFromDimensions(width: usize, height: usize) usize {
    var largest = @max(width, height);
    var count: usize = 1;
    while (largest > 1) : (count += 1) largest /= 2;
    return count;
}
