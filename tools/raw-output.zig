//! Output writes shared by the comparison harnesses. MIT.

const std = @import("std");

/// Hold the regular file lock until any partial write has been rolled back.
pub fn write(
    io: std.Io,
    file: std.Io.File,
    bytes: []const u8,
    rollback_error: *?std.Io.File.SetLengthError,
) !void {
    const regular = (try file.stat(io)).kind == .file;
    if (regular) try file.lock(io, .exclusive);
    defer if (regular) file.unlock(io);

    if (regular) try file.setLength(io, 0);
    errdefer if (regular) file.setLength(io, 0) catch |err| {
        rollback_error.* = err;
    };

    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
}
