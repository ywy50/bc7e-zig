//! Executable entry point. New code, MIT: see LICENSE.

const std = @import("std");
const bc7enc = @import("bc7enc");

pub fn main(init: std.process.Init) !void {
    try bc7enc.run(init);
}
