//! The x86-64 feature levels bc7e is also compiled for, lowest first, and the
//! instruction-set features each needs. `build.zig` reads this to decide which
//! kernels a target lacks; `bc7e.zig` reads it to decide which the running CPU
//! can execute. The lists are the instruction sets of x86-64-v2 and x86-64-v3
//! without the tuning hints a CPU model carries. New code, MIT: see LICENSE.

const Feature = @import("std").Target.x86.Feature;

pub const Level = struct {
    name: []const u8,
    cpu_model: []const u8,
    features: []const Feature,
};

pub const levels = [_]Level{
    .{
        .name = "v2",
        .cpu_model = "x86_64_v2",
        .features = &.{ .sse3, .ssse3, .sse4_1, .sse4_2, .popcnt, .cx16, .sahf },
    },
    .{
        .name = "v3",
        .cpu_model = "x86_64_v3",
        .features = &.{ .sse3, .ssse3, .sse4_1, .sse4_2, .popcnt, .cx16, .sahf, .avx, .avx2, .bmi, .bmi2, .f16c, .fma, .lzcnt, .movbe, .xsave },
    },
};
