//! The root of one bc7e kernel object: `bc7e.zig` compiled for one x86-64
//! feature level and exported under that level's name. `build.zig` builds one
//! per level the target does not already guarantee, and `bc7e.zig` picks the
//! best the running CPU supports. New code, MIT: see LICENSE.

const bc7e = @import("bc7e.zig");

fn run(blocks: [*]u8, pixels: [*]const [4]u8, count: usize, params: *const bc7e.Params) callconv(.c) void {
    bc7e.compressRange(blocks[0 .. count * 16], pixels[0 .. count * 16], params);
}

comptime {
    @export(&run, .{ .name = bc7e.kernel_symbol_prefix ++ @import("build_options").kernel_name });
}
