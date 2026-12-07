//! BC7 block compressor, ported from bc7e.ispc.
//!
//! Original: bc7e.ispc, Copyright (C) 2018-2021 Binomial LLC, Apache License
//! 2.0. See LICENSES/Apache-2.0.txt and NOTICE.
//!
//! The ISPC source runs one block per SIMD lane. This port keeps the same
//! per-block algorithm, one block per call, so a block's bytes do not depend
//! on a lane count. The published tables are in tables.zig, generated from
//! the same upstream file.

const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const tables = @import("bc7e/tables.zig");
const levels = @import("bc7e/levels.zig");

pub const Metric = enum {
    /// Unweighted RGBA error.
    linear,
    /// Weighted colour error: 128, 64, 16, 256 for R, G, B, A.
    perceptual,
};

pub const OpaqueSettings = extern struct {
    max_mode13_partitions_to_try: u32 = 1,
    max_mode0_partitions_to_try: u32 = 1,
    max_mode2_partitions_to_try: u32 = 1,
    use_mode: [7]bool = .{ true, true, true, true, true, true, true },
};

pub const AlphaSettings = extern struct {
    max_mode7_partitions_to_try: u32 = 1,
    mode67_error_weight_mul: [4]u32 = .{ 1, 1, 1, 1 },
    use_mode4: bool = true,
    use_mode5: bool = true,
    use_mode6: bool = true,
    use_mode7: bool = true,
    use_mode4_rotation: bool = true,
    use_mode5_rotation: bool = true,
};

pub const Params = extern struct {
    max_partitions_mode: [8]u32 = .{ 16, 64, 64, 64, 0, 0, 0, 64 },
    weights: [4]u32 = .{ 1, 1, 1, 1 },
    uber_level: u32 = 0,
    refinement_passes: u32 = 1,
    mode4_rotation_mask: u32 = 0xF,
    mode4_index_mask: u32 = 3,
    mode5_rotation_mask: u32 = 0xF,
    uber1_mask: u32 = 7,
    perceptual: bool = false,
    pbit_search: bool = false,
    mode6_only: bool = false,
    opaque_settings: OpaqueSettings = .{},
    alpha_settings: AlphaSettings = .{},

    pub fn init(metric: Metric) Params {
        var p: Params = .{};
        p.applyMetric(metric);
        return p;
    }

    fn applyMetric(p: *Params, metric: Metric) void {
        p.perceptual = metric == .perceptual;
        p.weights = if (p.perceptual)
            .{ 128, 64, 16, 256 }
        else
            .{ 1, 1, 1, 1 };
    }

    pub fn ultrafast(metric: Metric) Params {
        var p = Params.init(metric);
        p.mode6_only = true;
        p.alpha_settings.use_mode4 = true;
        p.alpha_settings.use_mode5 = true;
        p.alpha_settings.use_mode7 = false;
        p.mode4_rotation_mask = 1 + 4;
        p.mode4_index_mask = 3;
        p.mode5_rotation_mask = 1;
        p.pbit_search = false;
        p.uber_level = 0;
        return p;
    }

    pub fn veryfast(metric: Metric) Params {
        var p = Params.init(metric);
        if (p.perceptual) {
            p.opaque_settings.use_mode[0] = false;
            p.opaque_settings.use_mode[2] = false;
            p.opaque_settings.use_mode[3] = false;
            p.opaque_settings.use_mode[4] = false;
            p.opaque_settings.use_mode[5] = false;
            p.alpha_settings.use_mode5 = false;
        } else {
            p.opaque_settings.use_mode[2] = false;
            p.opaque_settings.use_mode[4] = false;
            p.opaque_settings.use_mode[5] = false;
            p.alpha_settings.use_mode5 = false;
        }
        p.pbit_search = false;
        p.uber_level = 0;
        return p;
    }

    pub fn fast(metric: Metric) Params {
        var p = Params.init(metric);
        if (p.perceptual) {
            p.opaque_settings.use_mode[0] = false;
            p.opaque_settings.use_mode[2] = false;
            p.opaque_settings.use_mode[3] = false;
            p.opaque_settings.use_mode[4] = false;
            p.opaque_settings.use_mode[5] = false;
            p.alpha_settings.use_mode5 = false;
            p.opaque_settings.max_mode13_partitions_to_try = 1;
        } else {
            p.opaque_settings.use_mode[0] = false;
            p.opaque_settings.use_mode[2] = false;
            p.opaque_settings.use_mode[4] = false;
            p.opaque_settings.use_mode[5] = false;
            p.alpha_settings.use_mode5 = false;
            p.opaque_settings.max_mode13_partitions_to_try = 2;
        }
        p.pbit_search = false;
        p.uber_level = 0;
        return p;
    }

    pub fn basic(metric: Metric) Params {
        var p = Params.init(metric);
        if (p.perceptual) {
            p.opaque_settings.use_mode[0] = false;
            p.opaque_settings.use_mode[2] = false;
            p.opaque_settings.use_mode[3] = false;
            p.opaque_settings.use_mode[4] = false;
            p.opaque_settings.use_mode[5] = false;
        } else {
            p.max_partitions_mode[1] = 32;
            p.max_partitions_mode[2] = 32;
            p.max_partitions_mode[3] = 32;
            p.max_partitions_mode[7] = 32;
            p.opaque_settings.use_mode[2] = false;
        }
        p.pbit_search = false;
        p.uber_level = 1;
        return p;
    }

    pub fn slow(metric: Metric) Params {
        var p = Params.init(metric);
        p.alpha_settings.max_mode7_partitions_to_try = 2;
        p.pbit_search = true;
        p.uber_level = 0;
        return p;
    }

    pub fn veryslow(metric: Metric) Params {
        var p = Params.init(metric);
        p.opaque_settings.max_mode13_partitions_to_try = 2;
        p.opaque_settings.max_mode0_partitions_to_try = 2;
        p.opaque_settings.max_mode2_partitions_to_try = 2;
        p.alpha_settings.max_mode7_partitions_to_try = 2;
        p.pbit_search = true;
        p.uber_level = 2;
        return p;
    }

    pub fn slowest(metric: Metric) Params {
        var p = Params.init(metric);
        p.opaque_settings.max_mode13_partitions_to_try = 4;
        p.opaque_settings.max_mode0_partitions_to_try = 4;
        p.opaque_settings.max_mode2_partitions_to_try = 4;
        p.alpha_settings.max_mode7_partitions_to_try = 4;
        p.pbit_search = true;
        p.uber_level = 4;
        return p;
    }
};

const ColorQuad = struct {
    c: [4]i32,

    inline fn set(r: i32, g: i32, b: i32, a: i32) ColorQuad {
        return .{ .c = .{ r, g, b, a } };
    }
};

const Vec4 = struct {
    c: [4]f32,

    inline fn scalar(x: f32) Vec4 {
        return .{ .c = .{ x, x, x, x } };
    }

    inline fn set(x: f32, y: f32, z: f32, w: f32) Vec4 {
        return .{ .c = .{ x, y, z, w } };
    }
};

/// One lane per texel of a block; see `evaluateSolution`.
const F16 = @Vector(16, f32);
const I16 = @Vector(16, i32);

inline fn splat(x: f32) F16 {
    return @splat(x);
}

const B16 = @Vector(16, u8);

/// A block's texels as one byte vector per channel.
inline fn texelBytes(pPixels: *const [16]ColorQuad) [4]B16 {
    var lanes: [4][16]u8 = undefined;
    for (pPixels, 0..) |*p, i| {
        for (0..4) |c| lanes[c][i] = @intCast(p.c[c]);
    }
    return .{ lanes[0], lanes[1], lanes[2], lanes[3] };
}

/// Whether a linear-metric cell error is exact in `f32` whatever the order of
/// its additions. A texel's term is `w * d * d` per channel with whole `w` and
/// `d`, at most 255 * 255 * the weights' sum; sixteen of them stay below 2^24,
/// where every whole number has an exact `f32`, when that sum is at most 16.
inline fn sumIsExact(weights: [4]u32, nc: u32) bool {
    var total: u64 = 0;
    for (weights[0..nc]) |w| total += w;
    return total <= 16;
}

/// A selector weight table as lanes, zero past its end.
fn weightLanes(comptime L: comptime_int, comptime table: []const u32) @Vector(L, f32) {
    var lanes: [L]f32 = @splat(0);
    for (table, 0..) |w, i| lanes[i] = @floatFromInt(w);
    return lanes;
}

/// A cell's texels as one float vector per channel, zero past `num_pixels`.
inline fn texelLanes(pPixels: []const ColorQuad, num_pixels: u32) [4]F16 {
    var lanes: [4][16]f32 = @splat(@splat(0));
    for (pPixels[0..num_pixels], 0..) |*p, i| {
        for (0..4) |c| lanes[c][i] = toF(p.c[c]);
    }
    return .{ lanes[0], lanes[1], lanes[2], lanes[3] };
}

/// Texels of one `colorCellCompression` call, plus the luma and chroma
/// `evaluateLanes` used to rebuild for every endpoint pair.
///
/// Those three vectors depend only on the texels. A cell scores many pairs,
/// so the vectors are built once, with the same operations, and reused.
const CellTexels = struct {
    px: [4]F16,
    y: F16 = undefined,
    cr: F16 = undefined,
    cb: F16 = undefined,
    sum_is_exact: bool,
};

fn fillCellChroma(comptime LP: comptime_int, cell: *CellTexels) void {
    const FP = @Vector(LP, f32);
    const p = struct {
        inline fn p(x: f32) FP {
            return @splat(x);
        }
    }.p;
    var t: [3]FP = undefined;
    t[0] = @as([16]f32, cell.px[0])[0..LP].*;
    t[1] = @as([16]f32, cell.px[1])[0..LP].*;
    t[2] = @as([16]f32, cell.px[2])[0..LP].*;
    const y = t[0] * p(0.2126) + t[1] * p(0.7152) + t[2] * p(0.0722);
    var ys: [16]f32 = @splat(0);
    var crs: [16]f32 = @splat(0);
    var cbs: [16]f32 = @splat(0);
    ys[0..LP].* = y;
    crs[0..LP].* = t[0] - y;
    cbs[0..LP].* = t[2] - y;
    cell.y = ys;
    cell.cr = crs;
    cell.cb = cbs;
}

const EndpointErr = struct {
    err: u16,
    lo: u8,
    hi: u8,
};

const Solution = struct {
    index: u32,
    err: u64,
};

const MAX_PARTITIONS0 = 16;
const MAX_PARTITIONS1 = 64;
const MAX_PARTITIONS2 = 64;
const MAX_PARTITIONS3 = 64;
const MAX_PARTITIONS7 = 64;
const CHECKERBOARD_PARTITION_INDEX = 34;
const MODE1_OPTIMAL_INDEX = 2;
const MODE7_OPTIMAL_INDEX = 1;
const MODE6_OPTIMAL_INDEX = 5;
const MODE4_OPTIMAL_INDEX3 = 2;
const MODE4_OPTIMAL_INDEX2 = 1;
const MODE5_OPTIMAL_INDEX = 1;
const MODE0_OPTIMAL_INDEX = 2;

var g_mode_0_optimal_endpoints: [256][2][2]EndpointErr = undefined;
var g_mode_1_optimal_endpoints: [256][2]EndpointErr = undefined;
var g_mode_4_optimal_endpoints3: [256]u32 = undefined;
var g_mode_4_optimal_endpoints2: [256]u32 = undefined;
var g_mode_5_optimal_endpoints: [256]u32 = undefined;
var g_mode_6_optimal_endpoints: [256][2][2]EndpointErr = undefined;
var g_mode_7_optimal_endpoints: [256][2][2]EndpointErr = undefined;

var init_mutex: std.atomic.Mutex = .unlocked;
var codec_initialized: bool = false;

/// Build the endpoint-quantisation lookup tables. Idempotent and thread-safe;
/// the encoder calls it as well, so a caller cannot forget it. Each kernel is
/// a separate compilation with tables of its own, so this also has the kernel
/// this machine will use build its copy.
pub fn init() void {
    initTables();
    const params: Params = .{};
    var none: [0]u8 = .{};
    const no_pixels: [0][4]u8 = .{};
    kernel()(&none, &no_pixels, 0, &params);
}

fn initTables() void {
    // Keep the ready check lock-free. A lock taken on every block once cost
    // 89% of an ultrafast run with 32 workers.
    if (@atomicLoad(bool, &codec_initialized, .acquire)) return;
    while (!init_mutex.tryLock()) std.atomic.spinLoopHint();
    defer init_mutex.unlock();
    if (codec_initialized) return;

    // Mode 0: 444.1
    for (0..256) |ci| {
        const c: i32 = @intCast(ci);
        for (0..2) |hp| {
            for (0..2) |lp| {
                var best: EndpointErr = .{ .err = std.math.maxInt(u16), .lo = 0, .hi = 0 };
                for (0..16) |li| {
                    const l: u32 = @intCast(li);
                    var low: u32 = ((l << 1) | @as(u32, @intCast(lp))) << 3;
                    low |= (low >> 5);
                    for (0..16) |hi| {
                        const h: u32 = @intCast(hi);
                        var high: u32 = ((h << 1) | @as(u32, @intCast(hp))) << 3;
                        high |= (high >> 5);
                        const k: i32 = @intCast((low * (64 - tables.weights3[MODE0_OPTIMAL_INDEX]) + high * tables.weights3[MODE0_OPTIMAL_INDEX] + 32) >> 6);
                        const err = (k - c) * (k - c);
                        if (err < best.err) {
                            best = .{ .err = @intCast(err), .lo = @intCast(l), .hi = @intCast(h) };
                        }
                    }
                }
                g_mode_0_optimal_endpoints[ci][hp][lp] = best;
            }
        }
    }

    // Mode 1: 666.1
    for (0..256) |ci| {
        const c: i32 = @intCast(ci);
        for (0..2) |lp| {
            var best: EndpointErr = .{ .err = std.math.maxInt(u16), .lo = 0, .hi = 0 };
            for (0..64) |li| {
                const l: u32 = @intCast(li);
                var low: u32 = ((l << 1) | @as(u32, @intCast(lp))) << 1;
                low |= (low >> 7);
                for (0..64) |hi| {
                    const h: u32 = @intCast(hi);
                    var high: u32 = ((h << 1) | @as(u32, @intCast(lp))) << 1;
                    high |= (high >> 7);
                    const k: i32 = @intCast((low * (64 - tables.weights3[MODE1_OPTIMAL_INDEX]) + high * tables.weights3[MODE1_OPTIMAL_INDEX] + 32) >> 6);
                    const err = (k - c) * (k - c);
                    if (err < best.err) {
                        best = .{ .err = @intCast(err), .lo = @intCast(l), .hi = @intCast(h) };
                    }
                }
            }
            g_mode_1_optimal_endpoints[ci][lp] = best;
        }
    }

    // Mode 6: 777.1 4-bit indices
    for (0..256) |ci| {
        const c: i32 = @intCast(ci);
        for (0..2) |hp| {
            for (0..2) |lp| {
                var best: EndpointErr = .{ .err = std.math.maxInt(u16), .lo = 0, .hi = 0 };
                for (0..128) |li| {
                    const l: u32 = @intCast(li);
                    const low: u32 = (l << 1) | @as(u32, @intCast(lp));
                    for (0..128) |hi| {
                        const h: u32 = @intCast(hi);
                        const high: u32 = (h << 1) | @as(u32, @intCast(hp));
                        const k: i32 = @intCast((low * (64 - tables.weights4[MODE6_OPTIMAL_INDEX]) + high * tables.weights4[MODE6_OPTIMAL_INDEX] + 32) >> 6);
                        const err = (k - c) * (k - c);
                        if (err < best.err) {
                            best = .{ .err = @intCast(err), .lo = @intCast(l), .hi = @intCast(h) };
                        }
                    }
                }
                g_mode_6_optimal_endpoints[ci][hp][lp] = best;
            }
        }
    }

    // Mode 5: 777 2-bit indices
    for (0..256) |ci| {
        const c: i32 = @intCast(ci);
        var best: EndpointErr = .{ .err = std.math.maxInt(u16), .lo = 0, .hi = 0 };
        for (0..128) |li| {
            const l: u32 = @intCast(li);
            var low: u32 = l << 1;
            low |= (low >> 7);
            for (0..128) |hi| {
                const h: u32 = @intCast(hi);
                var high: u32 = h << 1;
                high |= (high >> 7);
                const k: i32 = @intCast((low * (64 - tables.weights2[MODE5_OPTIMAL_INDEX]) + high * tables.weights2[MODE5_OPTIMAL_INDEX] + 32) >> 6);
                const err = (k - c) * (k - c);
                if (err < best.err) {
                    best = .{ .err = @intCast(err), .lo = @intCast(l), .hi = @intCast(h) };
                }
            }
        }
        g_mode_5_optimal_endpoints[ci] = @as(u32, best.lo) | (@as(u32, best.hi) << 8);
    }

    // Mode 4: 555 3-bit indices
    for (0..256) |ci| {
        const c: i32 = @intCast(ci);
        var best: EndpointErr = .{ .err = std.math.maxInt(u16), .lo = 0, .hi = 0 };
        for (0..32) |li| {
            const l: u32 = @intCast(li);
            var low: u32 = l << 3;
            low |= (low >> 5);
            for (0..32) |hi| {
                const h: u32 = @intCast(hi);
                var high: u32 = h << 3;
                high |= (high >> 5);
                const k: i32 = @intCast((low * (64 - tables.weights3[MODE4_OPTIMAL_INDEX3]) + high * tables.weights3[MODE4_OPTIMAL_INDEX3] + 32) >> 6);
                const err = (k - c) * (k - c);
                if (err < best.err) {
                    best = .{ .err = @intCast(err), .lo = @intCast(l), .hi = @intCast(h) };
                }
            }
        }
        g_mode_4_optimal_endpoints3[ci] = @as(u32, best.lo) | (@as(u32, best.hi) << 8);
    }

    // Mode 4: 555 2-bit indices
    for (0..256) |ci| {
        const c: i32 = @intCast(ci);
        var best: EndpointErr = .{ .err = std.math.maxInt(u16), .lo = 0, .hi = 0 };
        for (0..32) |li| {
            const l: u32 = @intCast(li);
            var low: u32 = l << 3;
            low |= (low >> 5);
            for (0..32) |hi| {
                const h: u32 = @intCast(hi);
                var high: u32 = h << 3;
                high |= (high >> 5);
                const k: i32 = @intCast((low * (64 - tables.weights2[MODE4_OPTIMAL_INDEX2]) + high * tables.weights2[MODE4_OPTIMAL_INDEX2] + 32) >> 6);
                const err = (k - c) * (k - c);
                if (err < best.err) {
                    best = .{ .err = @intCast(err), .lo = @intCast(l), .hi = @intCast(h) };
                }
            }
        }
        g_mode_4_optimal_endpoints2[ci] = @as(u32, best.lo) | (@as(u32, best.hi) << 8);
    }

    // Mode 7: 555.1 2-bit indices
    for (0..256) |ci| {
        const c: i32 = @intCast(ci);
        // `best` lives outside the p-bit loops because upstream declares it once
        // per component: the four stored entries are running minima, so an entry
        // can carry an earlier pair's endpoints and error. That is upstream's
        // table, and the encoder's choice depends on it.
        var best: EndpointErr = .{ .err = std.math.maxInt(u16), .lo = 0, .hi = 0 };
        for (0..2) |hp| {
            for (0..2) |lp| {
                for (0..32) |li| {
                    const l: u32 = @intCast(li);
                    var low: u32 = ((l << 1) | @as(u32, @intCast(lp))) << 2;
                    low |= (low >> 6);
                    for (0..32) |hi| {
                        const h: u32 = @intCast(hi);
                        var high: u32 = ((h << 1) | @as(u32, @intCast(hp))) << 2;
                        high |= (high >> 6);
                        const k: i32 = @intCast((low * (64 - tables.weights2[MODE7_OPTIMAL_INDEX]) + high * tables.weights2[MODE7_OPTIMAL_INDEX] + 32) >> 6);
                        const err = (k - c) * (k - c);
                        if (err < best.err) {
                            best = .{ .err = @intCast(err), .lo = @intCast(l), .hi = @intCast(h) };
                        }
                    }
                }
                g_mode_7_optimal_endpoints[ci][hp][lp] = best;
            }
        }
    }

    @atomicStore(bool, &codec_initialized, true, .release);
}

inline fn clampi(v: i32, lo: i32, hi: i32) i32 {
    return @min(@max(v, lo), hi);
}

inline fn clampf(v: f32, lo: f32, hi: f32) f32 {
    return @min(@max(v, lo), hi);
}

inline fn sqf(v: f32) f32 {
    return v * v;
}

inline fn toF(v: anytype) f32 {
    return @floatFromInt(v);
}

inline fn toI(v: f32) i32 {
    return @intFromFloat(v);
}

const CompressorParams = struct {
    num_selector_weights: u32 = 0,
    selector_weights: []const u32 = &.{},
    selector_weightsx: []const f32 = &.{},
    comp_bits: u32 = 0,
    weights: [4]u32 = .{ 1, 1, 1, 1 },
    has_alpha: bool = false,
    has_pbits: bool = false,
    endpoints_share_pbit: bool = false,
    perceptual: bool = false,
};

const CompressorResults = struct {
    best_overall_err: u64,
    low_endpoint: ColorQuad,
    high_endpoint: ColorQuad,
    pbits: [2]u32,
    selectors: *[16]i32,
    selectors_temp: *[16]i32,
};

inline fn colorQuadSetClamped(r: i32, g: i32, b: i32, a: i32) ColorQuad {
    return ColorQuad.set(clampi(r, 0, 255), clampi(g, 0, 255), clampi(b, 0, 255), clampi(a, 0, 255));
}

fn scaleColor(pC: *const ColorQuad, pParams: *const CompressorParams) ColorQuad {
    var res: ColorQuad = undefined;
    const n: u32 = pParams.comp_bits + @as(u32, @intFromBool(pParams.has_pbits));
    for (0..4) |i| {
        var v: u32 = @as(u32, @intCast(pC.c[i])) << @intCast(8 - n);
        v |= (v >> @intCast(n));
        res.c[i] = @intCast(v);
    }
    return res;
}

const pr_weight: f32 = (@as(f32, 0.5) / (@as(f32, 1.0) - @as(f32, 0.2126))) * (@as(f32, 0.5) / (@as(f32, 1.0) - @as(f32, 0.2126)));
const pb_weight: f32 = (@as(f32, 0.5) / (@as(f32, 1.0) - @as(f32, 0.0722))) * (@as(f32, 0.5) / (@as(f32, 1.0) - @as(f32, 0.0722)));

/// Error of one constant colour against each texel. The constant colour and
/// the weights do not change across the texels, so their conversions happen
/// once; each texel still truncates its own term before the integer sum.
fn sumColorDistanceRgb(pE1: *const ColorQuad, pixels: []const ColorQuad, perceptual: bool, weights: [4]u32) u64 {
    const c0 = toF(pE1.c[0]);
    const c1 = toF(pE1.c[1]);
    const c2 = toF(pE1.c[2]);
    const w0 = toF(weights[0]);
    const w1 = toF(weights[1]);
    const w2 = toF(weights[2]);
    var total: u64 = 0;
    if (perceptual) {
        const l1 = c0 * @as(f32, 0.2126) + c1 * @as(f32, 0.7152) + c2 * @as(f32, 0.0722);
        const cr1 = c0 - l1;
        const cb1 = c2 - l1;
        // `w * pr_weight * d` is `(w * pr_weight) * d`. The scales do not
        // change across the texels.
        const w1_cr = w1 * pr_weight;
        const w2_cb = w2 * pb_weight;
        for (pixels) |*pE2| {
            const l2 = toF(pE2.c[0]) * @as(f32, 0.2126) + toF(pE2.c[1]) * @as(f32, 0.7152) + toF(pE2.c[2]) * @as(f32, 0.0722);
            const cr2 = toF(pE2.c[0]) - l2;
            const cb2 = toF(pE2.c[2]) - l2;
            const dl = l1 - l2;
            const dcr = cr1 - cr2;
            const dcb = cb1 - cb2;
            total += @intFromFloat(w0 * sqf(dl) + w1_cr * sqf(dcr) + w2_cb * sqf(dcb));
        }
    } else {
        for (pixels) |*pE2| {
            const dr = c0 - toF(pE2.c[0]);
            const dg = c1 - toF(pE2.c[1]);
            const db = c2 - toF(pE2.c[2]);
            total += @intFromFloat(w0 * dr * dr + w1 * dg * dg + w2 * db * db);
        }
    }
    return total;
}

/// Error of one constant colour against each texel, alpha included. The
/// constant colour's alpha and the weight conversions sit outside the texel loop.
fn sumColorDistanceRgba(pE1: *const ColorQuad, pixels: []const ColorQuad, perceptual: bool, weights: [4]u32) u64 {
    const c0 = toF(pE1.c[0]);
    const c1 = toF(pE1.c[1]);
    const c2 = toF(pE1.c[2]);
    const a1 = toF(pE1.c[3]);
    const w0 = toF(weights[0]);
    const w1 = toF(weights[1]);
    const w2 = toF(weights[2]);
    const w3 = toF(weights[3]);
    var total: u64 = 0;
    if (perceptual) {
        const l1 = c0 * @as(f32, 0.2126) + c1 * @as(f32, 0.7152) + c2 * @as(f32, 0.0722);
        const cr1 = c0 - l1;
        const cb1 = c2 - l1;
        const w1_cr = w1 * pr_weight;
        const w2_cb = w2 * pb_weight;
        for (pixels) |*pE2| {
            const da = a1 - toF(pE2.c[3]);
            const a_err = w3 * (da * da);
            const l2 = toF(pE2.c[0]) * @as(f32, 0.2126) + toF(pE2.c[1]) * @as(f32, 0.7152) + toF(pE2.c[2]) * @as(f32, 0.0722);
            const cr2 = toF(pE2.c[0]) - l2;
            const cb2 = toF(pE2.c[2]) - l2;
            const dl = l1 - l2;
            const dcr = cr1 - cr2;
            const dcb = cb1 - cb2;
            total += @intFromFloat(w0 * sqf(dl) + w1_cr * sqf(dcr) + w2_cb * sqf(dcb) + a_err);
        }
    } else {
        for (pixels) |*pE2| {
            const da = a1 - toF(pE2.c[3]);
            const a_err = w3 * (da * da);
            const dr = c0 - toF(pE2.c[0]);
            const dg = c1 - toF(pE2.c[1]);
            const db = c2 - toF(pE2.c[2]);
            total += @intFromFloat(w0 * dr * dr + w1 * dg * dg + w2 * db * db + a_err);
        }
    }
    return total;
}

/// Upstream's `compute_least_squares_endpoints_rgb` and `_rgba`: the endpoints
/// that best fit the cell's colours for a fixed set of selectors.
///
/// Upstream keeps a scalar accumulator per channel; here the four channels are
/// the lanes of one vector, so each lane adds its own terms in texel order, as
/// its scalar did. The alpha lane is computed for an RGB cell and not stored.
inline fn computeLeastSquaresEndpoints(
    comptime channels: comptime_int,
    N: u32,
    pSelectors: []const i32,
    pSelector_weights: []const f32,
    pXl: *Vec4,
    pXh: *Vec4,
    pColors: []const ColorQuad,
) void {
    const F4 = @Vector(4, f32);
    // z00, z10, z11 and the texel's own weight, summed lane by lane; only the
    // first three sums are used.
    var z: F4 = @splat(0);
    var q00: F4 = @splat(0);
    var t: F4 = @splat(0);

    var i: u32 = 0;
    while (i < N) : (i += 1) {
        const sel: u32 = @intCast(pSelectors[i]);
        const row: F4 = pSelector_weights[sel * 4 ..][0..4].*;
        const color: F4 = @floatFromInt(@as(@Vector(4, i32), pColors[i].c));
        z += row;
        q00 += @as(F4, @splat(row[3])) * color;
        t += color;
    }

    const q10 = t - q00;

    const z00 = z[0];
    const z10 = z[1];
    const z11 = z[2];
    const z01 = z10;

    var det = z00 * z11 - z01 * z10;
    if (det != 0.0) det = 1.0 / det;

    const iz00 = z11 * det;
    const iz01 = -z01 * det;
    const iz10 = -z10 * det;
    const iz11 = z00 * det;

    const xl: [4]f32 = @as(F4, @splat(iz00)) * q00 + @as(F4, @splat(iz01)) * q10;
    const xh: [4]f32 = @as(F4, @splat(iz10)) * q00 + @as(F4, @splat(iz11)) * q10;
    for (0..channels) |c| {
        pXl.c[c] = xl[c];
        pXh.c[c] = xh[c];
    }
}

fn computeLeastSquaresEndpointsA(
    N: u32,
    pSelectors: []const i32,
    pSelector_weights: []const f32,
    pXl: *f32,
    pXh: *f32,
    pColors: []const ColorQuad,
) void {
    var z00: f32 = 0;
    var z10: f32 = 0;
    var z11: f32 = 0;
    var q00_a: f32 = 0;
    var q10_a: f32 = 0;
    var t_a: f32 = 0;

    var i: u32 = 0;
    while (i < N) : (i += 1) {
        const sel: u32 = @intCast(pSelectors[i]);
        z00 += pSelector_weights[sel * 4 + 0];
        z10 += pSelector_weights[sel * 4 + 1];
        z11 += pSelector_weights[sel * 4 + 2];
        const w = pSelector_weights[sel * 4 + 3];

        q00_a += w * toF(pColors[i].c[3]);
        t_a += toF(pColors[i].c[3]);
    }

    q10_a = t_a - q00_a;
    const z01 = z10;

    var det = z00 * z11 - z01 * z10;
    if (det != 0.0) det = 1.0 / det;

    const iz00 = z11 * det;
    const iz01 = -z01 * det;
    const iz10 = -z10 * det;
    const iz11 = z00 * det;

    pXl.* = iz00 * q00_a + iz01 * q10_a;
    pXh.* = iz10 * q00_a + iz11 * q10_a;
}
fn packMode1ToOneColor(
    pParams: *const CompressorParams,
    pResults: *CompressorResults,
    r: u32,
    g: u32,
    b: u32,
    pSelectors: []i32,
    num_pixels: u32,
    pPixels: []const ColorQuad,
) u64 {
    var best_err: u32 = std.math.maxInt(u32);
    var best_p: u32 = 0;

    for (0..2) |p| {
        const err: u32 = @as(u32, g_mode_1_optimal_endpoints[r][p].err) +
            @as(u32, g_mode_1_optimal_endpoints[g][p].err) +
            @as(u32, g_mode_1_optimal_endpoints[b][p].err);
        if (err < best_err) {
            best_err = err;
            best_p = @intCast(p);
        }
    }

    const pEr = &g_mode_1_optimal_endpoints[r][best_p];
    const pEg = &g_mode_1_optimal_endpoints[g][best_p];
    const pEb = &g_mode_1_optimal_endpoints[b][best_p];

    pResults.low_endpoint = ColorQuad.set(pEr.lo, pEg.lo, pEb.lo, 0);
    pResults.high_endpoint = ColorQuad.set(pEr.hi, pEg.hi, pEb.hi, 0);
    pResults.pbits[0] = best_p;
    pResults.pbits[1] = 0;

    for (0..num_pixels) |i| pSelectors[i] = MODE1_OPTIMAL_INDEX;

    var p: ColorQuad = undefined;
    for (0..3) |i| {
        var low: u32 = ((@as(u32, @intCast(pResults.low_endpoint.c[i])) << 1) | pResults.pbits[0]) << 1;
        low |= (low >> 7);
        var high: u32 = ((@as(u32, @intCast(pResults.high_endpoint.c[i])) << 1) | pResults.pbits[0]) << 1;
        high |= (high >> 7);
        p.c[i] = @intCast((low * (64 - tables.weights3[MODE1_OPTIMAL_INDEX]) + high * tables.weights3[MODE1_OPTIMAL_INDEX] + 32) >> 6);
    }
    p.c[3] = 255;

    const total_err = sumColorDistanceRgb(&p, pPixels[0..num_pixels], pParams.perceptual, pParams.weights);

    pResults.best_overall_err = total_err;
    return total_err;
}

fn packMode24ToOneColor(
    pParams: *const CompressorParams,
    pResults: *CompressorResults,
    r: u32,
    g: u32,
    b: u32,
    pSelectors: []i32,
    num_pixels: u32,
    pPixels: []const ColorQuad,
) u64 {
    var er: u32 = undefined;
    var eg: u32 = undefined;
    var eb: u32 = undefined;
    if (pParams.num_selector_weights == 8) {
        er = g_mode_4_optimal_endpoints3[r];
        eg = g_mode_4_optimal_endpoints3[g];
        eb = g_mode_4_optimal_endpoints3[b];
    } else {
        er = g_mode_4_optimal_endpoints2[r];
        eg = g_mode_4_optimal_endpoints2[g];
        eb = g_mode_4_optimal_endpoints2[b];
    }

    pResults.low_endpoint = ColorQuad.set(@intCast(er & 0xFF), @intCast(eg & 0xFF), @intCast(eb & 0xFF), 0);
    pResults.high_endpoint = ColorQuad.set(@intCast(er >> 8), @intCast(eg >> 8), @intCast(eb >> 8), 0);

    for (0..num_pixels) |i| {
        pSelectors[i] = if (pParams.num_selector_weights == 8) MODE4_OPTIMAL_INDEX3 else MODE4_OPTIMAL_INDEX2;
    }

    var p: ColorQuad = undefined;
    for (0..3) |i| {
        var low: u32 = @as(u32, @intCast(pResults.low_endpoint.c[i])) << 3;
        low |= (low >> 5);
        var high: u32 = @as(u32, @intCast(pResults.high_endpoint.c[i])) << 3;
        high |= (high >> 5);
        p.c[i] = if (pParams.num_selector_weights == 8)
            @intCast((low * (64 - tables.weights3[MODE4_OPTIMAL_INDEX3]) + high * tables.weights3[MODE4_OPTIMAL_INDEX3] + 32) >> 6)
        else
            @intCast((low * (64 - tables.weights2[MODE4_OPTIMAL_INDEX2]) + high * tables.weights2[MODE4_OPTIMAL_INDEX2] + 32) >> 6);
    }
    p.c[3] = 255;

    const total_err = sumColorDistanceRgb(&p, pPixels[0..num_pixels], pParams.perceptual, pParams.weights);

    pResults.best_overall_err = total_err;
    return total_err;
}

fn packMode0ToOneColor(
    pParams: *const CompressorParams,
    pResults: *CompressorResults,
    r: u32,
    g: u32,
    b: u32,
    pSelectors: []i32,
    num_pixels: u32,
    pPixels: []const ColorQuad,
) u64 {
    var best_err: u32 = std.math.maxInt(u32);
    var best_p: u32 = 0;

    for (0..4) |p| {
        const err: u32 = @as(u32, g_mode_0_optimal_endpoints[r][p >> 1][p & 1].err) +
            @as(u32, g_mode_0_optimal_endpoints[g][p >> 1][p & 1].err) +
            @as(u32, g_mode_0_optimal_endpoints[b][p >> 1][p & 1].err);
        if (err < best_err) {
            best_err = err;
            best_p = @intCast(p);
        }
    }

    const pEr = &g_mode_0_optimal_endpoints[r][best_p >> 1][best_p & 1];
    const pEg = &g_mode_0_optimal_endpoints[g][best_p >> 1][best_p & 1];
    const pEb = &g_mode_0_optimal_endpoints[b][best_p >> 1][best_p & 1];

    pResults.low_endpoint = ColorQuad.set(pEr.lo, pEg.lo, pEb.lo, 0);
    pResults.high_endpoint = ColorQuad.set(pEr.hi, pEg.hi, pEb.hi, 0);
    pResults.pbits[0] = best_p & 1;
    pResults.pbits[1] = best_p >> 1;

    for (0..num_pixels) |i| pSelectors[i] = MODE0_OPTIMAL_INDEX;

    var p: ColorQuad = undefined;
    for (0..3) |i| {
        var low: u32 = ((@as(u32, @intCast(pResults.low_endpoint.c[i])) << 1) | pResults.pbits[0]) << 3;
        low |= (low >> 5);
        var high: u32 = ((@as(u32, @intCast(pResults.high_endpoint.c[i])) << 1) | pResults.pbits[1]) << 3;
        high |= (high >> 5);
        p.c[i] = @intCast((low * (64 - tables.weights3[MODE0_OPTIMAL_INDEX]) + high * tables.weights3[MODE0_OPTIMAL_INDEX] + 32) >> 6);
    }
    p.c[3] = 255;

    const total_err = sumColorDistanceRgb(&p, pPixels[0..num_pixels], pParams.perceptual, pParams.weights);

    pResults.best_overall_err = total_err;
    return total_err;
}

fn packMode6ToOneColor(
    pParams: *const CompressorParams,
    pResults: *CompressorResults,
    r: u32,
    g: u32,
    b: u32,
    a: u32,
    pSelectors: []i32,
    num_pixels: u32,
    pPixels: []const ColorQuad,
) u64 {
    var best_err: u32 = std.math.maxInt(u32);
    var best_p: u32 = 0;

    for (0..4) |p| {
        const hi_p = p >> 1;
        const lo_p = p & 1;
        const err: u32 = @as(u32, g_mode_6_optimal_endpoints[r][hi_p][lo_p].err) +
            @as(u32, g_mode_6_optimal_endpoints[g][hi_p][lo_p].err) +
            @as(u32, g_mode_6_optimal_endpoints[b][hi_p][lo_p].err) +
            @as(u32, g_mode_6_optimal_endpoints[a][hi_p][lo_p].err);
        if (err < best_err) {
            best_err = err;
            best_p = @intCast(p);
        }
    }

    const best_hi_p = best_p >> 1;
    const best_lo_p = best_p & 1;

    const pEr = &g_mode_6_optimal_endpoints[r][best_hi_p][best_lo_p];
    const pEg = &g_mode_6_optimal_endpoints[g][best_hi_p][best_lo_p];
    const pEb = &g_mode_6_optimal_endpoints[b][best_hi_p][best_lo_p];
    const pEa = &g_mode_6_optimal_endpoints[a][best_hi_p][best_lo_p];

    pResults.low_endpoint = ColorQuad.set(pEr.lo, pEg.lo, pEb.lo, pEa.lo);
    pResults.high_endpoint = ColorQuad.set(pEr.hi, pEg.hi, pEb.hi, pEa.hi);
    pResults.pbits[0] = best_lo_p;
    pResults.pbits[1] = best_hi_p;

    for (0..num_pixels) |i| pSelectors[i] = MODE6_OPTIMAL_INDEX;

    var p: ColorQuad = undefined;
    for (0..4) |i| {
        const low: u32 = (@as(u32, @intCast(pResults.low_endpoint.c[i])) << 1) | pResults.pbits[0];
        const high: u32 = (@as(u32, @intCast(pResults.high_endpoint.c[i])) << 1) | pResults.pbits[1];
        p.c[i] = @intCast((low * (64 - tables.weights4[MODE6_OPTIMAL_INDEX]) + high * tables.weights4[MODE6_OPTIMAL_INDEX] + 32) >> 6);
    }

    const total_err = sumColorDistanceRgba(&p, pPixels[0..num_pixels], pParams.perceptual, pParams.weights);

    pResults.best_overall_err = total_err;
    return total_err;
}

fn packMode7ToOneColor(
    pParams: *const CompressorParams,
    pResults: *CompressorResults,
    r: u32,
    g: u32,
    b: u32,
    a: u32,
    pSelectors: []i32,
    num_pixels: u32,
    pPixels: []const ColorQuad,
) u64 {
    var best_err: u32 = std.math.maxInt(u32);
    var best_p: u32 = 0;

    for (0..4) |p| {
        const hi_p = p >> 1;
        const lo_p = p & 1;
        const err: u32 = @as(u32, g_mode_7_optimal_endpoints[r][hi_p][lo_p].err) +
            @as(u32, g_mode_7_optimal_endpoints[g][hi_p][lo_p].err) +
            @as(u32, g_mode_7_optimal_endpoints[b][hi_p][lo_p].err) +
            @as(u32, g_mode_7_optimal_endpoints[a][hi_p][lo_p].err);
        if (err < best_err) {
            best_err = err;
            best_p = @intCast(p);
        }
    }

    const best_hi_p = best_p >> 1;
    const best_lo_p = best_p & 1;

    const pEr = &g_mode_7_optimal_endpoints[r][best_hi_p][best_lo_p];
    const pEg = &g_mode_7_optimal_endpoints[g][best_hi_p][best_lo_p];
    const pEb = &g_mode_7_optimal_endpoints[b][best_hi_p][best_lo_p];
    const pEa = &g_mode_7_optimal_endpoints[a][best_hi_p][best_lo_p];

    pResults.low_endpoint = ColorQuad.set(pEr.lo, pEg.lo, pEb.lo, pEa.lo);
    pResults.high_endpoint = ColorQuad.set(pEr.hi, pEg.hi, pEb.hi, pEa.hi);
    pResults.pbits[0] = best_lo_p;
    pResults.pbits[1] = best_hi_p;

    for (0..num_pixels) |i| pSelectors[i] = MODE7_OPTIMAL_INDEX;

    var p: ColorQuad = undefined;
    for (0..4) |i| {
        const low: u32 = (@as(u32, @intCast(pResults.low_endpoint.c[i])) << 1) | pResults.pbits[0];
        const high: u32 = (@as(u32, @intCast(pResults.high_endpoint.c[i])) << 1) | pResults.pbits[1];
        p.c[i] = @intCast((low * (64 - tables.weights2[MODE7_OPTIMAL_INDEX]) + high * tables.weights2[MODE7_OPTIMAL_INDEX] + 32) >> 6);
    }

    const total_err = sumColorDistanceRgba(&p, pPixels[0..num_pixels], pParams.perceptual, pParams.weights);

    pResults.best_overall_err = total_err;
    return total_err;
}

/// The endpoint pairs one `colorCellCompression` call has already scored.
///
/// Upstream scores every pair its search produces, and the search often
/// produces a pair again: 54% of the evaluations at the slowest preset on a
/// grainy photograph. A pair's error depends only on the pair, and a result is
/// replaced only by a strictly smaller error, so scoring one twice can change
/// nothing while the best error has not been raised in between — and within
/// one call it only falls. Skipping the repeat therefore leaves the bytes as
/// they were. A full set stops remembering, which only costs the skip.
const Seen = struct {
    keys: [64]u64 = undefined,
    len: u32 = 0,

    inline fn scoredBefore(self: *Seen, pLow: *const ColorQuad, pHigh: *const ColorQuad, pbits: *const [2]u32, has_pbits: bool) bool {
        // One byte per component. A mode with p-bits has at most seven bits a
        // component, which leaves the top bit of a byte for each p-bit.
        var key: u64 = 0;
        for (0..4) |c| {
            std.debug.assert(pLow.c[c] >= 0 and pLow.c[c] <= 255 and pHigh.c[c] >= 0 and pHigh.c[c] <= 255);
            std.debug.assert(!has_pbits or (pLow.c[c] < 128 and pHigh.c[c] < 128));
            key |= @as(u64, @intCast(pLow.c[c])) << @intCast(8 * c);
            key |= @as(u64, @intCast(pHigh.c[c])) << @intCast(32 + 8 * c);
        }
        std.debug.assert(pbits[0] <= 1 and pbits[1] <= 1 and (has_pbits or (pbits[0] | pbits[1]) == 0));
        key |= @as(u64, pbits[0]) << 7;
        key |= @as(u64, pbits[1]) << 39;

        for (self.keys[0..self.len]) |k| {
            if (k == key) return true;
        }
        if (self.len < self.keys.len) {
            self.keys[self.len] = key;
            self.len += 1;
        }
        return false;
    }
};

fn evaluateSolution(
    pLow: *const ColorQuad,
    pHigh: *const ColorQuad,
    pbits: *const [2]u32,
    pParams: *const CompressorParams,
    pResults: *CompressorResults,
    num_pixels: u32,
    cell: *const CellTexels,
    seen: *Seen,
) void {
    if (seen.scoredBefore(pLow, pHigh, pbits, pParams.has_pbits)) return;

    var quantMinColor = pLow.*;
    var quantMaxColor = pHigh.*;

    if (pParams.has_pbits) {
        var minPBit: u32 = undefined;
        var maxPBit: u32 = undefined;
        if (pParams.endpoints_share_pbit) {
            minPBit = pbits[0];
            maxPBit = pbits[0];
        } else {
            minPBit = pbits[0];
            maxPBit = pbits[1];
        }
        for (0..4) |c| {
            quantMinColor.c[c] = (pLow.c[c] << 1) | @as(i32, @intCast(minPBit));
            quantMaxColor.c[c] = (pHigh.c[c] << 1) | @as(i32, @intCast(maxPBit));
        }
    }

    const actualMinColor = scaleColor(&quantMinColor, pParams);
    const actualMaxColor = scaleColor(&quantMaxColor, pParams);

    const N: u32 = pParams.num_selector_weights;

    // Cells of eight texels or fewer, and selector tables of eight entries or
    // fewer, run in eight lanes: most cells are a subset of a partition, and
    // half the lanes is half the work on every target.
    const total_errf: f32 = if (N == 16)
        (if (num_pixels <= 8)
            evaluateLanes(16, 8, &actualMinColor, &actualMaxColor, pParams, num_pixels, cell, pResults.selectors_temp)
        else
            evaluateLanes(16, 16, &actualMinColor, &actualMaxColor, pParams, num_pixels, cell, pResults.selectors_temp))
    else if (num_pixels <= 8)
        evaluateLanes(8, 8, &actualMinColor, &actualMaxColor, pParams, num_pixels, cell, pResults.selectors_temp)
    else
        evaluateLanes(8, 16, &actualMinColor, &actualMaxColor, pParams, num_pixels, cell, pResults.selectors_temp);

    const total_err: u64 = @intCast(@as(i64, @intFromFloat(total_errf)));

    if (total_err < pResults.best_overall_err) {
        pResults.best_overall_err = total_err;
        pResults.low_endpoint = pLow.*;
        pResults.high_endpoint = pHigh.*;
        pResults.pbits[0] = pbits[0];
        pResults.pbits[1] = pbits[1];
        pResults.selectors.* = pResults.selectors_temp.*;
    }
}

/// Score one pair of endpoints against a cell: write each texel's selector and
/// return the cell's error as upstream's float sum.
///
/// This runs across lanes. A lane is a selector (`LS` of them) while the
/// candidate colours are built and a texel (`LP`) while they are scored, and
/// each computes exactly what upstream's scalar loop computes for it, in the
/// same order, so the bytes do not depend on how wide the target's registers
/// are. Lanes past the selector count or `num_pixels` are computed and never
/// read. The caller builds `px` once per cell: built here, its scalar stores
/// would stall the wide loads that follow.
inline fn evaluateLanes(
    comptime LS: comptime_int,
    comptime LP: comptime_int,
    pMin: *const ColorQuad,
    pMax: *const ColorQuad,
    pParams: *const CompressorParams,
    num_pixels: u32,
    cell: *const CellTexels,
    selectors: *[16]i32,
) f32 {
    const FS = @Vector(LS, f32);
    const FP = @Vector(LP, f32);
    const IP = @Vector(LP, i32);
    const S = struct {
        inline fn s(x: f32) FS {
            return @splat(x);
        }
        inline fn p(x: f32) FP {
            return @splat(x);
        }
    };
    const s = S.s;
    const p = S.p;

    const N: u32 = pParams.num_selector_weights;
    const nc: u32 = if (pParams.has_alpha) 4 else 3;

    const wr: f32 = toF(pParams.weights[0]);
    var wg: f32 = toF(pParams.weights[1]);
    var wb: f32 = toF(pParams.weights[2]);
    const wa: f32 = toF(pParams.weights[3]);
    // A weight of one multiplies exactly, so leaving it out changes nothing.
    const unit = wr == 1 and wg == 1 and wb == 1 and (nc == 3 or wa == 1);

    // The interpolation gives lane 0 the low colour and lane N-1 the high one
    // exactly: floor((c * 64 + 32) / 64) is c for an integer c.
    std.debug.assert(std.mem.eql(u32, pParams.selector_weights, switch (N) {
        4 => &tables.weights2,
        8 => &tables.weights3,
        else => &tables.weights4,
    }));
    const wv: FS = switch (N) {
        4 => comptime weightLanes(LS, &tables.weights2),
        8 => comptime weightLanes(LS, &tables.weights3),
        else => if (LS == 16) comptime weightLanes(LS, &tables.weights4) else unreachable,
    };
    var wcol: [4][LS]f32 = undefined;
    for (0..nc) |c| {
        const mixed: FS = (s(toF(pMin.c[c])) * (s(64.0) - wv) + s(toF(pMax.c[c])) * wv + s(32.0)) * s(1.0 / 64.0);
        const floored: FS = @floor(mixed);
        wcol[c] = floored;
    }

    var t: [4]FP = undefined;
    for (0..4) |c| t[c] = @as([16]f32, cell.px[c])[0..LP].*;

    var lane_sel: IP = @splat(0);
    var lane_err: FP = undefined;

    if (!pParams.perceptual) {
        if (LS == 16 and N == 16) {
            var l: [4]f32 = undefined;
            var d: [4]f32 = undefined;
            for (0..nc) |c| {
                l[c] = toF(pMin.c[c]);
                d[c] = toF(pMax.c[c]) - l[c];
            }
            // Endpoint components are integers, so this sum is 0 or at least 1.
            // Zero means the two endpoints are the same colour: every selector
            // matches, and upstream's `N / denom` is NaN. The cast of that NaN
            // is undefined; the exhaustive loop keeps selector 0 on a tie, and
            // `f = 0` lands there after the clamp to 1..N-1.
            var denom: f32 = d[0] * d[0] + d[1] * d[1] + d[2] * d[2];
            if (nc == 4) denom += d[3] * d[3];
            const f: f32 = if (denom == 0.0) 0.0 else toF(N) / denom;
            for (0..nc) |c| l[c] *= -d[c];

            var proj: FP = (t[0] * p(d[0]) + p(l[0])) + (t[1] * p(d[1]) + p(l[1])) + (t[2] * p(d[2]) + p(l[2]));
            if (nc == 4) proj += (t[3] * p(d[3]) + p(l[3]));

            var best_sel = @floor(proj * p(f) + p(0.5));
            best_sel = @min(@max(best_sel, p(1.0)), p(toF(N - 1)));
            const best_sel0 = best_sel - p(1.0);
            const sel1: [LP]i32 = @as(IP, @intFromFloat(best_sel));
            const sel0: [LP]i32 = @as(IP, @intFromFloat(best_sel0));

            var c0: [4][LP]f32 = undefined;
            var c1: [4][LP]f32 = undefined;
            for (0..LP) |k| {
                for (0..nc) |c| {
                    c0[c][k] = wcol[c][@intCast(sel0[k])];
                    c1[c][k] = wcol[c][@intCast(sel1[k])];
                }
            }

            const dr0 = @as(FP, c0[0]) - t[0];
            const dg0 = @as(FP, c0[1]) - t[1];
            const db0 = @as(FP, c0[2]) - t[2];
            const dr1 = @as(FP, c1[0]) - t[0];
            const dg1 = @as(FP, c1[1]) - t[1];
            const db1 = @as(FP, c1[2]) - t[2];
            var err0: FP = undefined;
            var err1: FP = undefined;
            if (unit) {
                err0 = dr0 * dr0 + dg0 * dg0 + db0 * db0;
                err1 = dr1 * dr1 + dg1 * dg1 + db1 * db1;
            } else {
                err0 = p(wr) * dr0 * dr0 + p(wg) * dg0 * dg0 + p(wb) * db0 * db0;
                err1 = p(wr) * dr1 * dr1 + p(wg) * dg1 * dg1 + p(wb) * db1 * db1;
            }
            if (nc == 4) {
                const da0 = @as(FP, c0[3]) - t[3];
                const da1 = @as(FP, c1[3]) - t[3];
                if (unit) {
                    err0 += da0 * da0;
                    err1 += da1 * da1;
                } else {
                    err0 += p(wa) * da0 * da0;
                    err1 += p(wa) * da1 * da1;
                }
            }

            lane_err = @min(err0, err1);
            lane_sel = @select(i32, lane_err == err0, @as(IP, sel0), @as(IP, sel1));
        } else {
            lane_err = @splat(1.0e30);
            const pwr = p(wr);
            const pwg = p(wg);
            const pwb = p(wb);
            const pwa = p(wa);
            for (0..N) |j| {
                const dr = p(wcol[0][j]) - t[0];
                const dg = p(wcol[1][j]) - t[1];
                const db = p(wcol[2][j]) - t[2];
                var err = if (unit) dr * dr + dg * dg + db * db else pwr * dr * dr + pwg * dg * dg + pwb * db * db;
                if (nc == 4) {
                    const da = p(wcol[3][j]) - t[3];
                    err += if (unit) da * da else pwa * da * da;
                }
                const better = err <= lane_err;
                lane_err = @select(f32, better, err, lane_err);
                lane_sel = @select(i32, better, @as(IP, @splat(@intCast(j))), lane_sel);
            }
        }
    } else {
        wg *= pr_weight;
        wb *= pb_weight;

        // Built once per cell in `fillCellChroma`, same products and the same
        // left-to-right sum. Lanes past the cell's width are zero and unread.
        const y: FP = @as([16]f32, cell.y)[0..LP].*;
        const cr: FP = @as([16]f32, cell.cr)[0..LP].*;
        const cb: FP = @as([16]f32, cell.cb)[0..LP].*;

        const wy: [LS]f32 = @as(FS, wcol[0]) * s(0.2126) + @as(FS, wcol[1]) * s(0.7152) + @as(FS, wcol[2]) * s(0.0722);
        const wcr: [LS]f32 = @as(FS, wcol[0]) - @as(FS, wy);
        const wcb: [LS]f32 = @as(FS, wcol[2]) - @as(FS, wy);

        lane_err = @splat(1.0e10);
        const pwr = p(wr);
        const pwg = p(wg);
        const pwb = p(wb);
        const pwa = p(wa);
        for (0..N) |j| {
            const dl = y - p(wy[j]);
            const dcr = cr - p(wcr[j]);
            const dcb = cb - p(wcb[j]);
            var err = pwr * dl * dl + pwg * dcr * dcr + pwb * dcb * dcb;
            if (nc == 4) {
                const da = t[3] - p(wcol[3][j]);
                err += pwa * da * da;
            }
            const better = err < lane_err;
            lane_err = @select(f32, better, err, lane_err);
            lane_sel = @select(i32, better, @as(IP, @splat(@intCast(j))), lane_sel);
        }
    }

    selectors[0..LP].* = lane_sel;

    // A lane past `num_pixels` adds zero, which leaves a sum of non-negative
    // terms as it was.
    const iota: IP = comptime blk: {
        var lanes: [LP]i32 = undefined;
        for (&lanes, 0..) |*lane, i| lane.* = i;
        break :blk lanes;
    };
    const live = @select(f32, iota < @as(IP, @splat(@intCast(num_pixels))), lane_err, p(0.0));
    if (cell.sum_is_exact) {
        // Every term is a whole number and so is every partial sum, all below
        // 2^24, so each addition is exact and the order cannot matter.
        return @reduce(.Add, live);
    }
    // Otherwise the sum keeps upstream's order: float addition is not
    // associative.
    var total_errf: f32 = 0;
    const errs: [LP]f32 = live;
    for (errs) |e| total_errf += e;
    return total_errf;
}
fn fixDegenerateEndpoints(
    mode: u32,
    pTrialMinColor: *ColorQuad,
    pTrialMaxColor: *ColorQuad,
    pXl: *const Vec4,
    pXh: *const Vec4,
    iscale: u32,
) void {
    if (mode == 1 or mode == 4) {
        for (0..3) |i| {
            if (pTrialMinColor.c[i] == pTrialMaxColor.c[i]) {
                if (@abs(pXl.c[i] - pXh.c[i]) > 0.0) {
                    const iscale_i: i32 = @intCast(iscale);
                    if (pTrialMinColor.c[i] > (iscale_i >> 1)) {
                        if (pTrialMinColor.c[i] > 0) {
                            pTrialMinColor.c[i] -= 1;
                        } else if (pTrialMaxColor.c[i] < iscale_i) {
                            pTrialMaxColor.c[i] += 1;
                        }
                    } else {
                        if (pTrialMaxColor.c[i] < iscale_i) {
                            pTrialMaxColor.c[i] += 1;
                        } else if (pTrialMinColor.c[i] > 0) {
                            pTrialMinColor.c[i] -= 1;
                        }
                    }

                    if (mode == 4) {
                        if (pTrialMinColor.c[i] > (iscale_i >> 1)) {
                            if (pTrialMaxColor.c[i] < iscale_i) {
                                pTrialMaxColor.c[i] += 1;
                            } else if (pTrialMinColor.c[i] > 0) {
                                pTrialMinColor.c[i] -= 1;
                            }
                        } else {
                            if (pTrialMinColor.c[i] > 0) {
                                pTrialMinColor.c[i] -= 1;
                            } else if (pTrialMaxColor.c[i] < iscale_i) {
                                pTrialMaxColor.c[i] += 1;
                            }
                        }
                    }
                }
            }
        }
    }
}

fn findOptimalSolution(
    mode: u32,
    pXl: *Vec4,
    pXh: *Vec4,
    pParams: *const CompressorParams,
    pResults: *CompressorResults,
    pbit_search: bool,
    num_pixels: u32,
    cell: *const CellTexels,
    seen: *Seen,
) u64 {
    var xl = pXl.*;
    var xh = pXh.*;

    for (0..4) |c| {
        xl.c[c] = clampf(xl.c[c], 0.0, 1.0);
        xh.c[c] = clampf(xh.c[c], 0.0, 1.0);
    }

    if (pParams.has_pbits) {
        if (pbit_search) {
            const iscalep: i32 = @intCast((@as(u32, 1) << @intCast(pParams.comp_bits + 1)) - 1);
            const scalep: f32 = toF(iscalep);

            if (!pParams.endpoints_share_pbit) {
                var lo: [2]ColorQuad = undefined;
                var hi: [2]ColorQuad = undefined;

                for (0..2) |p| {
                    var xMinColor: ColorQuad = undefined;
                    var xMaxColor: ColorQuad = undefined;
                    const pi: i32 = @intCast(p);
                    for (0..4) |c| {
                        xMinColor.c[c] = toI((xl.c[c] * scalep - toF(pi)) / 2.0 + 0.5) * 2 + pi;
                        xMinColor.c[c] = clampi(xMinColor.c[c], pi, iscalep - 1 + pi);
                        xMaxColor.c[c] = toI((xh.c[c] * scalep - toF(pi)) / 2.0 + 0.5) * 2 + pi;
                        xMaxColor.c[c] = clampi(xMaxColor.c[c], pi, iscalep - 1 + pi);
                    }

                    lo[p] = xMinColor;
                    hi[p] = xMaxColor;

                    for (0..4) |c| {
                        lo[p].c[c] >>= 1;
                        hi[p].c[c] >>= 1;
                    }
                }

                fixDegenerateEndpoints(mode, &lo[0], &hi[0], &xl, &xh, @intCast(iscalep >> 1));
                fixDegenerateEndpoints(mode, &lo[1], &hi[1], &xl, &xh, @intCast(iscalep >> 1));

                var pbits: [2]u32 = undefined;

                pbits = .{ 0, 0 };
                evaluateSolution(&lo[0], &hi[0], &pbits, pParams, pResults, num_pixels, cell, seen);
                pbits = .{ 0, 1 };
                evaluateSolution(&lo[0], &hi[1], &pbits, pParams, pResults, num_pixels, cell, seen);
                pbits = .{ 1, 0 };
                evaluateSolution(&lo[1], &hi[0], &pbits, pParams, pResults, num_pixels, cell, seen);
                pbits = .{ 1, 1 };
                evaluateSolution(&lo[1], &hi[1], &pbits, pParams, pResults, num_pixels, cell, seen);
            } else {
                var lo: [2]ColorQuad = undefined;
                var hi: [2]ColorQuad = undefined;

                for (0..2) |p| {
                    var xMinColor: ColorQuad = undefined;
                    var xMaxColor: ColorQuad = undefined;
                    const pi: i32 = @intCast(p);
                    for (0..4) |c| {
                        xMinColor.c[c] = toI((xl.c[c] * scalep - toF(pi)) / 2.0 + 0.5) * 2 + pi;
                        xMinColor.c[c] = clampi(xMinColor.c[c], pi, iscalep - 1 + pi);
                        xMaxColor.c[c] = toI((xh.c[c] * scalep - toF(pi)) / 2.0 + 0.5) * 2 + pi;
                        xMaxColor.c[c] = clampi(xMaxColor.c[c], pi, iscalep - 1 + pi);
                    }

                    lo[p] = xMinColor;
                    hi[p] = xMaxColor;

                    for (0..4) |c| {
                        lo[p].c[c] >>= 1;
                        hi[p].c[c] >>= 1;
                    }
                }

                fixDegenerateEndpoints(mode, &lo[0], &hi[0], &xl, &xh, @intCast(iscalep >> 1));
                fixDegenerateEndpoints(mode, &lo[1], &hi[1], &xl, &xh, @intCast(iscalep >> 1));

                var pbits: [2]u32 = undefined;
                pbits = .{ 0, 0 };
                evaluateSolution(&lo[0], &hi[0], &pbits, pParams, pResults, num_pixels, cell, seen);
                pbits = .{ 1, 1 };
                evaluateSolution(&lo[1], &hi[1], &pbits, pParams, pResults, num_pixels, cell, seen);
            }
        } else {
            const iscalep: i32 = @intCast((@as(u32, 1) << @intCast(pParams.comp_bits + 1)) - 1);
            const scalep: f32 = toF(iscalep);

            const total_comps: usize = if (pParams.has_alpha) 4 else 3;

            var best_pbits: [2]u32 = undefined;
            var bestMinColor: ColorQuad = undefined;
            var bestMaxColor: ColorQuad = undefined;

            if (!pParams.endpoints_share_pbit) {
                var best_err0: f32 = 1.0e9;
                var best_err1: f32 = 1.0e9;

                for (0..2) |p| {
                    var xMinColor: ColorQuad = undefined;
                    var xMaxColor: ColorQuad = undefined;
                    const pi: i32 = @intCast(p);
                    for (0..4) |c| {
                        xMinColor.c[c] = toI((xl.c[c] * scalep - toF(pi)) / 2.0 + 0.5) * 2 + pi;
                        xMinColor.c[c] = clampi(xMinColor.c[c], pi, iscalep - 1 + pi);
                        xMaxColor.c[c] = toI((xh.c[c] * scalep - toF(pi)) / 2.0 + 0.5) * 2 + pi;
                        xMaxColor.c[c] = clampi(xMaxColor.c[c], pi, iscalep - 1 + pi);
                    }

                    const scaledLow = scaleColor(&xMinColor, pParams);
                    const scaledHigh = scaleColor(&xMaxColor, pParams);

                    var err0: f32 = 0;
                    var err1: f32 = 0;
                    for (0..total_comps) |c| {
                        err0 += sqf(toF(scaledLow.c[c]) - xl.c[c] * 255.0);
                        err1 += sqf(toF(scaledHigh.c[c]) - xh.c[c] * 255.0);
                    }

                    if (err0 < best_err0) {
                        best_err0 = err0;
                        best_pbits[0] = @intCast(p);
                        for (0..4) |c| bestMinColor.c[c] = xMinColor.c[c] >> 1;
                    }

                    if (err1 < best_err1) {
                        best_err1 = err1;
                        best_pbits[1] = @intCast(p);
                        for (0..4) |c| bestMaxColor.c[c] = xMaxColor.c[c] >> 1;
                    }
                }
            } else {
                var best_err: f32 = 1.0e9;

                for (0..2) |p| {
                    var xMinColor: ColorQuad = undefined;
                    var xMaxColor: ColorQuad = undefined;
                    const pi: i32 = @intCast(p);
                    for (0..4) |c| {
                        xMinColor.c[c] = toI((xl.c[c] * scalep - toF(pi)) / 2.0 + 0.5) * 2 + pi;
                        xMinColor.c[c] = clampi(xMinColor.c[c], pi, iscalep - 1 + pi);
                        xMaxColor.c[c] = toI((xh.c[c] * scalep - toF(pi)) / 2.0 + 0.5) * 2 + pi;
                        xMaxColor.c[c] = clampi(xMaxColor.c[c], pi, iscalep - 1 + pi);
                    }

                    const scaledLow = scaleColor(&xMinColor, pParams);
                    const scaledHigh = scaleColor(&xMaxColor, pParams);

                    var err: f32 = 0;
                    for (0..total_comps) |c| {
                        err += sqf(toF(scaledLow.c[c]) / 255.0 - xl.c[c]) + sqf(toF(scaledHigh.c[c]) / 255.0 - xh.c[c]);
                    }

                    if (err < best_err) {
                        best_err = err;
                        best_pbits[0] = @intCast(p);
                        best_pbits[1] = @intCast(p);
                        for (0..4) |c| {
                            bestMinColor.c[c] = xMinColor.c[c] >> 1;
                            bestMaxColor.c[c] = xMaxColor.c[c] >> 1;
                        }
                    }
                }
            }

            fixDegenerateEndpoints(mode, &bestMinColor, &bestMaxColor, &xl, &xh, @intCast(iscalep >> 1));

            if (pResults.best_overall_err == std.math.maxInt(u64) or
                !std.mem.eql(i32, &bestMinColor.c, &pResults.low_endpoint.c) or
                !std.mem.eql(i32, &bestMaxColor.c, &pResults.high_endpoint.c) or
                best_pbits[0] != pResults.pbits[0] or best_pbits[1] != pResults.pbits[1])
            {
                evaluateSolution(&bestMinColor, &bestMaxColor, &best_pbits, pParams, pResults, num_pixels, cell, seen);
            }
        }
    } else {
        const iscale: i32 = @intCast((@as(u32, 1) << @intCast(pParams.comp_bits)) - 1);
        const scale: f32 = toF(iscale);

        const trialMinColor = colorQuadSetClamped(
            toI(xl.c[0] * scale + 0.5),
            toI(xl.c[1] * scale + 0.5),
            toI(xl.c[2] * scale + 0.5),
            toI(xl.c[3] * scale + 0.5),
        );
        const trialMaxColor = colorQuadSetClamped(
            toI(xh.c[0] * scale + 0.5),
            toI(xh.c[1] * scale + 0.5),
            toI(xh.c[2] * scale + 0.5),
            toI(xh.c[3] * scale + 0.5),
        );

        var min_color = trialMinColor;
        var max_color = trialMaxColor;
        fixDegenerateEndpoints(mode, &min_color, &max_color, &xl, &xh, @intCast(iscale));

        if (pResults.best_overall_err == std.math.maxInt(u64) or
            !std.mem.eql(i32, &min_color.c, &pResults.low_endpoint.c) or
            !std.mem.eql(i32, &max_color.c, &pResults.high_endpoint.c))
        {
            const pbits = [2]u32{ 0, 0 };
            evaluateSolution(&min_color, &max_color, &pbits, pParams, pResults, num_pixels, cell, seen);
        }
    }

    return pResults.best_overall_err;
}
inline fn vecFromColor(pC: *const ColorQuad) Vec4 {
    return Vec4.set(toF(pC.c[0]), toF(pC.c[1]), toF(pC.c[2]), toF(pC.c[3]));
}

inline fn vecAdd(a: *const Vec4, b: *const Vec4) Vec4 {
    return Vec4.set(a.c[0] + b.c[0], a.c[1] + b.c[1], a.c[2] + b.c[2], a.c[3] + b.c[3]);
}

inline fn vecSub(a: *const Vec4, b: *const Vec4) Vec4 {
    return Vec4.set(a.c[0] - b.c[0], a.c[1] - b.c[1], a.c[2] - b.c[2], a.c[3] - b.c[3]);
}

inline fn vecMul(a: *const Vec4, s: f32) Vec4 {
    return Vec4.set(a.c[0] * s, a.c[1] * s, a.c[2] * s, a.c[3] * s);
}

inline fn vecDot(a: *const Vec4, b: *const Vec4) f32 {
    return a.c[0] * b.c[0] + a.c[1] * b.c[1] + a.c[2] * b.c[2] + a.c[3] * b.c[3];
}

inline fn vecNormalize(v: *Vec4) void {
    const s = v.c[0] * v.c[0] + v.c[1] * v.c[1] + v.c[2] * v.c[2] + v.c[3] * v.c[3];
    if (s != 0.0) {
        const inv = 1.0 / @sqrt(s);
        v.c[0] *= inv;
        v.c[1] *= inv;
        v.c[2] *= inv;
        v.c[3] *= inv;
    }
}

/// The selector sets one `colorCellCompression` call has already fitted.
///
/// The uber search perturbs the best selectors in up to twenty ways, and a
/// third of the results at the slowest preset are a set it has fitted before.
/// The fit depends only on the set, and what follows it only scores endpoint
/// pairs, which `Seen` shows changes nothing the second time; so a repeated
/// set is skipped. The p-bit search flag is the same for every trial of a
/// call: the one trial that qualifies it with `uber_level >= 2` runs only when
/// that holds.
const TriedSelectors = struct {
    keys: [24]u64 = undefined,
    len: u32 = 0,

    inline fn before(self: *TriedSelectors, num_pixels: u32, selectors: []const i32) bool {
        var key: u64 = 0;
        for (selectors[0..num_pixels], 0..) |sel, i| {
            std.debug.assert(sel >= 0 and sel < 16);
            key |= @as(u64, @intCast(sel)) << @intCast(4 * i);
        }
        for (self.keys[0..self.len]) |k| {
            if (k == key) return true;
        }
        if (self.len < self.keys.len) {
            self.keys[self.len] = key;
            self.len += 1;
        }
        return false;
    }
};

/// One trial of the endpoint search: fit endpoints to `selectors` and score
/// what they quantise to. True when the cell's error has reached zero.
inline fn trySelectors(
    mode: u32,
    pParams: *const CompressorParams,
    pResults: *CompressorResults,
    pbit_search: bool,
    num_pixels: u32,
    pPixels: []const ColorQuad,
    cell: *const CellTexels,
    seen: *Seen,
    tried: *TriedSelectors,
    selectors: []const i32,
) bool {
    if (tried.before(num_pixels, selectors)) return false;

    var xl = Vec4.scalar(0.0);
    var xh = Vec4.scalar(0.0);
    if (pParams.has_alpha) {
        computeLeastSquaresEndpoints(4, num_pixels, selectors, pParams.selector_weightsx, &xl, &xh, pPixels);
    } else {
        computeLeastSquaresEndpoints(3, num_pixels, selectors, pParams.selector_weightsx, &xl, &xh, pPixels);
        xl.c[3] = 255.0;
        xh.c[3] = 255.0;
    }

    xl = vecMul(&xl, 1.0 / 255.0);
    xh = vecMul(&xh, 1.0 / 255.0);

    return findOptimalSolution(mode, &xl, &xh, pParams, pResults, pbit_search, num_pixels, cell, seen) == 0;
}

fn colorCellCompression(
    mode: u32,
    pParams: *const CompressorParams,
    pResults: *CompressorResults,
    pComp_params: *const Params,
    num_pixels: u32,
    pPixels: []const ColorQuad,
    refinement: bool,
) u64 {
    pResults.best_overall_err = std.math.maxInt(u64);

    if (mode != 6 and mode != 7) {
        std.debug.assert(!pParams.has_alpha);
    }

    if (mode <= 2 or mode == 4 or mode >= 6) {
        const cr = pPixels[0].c[0];
        const cg = pPixels[0].c[1];
        const cb = pPixels[0].c[2];
        const ca = pPixels[0].c[3];

        var all_same = true;
        var i: u32 = 1;
        while (i < num_pixels) : (i += 1) {
            if (cr != pPixels[i].c[0] or cg != pPixels[i].c[1] or cb != pPixels[i].c[2] or ca != pPixels[i].c[3]) {
                all_same = false;
                break;
            }
        }

        if (all_same) {
            if (mode == 0)
                return packMode0ToOneColor(pParams, pResults, @intCast(cr), @intCast(cg), @intCast(cb), pResults.selectors, num_pixels, pPixels)
            else if (mode == 1)
                return packMode1ToOneColor(pParams, pResults, @intCast(cr), @intCast(cg), @intCast(cb), pResults.selectors, num_pixels, pPixels)
            else if (mode == 6)
                return packMode6ToOneColor(pParams, pResults, @intCast(cr), @intCast(cg), @intCast(cb), @intCast(ca), pResults.selectors, num_pixels, pPixels)
            else if (mode == 7)
                return packMode7ToOneColor(pParams, pResults, @intCast(cr), @intCast(cg), @intCast(cb), @intCast(ca), pResults.selectors, num_pixels, pPixels)
            else
                return packMode24ToOneColor(pParams, pResults, @intCast(cr), @intCast(cg), @intCast(cb), pResults.selectors, num_pixels, pPixels);
        }
    }

    const nc: u32 = if (pParams.has_alpha) 4 else 3;
    var cell: CellTexels = .{
        .px = texelLanes(pPixels, num_pixels),
        // The metric, weights and channel count are fixed for every candidate.
        .sum_is_exact = !pParams.perceptual and sumIsExact(pParams.weights, nc),
    };
    // Eight lanes when the cell fits in eight, matching `evaluateLanes`.
    if (pParams.perceptual) {
        if (num_pixels <= 8) fillCellChroma(8, &cell) else fillCellChroma(16, &cell);
    }
    var seen: Seen = .{};
    var tried: TriedSelectors = .{};

    var mean_color = Vec4.scalar(0.0);
    for (0..num_pixels) |k| {
        const color = vecFromColor(&pPixels[k]);
        mean_color = vecAdd(&mean_color, &color);
    }

    const inv_n: f32 = 1.0 / toF(@as(i32, @intCast(num_pixels)));
    const mean_color_scaled = vecMul(&mean_color, inv_n);

    mean_color = vecMul(&mean_color, 1.0 / (toF(@as(i32, @intCast(num_pixels))) * 255.0));
    for (0..4) |c| mean_color.c[c] = clampf(mean_color.c[c], 0.0, 1.0);

    var axis: Vec4 = undefined;

    if (pParams.has_alpha) {
        var v = Vec4.scalar(0.0);
        var i: u32 = 0;
        while (i < num_pixels) : (i += 1) {
            var color = vecFromColor(&pPixels[i]);
            color = vecSub(&color, &mean_color_scaled);

            const a = vecMul(&color, color.c[0]);
            const b = vecMul(&color, color.c[1]);
            const c = vecMul(&color, color.c[2]);
            const d = vecMul(&color, color.c[3]);

            var n = if (i != 0) v else color;
            vecNormalize(&n);

            v.c[0] += vecDot(&a, &n);
            v.c[1] += vecDot(&b, &n);
            v.c[2] += vecDot(&c, &n);
            v.c[3] += vecDot(&d, &n);
        }
        axis = v;
        vecNormalize(&axis);
    } else {
        var cov: [6]f32 = .{ 0, 0, 0, 0, 0, 0 };

        var i: u32 = 0;
        while (i < num_pixels) : (i += 1) {
            const pV = &pPixels[i];
            const r = toF(pV.c[0]) - mean_color_scaled.c[0];
            const g = toF(pV.c[1]) - mean_color_scaled.c[1];
            const b = toF(pV.c[2]) - mean_color_scaled.c[2];

            cov[0] += r * r;
            cov[1] += r * g;
            cov[2] += r * b;
            cov[3] += g * g;
            cov[4] += g * b;
            cov[5] += b * b;
        }

        var vfr: f32 = 0.9;
        var vfg: f32 = 1.0;
        var vfb: f32 = 0.7;

        for (0..3) |_| {
            var r = vfr * cov[0] + vfg * cov[1] + vfb * cov[2];
            var g = vfr * cov[1] + vfg * cov[3] + vfb * cov[4];
            var b = vfr * cov[2] + vfg * cov[4] + vfb * cov[5];

            const m = @max(@max(@abs(r), @abs(g)), @abs(b));
            if (m > 1.0e-10) {
                const im = 1.0 / m;
                r *= im;
                g *= im;
                b *= im;
            }

            vfr = r;
            vfg = g;
            vfb = b;
        }

        var len = vfr * vfr + vfg * vfg + vfb * vfb;
        if (len < 1.0e-10) {
            axis = Vec4.scalar(0.0);
        } else {
            len = 1.0 / @sqrt(len);
            vfr *= len;
            vfg *= len;
            vfb *= len;
            axis = Vec4.set(vfr, vfg, vfb, 0);
        }
    }

    if (vecDot(&axis, &axis) < 0.5) {
        if (pParams.perceptual) {
            axis = Vec4.set(0.213, 0.715, 0.072, if (pParams.has_alpha) 0.715 else 0.0);
        } else {
            axis = Vec4.set(1.0, 1.0, 1.0, if (pParams.has_alpha) 1.0 else 0.0);
        }
        vecNormalize(&axis);
    }

    var l: f32 = 1.0e9;
    var h: f32 = -1.0e9;

    {
        var i: u32 = 0;
        while (i < num_pixels) : (i += 1) {
            const color = vecFromColor(&pPixels[i]);
            const q = vecSub(&color, &mean_color_scaled);
            const d = vecDot(&q, &axis);
            l = @min(l, d);
            h = @max(h, d);
        }
    }

    l *= (1.0 / 255.0);
    h *= (1.0 / 255.0);

    const b0 = vecMul(&axis, l);
    const b1 = vecMul(&axis, h);
    const c0 = vecAdd(&mean_color, &b0);
    const c1 = vecAdd(&mean_color, &b1);
    var min_color = vecSaturate(&c0);
    var max_color = vecSaturate(&c1);

    const white_vec = Vec4.scalar(1.0);
    if (vecDot(&min_color, &white_vec) > vecDot(&max_color, &white_vec)) {
        const temp = min_color;
        min_color = max_color;
        max_color = temp;
    }

    if (findOptimalSolution(mode, &min_color, &max_color, pParams, pResults, pComp_params.pbit_search, num_pixels, &cell, &seen) == 0)
        return 0;

    if (!refinement)
        return pResults.best_overall_err;

    var pass: u32 = 0;
    while (pass < pComp_params.refinement_passes) : (pass += 1) {
        if (trySelectors(mode, pParams, pResults, pComp_params.pbit_search, num_pixels, pPixels, &cell, &seen, &tried, pResults.selectors)) return 0;
    }

    if (pComp_params.uber_level > 0) {
        var selectors_temp: [16]i32 = @splat(0);
        var selectors_temp1: [16]i32 = undefined;
        for (0..num_pixels) |i| selectors_temp[i] = pResults.selectors[i];
        const best_selectors: F16 = @floatFromInt(@as(I16, selectors_temp));

        const max_selector: i32 = @intCast(pParams.num_selector_weights - 1);

        var min_sel: u32 = 16;
        var max_sel: u32 = 0;
        for (0..num_pixels) |i| {
            const sel: u32 = @intCast(selectors_temp[i]);
            min_sel = @min(min_sel, sel);
            max_sel = @max(max_sel, sel);
        }

        if ((pComp_params.uber1_mask & 1) != 0) {
            for (0..num_pixels) |i| {
                var sel: u32 = @intCast(selectors_temp[i]);
                if (sel == min_sel and sel < (pParams.num_selector_weights - 1)) sel += 1;
                selectors_temp1[i] = @intCast(sel);
            }

            if (trySelectors(mode, pParams, pResults, pComp_params.pbit_search, num_pixels, pPixels, &cell, &seen, &tried, &selectors_temp1)) return 0;
        }

        if ((pComp_params.uber1_mask & 2) != 0) {
            for (0..num_pixels) |i| {
                var sel: u32 = @intCast(selectors_temp[i]);
                if (sel == max_sel and sel > 0) sel -= 1;
                selectors_temp1[i] = @intCast(sel);
            }

            if (trySelectors(mode, pParams, pResults, pComp_params.pbit_search, num_pixels, pPixels, &cell, &seen, &tried, &selectors_temp1)) return 0;
        }

        if ((pComp_params.uber1_mask & 4) != 0) {
            for (0..num_pixels) |i| {
                var sel: u32 = @intCast(selectors_temp[i]);
                if (sel == min_sel and sel < (pParams.num_selector_weights - 1))
                    sel += 1
                else if (sel == max_sel and sel > 0)
                    sel -= 1;
                selectors_temp1[i] = @intCast(sel);
            }

            if (trySelectors(mode, pParams, pResults, pComp_params.pbit_search, num_pixels, pPixels, &cell, &seen, &tried, &selectors_temp1)) return 0;
        }

        const uber_err_thresh: u64 = (num_pixels * 56) >> 4;
        if (pComp_params.uber_level >= 2 and pResults.best_overall_err > uber_err_thresh) {
            // Upstream's ISPC computes Q = uber_level - 2 and scans from -Q to
            // 1; above the presets' maximum the window grows without bound, so
            // the documented maximum caps it.
            const Q: i32 = if (pComp_params.uber_level >= 4)
                @intCast(@min(pComp_params.uber_level - 2, 2))
            else
                1;
            const max_f = toF(max_selector);
            const max_lanes = splat(max_f);
            const half = splat(0.5);
            const zero = splat(0.0);
            var ly: i32 = -Q;
            while (ly <= 1) : (ly += 1) {
                const ly_f = toF(ly);
                // The numerator does not depend on the high end of the window.
                const numer = max_lanes * (best_selectors - splat(ly_f));
                var hy: i32 = max_selector - 1;
                while (hy <= (max_selector + Q)) : (hy += 1) {
                    if (ly == 0 and hy == max_selector) continue;

                    // Sixteen lanes, one division instead of sixteen; the
                    // lanes past the cell are zero selectors nobody reads.
                    const v = numer / splat(toF(hy) - ly_f) + half;
                    selectors_temp1 = @as(I16, @intFromFloat(@min(@max(@floor(v), zero), max_lanes)));

                    if (trySelectors(mode, pParams, pResults, pComp_params.pbit_search, num_pixels, pPixels, &cell, &seen, &tried, &selectors_temp1)) return 0;
                }
            }
        }
    }

    if (mode <= 2 or mode == 4 or mode >= 6) {
        var avg_results = CompressorResults{
            .best_overall_err = pResults.best_overall_err,
            .low_endpoint = pResults.low_endpoint,
            .high_endpoint = pResults.high_endpoint,
            .pbits = pResults.pbits,
            .selectors = pResults.selectors,
            .selectors_temp = pResults.selectors_temp,
        };

        const r: u32 = @intFromFloat(0.5 + mean_color.c[0] * 255.0);
        const g: u32 = @intFromFloat(0.5 + mean_color.c[1] * 255.0);
        const b: u32 = @intFromFloat(0.5 + mean_color.c[2] * 255.0);
        const a: u32 = @intFromFloat(0.5 + mean_color.c[3] * 255.0);

        var avg_err: u64 = undefined;
        if (mode == 0)
            avg_err = packMode0ToOneColor(pParams, &avg_results, r, g, b, pResults.selectors_temp, num_pixels, pPixels)
        else if (mode == 1)
            avg_err = packMode1ToOneColor(pParams, &avg_results, r, g, b, pResults.selectors_temp, num_pixels, pPixels)
        else if (mode == 6)
            avg_err = packMode6ToOneColor(pParams, &avg_results, r, g, b, a, pResults.selectors_temp, num_pixels, pPixels)
        else if (mode == 7)
            avg_err = packMode7ToOneColor(pParams, &avg_results, r, g, b, a, pResults.selectors_temp, num_pixels, pPixels)
        else
            avg_err = packMode24ToOneColor(pParams, &avg_results, r, g, b, pResults.selectors_temp, num_pixels, pPixels);

        if (avg_err < pResults.best_overall_err) {
            pResults.best_overall_err = avg_err;
            pResults.low_endpoint = avg_results.low_endpoint;
            pResults.high_endpoint = avg_results.high_endpoint;
            pResults.pbits[0] = avg_results.pbits[0];
            pResults.pbits[1] = avg_results.pbits[1];
            for (0..num_pixels) |i| pResults.selectors[i] = pResults.selectors_temp[i];
        }
    }

    return pResults.best_overall_err;
}

inline fn vecSaturate(v: *const Vec4) Vec4 {
    return Vec4.set(
        clampf(v.c[0], 0.0, 1.0),
        clampf(v.c[1], 0.0, 1.0),
        clampf(v.c[2], 0.0, 1.0),
        clampf(v.c[3], 0.0, 1.0),
    );
}
const Mask = @Vector(16, bool);

/// For sixteen consecutive partitions at a time, which of them put texel `k`
/// in subset `s`: `[group][k][s]`, one lane per partition of the group.
fn partitionLaneMasks(comptime table: []const u8, comptime subsets: usize) [4][16][3]Mask {
    @setEvalBranchQuota(100_000);
    var masks: [4][16][3]Mask = undefined;
    for (0..4) |group| {
        for (0..16) |k| {
            for (0..3) |subset| {
                var lanes: [16]bool = @splat(false);
                if (subset < subsets) {
                    for (0..16) |lane| lanes[lane] = table[(group * 16 + lane) * 16 + k] == subset;
                }
                masks[group][k][subset] = lanes;
            }
        }
    }
    return masks;
}

const partition2_lanes = partitionLaneMasks(&tables.partition2, 2);
const partition3_lanes = partitionLaneMasks(&tables.partition3, 3);

/// The estimated errors of sixteen consecutive partitions of a block, group
/// `group` of four: for each, the sum over its subsets of upstream's
/// `color_cell_compression_est` (or `_est_mode7`, with alpha).
///
/// Upstream takes one partition, gathers each subset's texels and runs a
/// scalar loop over them. Here a lane is a partition, and the loop runs over
/// the block's texels: at texel `k` each lane uses the bounds of the subset
/// its partition puts `k` in, computes that texel's term exactly as the scalar
/// loop does, and adds it to that subset's sum. A subset's float sum therefore
/// still runs over its texels in block order, the order they were gathered in;
/// the lanes whose partition puts `k` elsewhere add zero.
fn partitionEstimates(mode: u32, pParams: *const CompressorParams, px: *const [4]F16, bytes: *const [4]B16, group: u32, out: *[16]u64) void {
    // One copy per shape, so the subset and channel loops unroll.
    if (mode == 7)
        partitionEstimatesShape(2, 4, mode, pParams, px, bytes, group, out)
    else if (tables.num_subsets[mode] == 3)
        partitionEstimatesShape(3, 3, mode, pParams, px, bytes, group, out)
    else
        partitionEstimatesShape(2, 3, mode, pParams, px, bytes, group, out);
}

inline fn partitionEstimatesShape(
    comptime total_subsets: comptime_int,
    comptime nc: comptime_int,
    mode: u32,
    pParams: *const CompressorParams,
    px: *const [4]F16,
    bytes: *const [4]B16,
    group: u32,
    out: *[16]u64,
) void {
    @setEvalBranchQuota(10_000);
    std.debug.assert(pParams.num_selector_weights == 4 or pParams.num_selector_weights == 8);
    const masks = if (total_subsets == 3) &partition3_lanes[group] else &partition2_lanes[group];
    const N: u32 = @as(u32, 1) << @intCast(tables.color_index_bitcount[mode]);
    const inv_n = 1.0 / (toF(N) - 1.0);

    var texel_bytes: [nc][16]u8 = undefined;
    var texel: [nc][16]f32 = undefined;
    inline for (0..nc) |c| {
        texel_bytes[c] = bytes[c];
        texel[c] = px[c];
    }

    // Each subset's bounds, per partition, on the texel bytes: an integer
    // reduction is exact in any order.
    var lo: [total_subsets][nc]F16 = undefined;
    var di: [total_subsets][nc]F16 = undefined;
    var low: [total_subsets]F16 = undefined;
    var scale: [total_subsets]F16 = undefined;
    inline for (0..total_subsets) |s| {
        var low_s: F16 = undefined;
        var high_s: F16 = undefined;
        inline for (0..nc) |c| {
            var least: B16 = @splat(255);
            var most: B16 = @splat(0);
            for (0..16) |k| {
                const value: B16 = @splat(texel_bytes[c][k]);
                least = @min(least, @select(u8, masks[k][s], value, @as(B16, @splat(255))));
                most = @max(most, @select(u8, masks[k][s], value, @as(B16, @splat(0))));
            }
            const lo_c: F16 = @floatFromInt(least);
            const hi_c: F16 = @floatFromInt(most);
            lo[s][c] = lo_c;
            di[s][c] = hi_c - lo_c;
            // The first term starts the sum, as `far * sr + ...` does.
            low_s = if (c == 0) di[s][c] * lo_c else low_s + di[s][c] * lo_c;
            high_s = if (c == 0) di[s][c] * hi_c else high_s + di[s][c] * hi_c;
        }
        low[s] = low_s;
        scale[s] = splat(toF(N) - 1.0) / (high_s - low_s);
    }

    const weighted = if (nc == 4)
        !pParams.perceptual and (pParams.weights[0] != 1 or pParams.weights[1] != 1 or pParams.weights[2] != 1 or pParams.weights[3] != 1)
    else
        pParams.weights[0] != 1 or pParams.weights[1] != 1 or pParams.weights[2] != 1;
    var w: [nc]F16 = undefined;
    inline for (0..nc) |c| w[c] = splat(toF(pParams.weights[c]));

    var sums: [total_subsets]F16 = @splat(splat(0.0));
    for (0..16) |k| {
        // This texel's subset bounds, per partition.
        var lo_k: [nc]F16 = lo[total_subsets - 1];
        var di_k: [nc]F16 = di[total_subsets - 1];
        var low_k: F16 = low[total_subsets - 1];
        var scale_k: F16 = scale[total_subsets - 1];
        inline for (0..total_subsets - 1) |s| {
            const member = masks[k][s];
            inline for (0..nc) |c| {
                lo_k[c] = @select(f32, member, lo[s][c], lo_k[c]);
                di_k[c] = @select(f32, member, di[s][c], di_k[c]);
            }
            low_k = @select(f32, member, low[s], low_k);
            scale_k = @select(f32, member, scale[s], scale_k);
        }

        var d = di_k[0] * splat(texel[0][k]) + di_k[1] * splat(texel[1][k]) + di_k[2] * splat(texel[2][k]);
        if (nc == 4) d += di_k[3] * splat(texel[3][k]);
        const sel = @min(@max(@floor((d - low_k) * scale_k + splat(0.5)) * splat(inv_n), splat(0.0)), splat(1.0));

        var term: F16 = undefined;
        inline for (0..nc) |c| {
            const delta = (lo_k[c] + di_k[c] * sel) - splat(texel[c][k]);
            const square = if (weighted) w[c] * delta * delta else delta * delta;
            term = if (c == 0) square else term + square;
        }

        inline for (0..total_subsets) |s| {
            sums[s] += @select(f32, masks[k][s], term, splat(0.0));
        }
    }

    var total: @Vector(16, u64) = @splat(0);
    inline for (0..total_subsets) |s| {
        total += @intCast(@as(@Vector(16, i64), @intFromFloat(sums[s])));
    }
    out.* = total;
}

fn estimatePartition(mode: u32, pPixels: *const [16]ColorQuad, pComp_params: *const Params) u32 {
    const px = texelLanes(pPixels, 16);
    const bytes = texelBytes(pPixels);
    const total_subsets = tables.num_subsets[mode];
    const total_partitions = @min(pComp_params.max_partitions_mode[mode], @as(u32, 1) << @intCast(tables.partition_bits[mode]));

    if (total_partitions <= 1) return 0;

    var best_err: u64 = std.math.maxInt(u64);
    var best_partition: u32 = 0;

    var params: CompressorParams = .{};
    params.selector_weights = if (tables.color_index_bitcount[mode] == 2) &tables.weights2 else &tables.weights3;
    params.num_selector_weights = @as(u32, 1) << @intCast(tables.color_index_bitcount[mode]);
    params.weights = pComp_params.weights;

    if (mode >= 6) {
        for (0..4) |i| params.weights[i] *%= pComp_params.alpha_settings.mode67_error_weight_mul[i];
    }

    params.perceptual = pComp_params.perceptual;

    var partition: u32 = 0;
    var group_errs: [16]u64 = undefined;
    while (partition < total_partitions) : (partition += 1) {
        // Sixteen partitions are scored together, when the first is reached.
        if (partition % 16 == 0) partitionEstimates(mode, &params, &px, &bytes, partition / 16, &group_errs);
        const total_subset_err = group_errs[partition % 16];

        if (total_subset_err < best_err) {
            best_err = total_subset_err;
            best_partition = partition;
            if (best_err == 0) break;
        }

        if (total_subsets == 2) {
            if (partition == CHECKERBOARD_PARTITION_INDEX and best_partition != CHECKERBOARD_PARTITION_INDEX)
                break;
        }
    }

    return best_partition;
}

/// The partition-list request as a signed count. A request above the mode's
/// maximum behaves as that maximum: `estimatePartitionList` treats every value
/// at or above the partition count identically, and the conversion is signed.
fn partitionRequest(requested: u32, max: u32) i32 {
    return @intCast(@min(requested, max));
}

fn estimatePartitionList(
    mode: u32,
    pPixels: *const [16]ColorQuad,
    pComp_params: *const Params,
    pSolutions: []Solution,
    max_solutions_in: i32,
) u32 {
    const px = texelLanes(pPixels, 16);
    const bytes = texelBytes(pPixels);
    const orig_max_solutions = max_solutions_in;
    var max_solutions = max_solutions_in;

    const total_subsets = tables.num_subsets[mode];
    const total_partitions = @min(pComp_params.max_partitions_mode[mode], @as(u32, 1) << @intCast(tables.partition_bits[mode]));

    if (total_partitions <= 1) {
        pSolutions[0] = .{ .index = 0, .err = 0 };
        return 1;
    } else if (max_solutions >= @as(i32, @intCast(total_partitions))) {
        var i: u32 = 0;
        while (i < total_partitions) : (i += 1) {
            pSolutions[i] = .{ .index = i, .err = i };
        }
        return total_partitions;
    }

    const HIGH_FREQUENCY_SORTED_PARTITION_THRESHOLD: i32 = 4;
    if (total_subsets == 2) {
        if (max_solutions < HIGH_FREQUENCY_SORTED_PARTITION_THRESHOLD)
            max_solutions = HIGH_FREQUENCY_SORTED_PARTITION_THRESHOLD;
    }

    var params: CompressorParams = .{};
    params.selector_weights = if (tables.color_index_bitcount[mode] == 2) &tables.weights2 else &tables.weights3;
    params.num_selector_weights = @as(u32, 1) << @intCast(tables.color_index_bitcount[mode]);
    params.weights = pComp_params.weights;

    if (mode >= 6) {
        for (0..4) |i| params.weights[i] *%= pComp_params.alpha_settings.mode67_error_weight_mul[i];
    }

    params.perceptual = pComp_params.perceptual;

    var num_solutions: i32 = 0;

    var partition: u32 = 0;
    var group_errs: [16]u64 = undefined;
    while (partition < total_partitions) : (partition += 1) {
        // Sixteen partitions are scored together, when the first is reached.
        if (partition % 16 == 0) partitionEstimates(mode, &params, &px, &bytes, partition / 16, &group_errs);
        const total_subset_err = group_errs[partition % 16];

        var i: i32 = 0;
        while (i < num_solutions) : (i += 1) {
            if (total_subset_err < pSolutions[@intCast(i)].err) break;
        }

        if (i < num_solutions) {
            var solutions_to_move: i32 = (max_solutions - 1) - i;
            const num_elements_at_i: i32 = num_solutions - i;
            if (solutions_to_move > num_elements_at_i) solutions_to_move = num_elements_at_i;

            var j: i32 = solutions_to_move - 1;
            while (j >= 0) : (j -= 1) {
                pSolutions[@intCast(i + j + 1)] = pSolutions[@intCast(i + j)];
            }
        }

        if (num_solutions < max_solutions) num_solutions += 1;

        if (i < num_solutions) {
            pSolutions[@intCast(i)].err = total_subset_err;
            pSolutions[@intCast(i)].index = partition;
        }
    }

    return @intCast(@min(num_solutions, orig_max_solutions));
}

inline fn setBlockBits(pBytes: *[16]u8, val_in: u32, num_bits_in: u32, pCur_ofs: *u32) void {
    var val = val_in;
    var num_bits = num_bits_in;
    while (num_bits != 0) {
        const n = @min(8 - (pCur_ofs.* & 7), num_bits);
        pBytes[pCur_ofs.* >> 3] |= @intCast((val << @intCast(pCur_ofs.* & 7)) & 0xFF);
        val >>= @intCast(n);
        num_bits -= n;
        pCur_ofs.* += n;
    }
}

const OptResults = struct {
    mode: u32 = 0,
    partition: u32 = 0,
    selectors: [16]i32 = @splat(0),
    alpha_selectors: [16]i32 = @splat(0),
    low: [3]ColorQuad = @splat(ColorQuad.set(0, 0, 0, 0)),
    high: [3]ColorQuad = @splat(ColorQuad.set(0, 0, 0, 0)),
    pbits: [3][2]u32 = .{ .{ 0, 0 }, .{ 0, 0 }, .{ 0, 0 } },
    rotation: u32 = 0,
    index_selector: u32 = 0,
};

inline fn colorIndexSize(mode: u32, index_selector: u32) u32 {
    return tables.color_index_bitcount[mode] + index_selector;
}

inline fn alphaIndexSize(mode: u32, index_selector: u32) u32 {
    return @as(u32, tables.alpha_index_bitcount[mode]) -% index_selector;
}

inline fn modeHasSeparateAlphaSelectors(mode: u32) bool {
    return mode == 4 or mode == 5;
}

fn encodeBc7Block(pBlock: *[16]u8, pResults: *const OptResults) void {
    const best_mode = pResults.mode;
    const total_subsets = tables.num_subsets[best_mode];
    const total_partitions = @as(u32, 1) << @intCast(tables.partition_bits[best_mode]);

    const pPartition: []const u8 = if (total_subsets == 1)
        &tables.partition1
    else if (total_subsets == 2)
        tables.partition2[pResults.partition * 16 ..][0..16]
    else
        tables.partition3[pResults.partition * 16 ..][0..16];

    var color_selectors = pResults.selectors;
    var alpha_selectors = pResults.alpha_selectors;

    var low = pResults.low;
    var high = pResults.high;
    var pbits = pResults.pbits;

    var anchor = [3]i32{ -1, -1, -1 };

    var k: u32 = 0;
    while (k < total_subsets) : (k += 1) {
        var anchor_index: u32 = 0;
        if (k != 0) {
            if (total_subsets == 3 and k == 1) {
                anchor_index = tables.anchor_third_subset_1[pResults.partition];
            } else if (total_subsets == 3 and k == 2) {
                anchor_index = tables.anchor_third_subset_2[pResults.partition];
            } else {
                anchor_index = tables.anchor_second_subset[pResults.partition];
            }
        }

        anchor[k] = @intCast(anchor_index);

        const color_index_bits = colorIndexSize(best_mode, pResults.index_selector);
        const num_color_indices = @as(u32, 1) << @intCast(color_index_bits);

        if ((@as(u32, @intCast(color_selectors[anchor_index])) & (num_color_indices >> 1)) != 0) {
            for (0..16) |i| {
                if (pPartition[i] == k)
                    color_selectors[i] = @intCast((num_color_indices - 1) - @as(u32, @intCast(color_selectors[i])));
            }

            if (modeHasSeparateAlphaSelectors(best_mode)) {
                for (0..3) |q| {
                    const t = low[k].c[q];
                    low[k].c[q] = high[k].c[q];
                    high[k].c[q] = t;
                }
            } else {
                const tmp = low[k];
                low[k] = high[k];
                high[k] = tmp;
            }

            if (tables.mode_has_shared_p_bits[best_mode] == 0) {
                const t = pbits[k][0];
                pbits[k][0] = pbits[k][1];
                pbits[k][1] = t;
            }
        }

        if (modeHasSeparateAlphaSelectors(best_mode)) {
            const alpha_index_bits = alphaIndexSize(best_mode, pResults.index_selector);
            const num_alpha_indices = @as(u32, 1) << @intCast(alpha_index_bits);

            if ((@as(u32, @intCast(alpha_selectors[anchor_index])) & (num_alpha_indices >> 1)) != 0) {
                for (0..16) |i| {
                    if (pPartition[i] == k)
                        alpha_selectors[i] = @intCast((num_alpha_indices - 1) - @as(u32, @intCast(alpha_selectors[i])));
                }

                const t = low[k].c[3];
                low[k].c[3] = high[k].c[3];
                high[k].c[3] = t;
            }
        }
    }

    pBlock.* = @splat(0);
    var cur_bit_ofs: u32 = 0;

    setBlockBits(pBlock, @as(u32, 1) << @intCast(best_mode), best_mode + 1, &cur_bit_ofs);

    if (best_mode == 4 or best_mode == 5)
        setBlockBits(pBlock, pResults.rotation, 2, &cur_bit_ofs);

    if (best_mode == 4)
        setBlockBits(pBlock, pResults.index_selector, 1, &cur_bit_ofs);

    if (total_partitions > 1)
        setBlockBits(pBlock, pResults.partition, if (total_partitions == 64) 6 else 4, &cur_bit_ofs);

    const total_comps: u32 = if (best_mode >= 4) 4 else 3;
    var comp: u32 = 0;
    while (comp < total_comps) : (comp += 1) {
        var subset: u32 = 0;
        while (subset < total_subsets) : (subset += 1) {
            const bits: u32 = if (comp == 3) tables.alpha_precision[best_mode] else tables.color_precision[best_mode];
            setBlockBits(pBlock, @intCast(low[subset].c[comp]), bits, &cur_bit_ofs);
            setBlockBits(pBlock, @intCast(high[subset].c[comp]), bits, &cur_bit_ofs);
        }
    }

    if (tables.mode_has_p_bits[best_mode] != 0) {
        var subset: u32 = 0;
        while (subset < total_subsets) : (subset += 1) {
            setBlockBits(pBlock, pbits[subset][0], 1, &cur_bit_ofs);
            if (tables.mode_has_shared_p_bits[best_mode] == 0)
                setBlockBits(pBlock, pbits[subset][1], 1, &cur_bit_ofs);
        }
    }

    var y: u32 = 0;
    while (y < 4) : (y += 1) {
        var x: u32 = 0;
        while (x < 4) : (x += 1) {
            const idx = x + y * 4;

            var n = if (pResults.index_selector != 0)
                alphaIndexSize(best_mode, pResults.index_selector)
            else
                colorIndexSize(best_mode, pResults.index_selector);

            if (idx == anchor[0] or idx == anchor[1] or idx == anchor[2]) n -= 1;

            setBlockBits(pBlock, @intCast(if (pResults.index_selector != 0) alpha_selectors[idx] else color_selectors[idx]), n, &cur_bit_ofs);
        }
    }

    if (modeHasSeparateAlphaSelectors(best_mode)) {
        y = 0;
        while (y < 4) : (y += 1) {
            var x: u32 = 0;
            while (x < 4) : (x += 1) {
                const idx = x + y * 4;

                var n = if (pResults.index_selector != 0)
                    colorIndexSize(best_mode, pResults.index_selector)
                else
                    alphaIndexSize(best_mode, pResults.index_selector);

                if (idx == anchor[0] or idx == anchor[1] or idx == anchor[2]) n -= 1;

                setBlockBits(pBlock, @intCast(if (pResults.index_selector != 0) color_selectors[idx] else alpha_selectors[idx]), n, &cur_bit_ofs);
            }
        }
    }

    std.debug.assert(cur_bit_ofs == 128);
}

fn encodeBc7BlockMode6(pBlock: *[16]u8, pResults: *const OptResults) void {
    var low: ColorQuad = undefined;
    var high: ColorQuad = undefined;
    var pbits: [2]u32 = undefined;

    var invert_selectors: u32 = 0;
    if ((@as(u32, @intCast(pResults.selectors[0])) & 8) != 0) {
        invert_selectors = 15;
        low = pResults.high[0];
        high = pResults.low[0];
        pbits[0] = pResults.pbits[0][1];
        pbits[1] = pResults.pbits[0][0];
    } else {
        low = pResults.low[0];
        high = pResults.high[0];
        pbits[0] = pResults.pbits[0][0];
        pbits[1] = pResults.pbits[0][1];
    }

    var l: u64 = 0;
    l = 1 << 6;
    l |= @as(u64, @intCast(low.c[0])) << 7;
    l |= @as(u64, @intCast(high.c[0])) << 14;
    l |= @as(u64, @intCast(low.c[1])) << 21;
    l |= @as(u64, @intCast(high.c[1])) << 28;
    l |= @as(u64, @intCast(low.c[2])) << 35;
    l |= @as(u64, @intCast(high.c[2])) << 42;
    l |= @as(u64, @intCast(low.c[3])) << 49;
    l |= @as(u64, @intCast(high.c[3])) << 56;
    l |= @as(u64, pbits[0]) << 63;

    var h: u64 = pbits[1];
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[0]))) << 1;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[1]))) << 4;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[2]))) << 8;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[3]))) << 12;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[4]))) << 16;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[5]))) << 20;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[6]))) << 24;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[7]))) << 28;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[8]))) << 32;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[9]))) << 36;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[10]))) << 40;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[11]))) << 44;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[12]))) << 48;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[13]))) << 52;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[14]))) << 56;
    h |= @as(u64, invert_selectors ^ @as(u32, @intCast(pResults.selectors[15]))) << 60;

    std.mem.writeInt(u64, pBlock[0..8], l, .little);
    std.mem.writeInt(u64, pBlock[8..16], h, .little);
}
/// Upstream's alpha error term: `(be * be) * m_weights[3]` is `int32_t`
/// multiplied by `uint32_t`, so the product is `uint32_t` arithmetic and wraps.
/// The accumulator is `uint64_t`, so only the product wraps.
inline fn alphaErrorTerm(be: i32, weight: u32) u64 {
    return @as(u32, @intCast(be * be)) *% weight;
}

/// The alpha selector search of modes 4 and 5, one lane per texel and a byte
/// per lane: each texel takes the first of `vals` nearest its alpha, and the
/// block's error is the sum of `alphaErrorTerm` over the sixteen. Everything
/// here is integers, so the sum is reduced across the lanes.
///
/// The error needs only each texel's smallest distance; which value gave it
/// matters only for a candidate that wins, so the window searches ask for the
/// error alone and for the selectors afterwards.
inline fn alphaError(alpha: B16, vals: []const i32, weight: u32) u64 {
    var be: B16 = @splat(255);
    for (vals) |v| {
        const value: B16 = @splat(@intCast(v));
        be = @min(be, @max(alpha, value) - @min(alpha, value));
    }
    const distance: @Vector(16, u32) = be;
    const terms = (distance * distance) *% @as(@Vector(16, u32), @splat(weight));
    // Sixteen terms of at most 255 * 255 * weight fit a u32 sum up to this
    // weight, which spares widening every lane.
    if (weight <= 4128) return @reduce(.Add, terms);
    return @reduce(.Add, @as(@Vector(16, u64), terms));
}

inline fn alphaPick(alpha: B16, vals: []const i32, selectors: *[16]i32) void {
    const first: B16 = @splat(@intCast(vals[0]));
    var be: B16 = @max(alpha, first) - @min(alpha, first);
    var s: B16 = @splat(0);
    for (vals[1..], 1..) |v, j| {
        const value: B16 = @splat(@intCast(v));
        const e = @max(alpha, value) - @min(alpha, value);
        const better = e < be;
        be = @select(u8, better, e, be);
        s = @select(u8, better, @as(B16, @splat(@intCast(j))), s);
    }
    selectors.* = @as(I16, s);
}

inline fn alphaSelectors(alpha: B16, vals: []const i32, weight: u32, selectors: *[16]i32) u64 {
    alphaPick(alpha, vals, selectors);
    return alphaError(alpha, vals, weight);
}

inline fn alphaLane(pPixels: *const [16]ColorQuad) B16 {
    var lane: [16]u8 = undefined;
    for (pPixels, 0..) |*p, i| lane[i] = @intCast(p.c[3]);
    return lane;
}

fn handleAlphaBlockMode4(
    pPixels: *const [16]ColorQuad,
    pComp_params: *const Params,
    pParams: *CompressorParams,
    lo_a: u32,
    hi_a: u32,
    pOpt_results4: *OptResults,
    pMode4_err: *u64,
) void {
    const alpha = alphaLane(pPixels);
    pParams.has_alpha = false;
    pParams.comp_bits = 5;
    pParams.has_pbits = false;
    pParams.endpoints_share_pbit = false;
    pParams.perceptual = pComp_params.perceptual;

    var index_selector: u32 = 0;
    while (index_selector < 2) : (index_selector += 1) {
        if ((pComp_params.mode4_index_mask & (@as(u32, 1) << @intCast(index_selector))) == 0) continue;

        if (index_selector != 0) {
            pParams.selector_weights = &tables.weights3;
            pParams.selector_weightsx = &tables.weights3x;
            pParams.num_selector_weights = 8;
        } else {
            pParams.selector_weights = &tables.weights2;
            pParams.selector_weightsx = &tables.weights2x;
            pParams.num_selector_weights = 4;
        }

        var selectors: [16]i32 = undefined;
        var selectors_temp: [16]i32 = undefined;
        var results = CompressorResults{
            .best_overall_err = 0,
            .low_endpoint = ColorQuad.set(0, 0, 0, 0),
            .high_endpoint = ColorQuad.set(0, 0, 0, 0),
            .pbits = .{ 0, 0 },
            .selectors = &selectors,
            .selectors_temp = &selectors_temp,
        };

        var trial_err = colorCellCompression(4, pParams, &results, pComp_params, 16, pPixels, true);

        var la: u32 = @min((lo_a + 2) >> 2, 63);
        var ha: u32 = @min((hi_a + 2) >> 2, 63);

        if (la == ha) {
            if (lo_a != hi_a) {
                if (ha != 63)
                    ha += 1
                else if (la != 0)
                    la -= 1;
            }
        }

        var best_alpha_err: u64 = std.math.maxInt(u64);
        var best_la: u32 = 0;
        var best_ha: u32 = 0;
        var best_alpha_selectors: [16]i32 = undefined;

        var pass: u32 = 0;
        while (pass < 2) : (pass += 1) {
            var vals: [8]i32 = undefined;

            if (index_selector == 0) {
                vals[0] = @intCast((la << 2) | (la >> 4));
                vals[7] = @intCast((ha << 2) | (ha >> 4));
                var i: u32 = 1;
                while (i < 7) : (i += 1) {
                    vals[i] = @intCast((@as(u32, @intCast(vals[0])) * (64 - tables.weights3[i]) + @as(u32, @intCast(vals[7])) * tables.weights3[i] + 32) >> 6);
                }
            } else {
                vals[0] = @intCast((la << 2) | (la >> 4));
                vals[3] = @intCast((ha << 2) | (ha >> 4));
                const w_s1: u32 = 21;
                const w_s2: u32 = 43;
                vals[1] = @intCast((@as(u32, @intCast(vals[0])) * (64 - w_s1) + @as(u32, @intCast(vals[3])) * w_s1 + 32) >> 6);
                vals[2] = @intCast((@as(u32, @intCast(vals[0])) * (64 - w_s2) + @as(u32, @intCast(vals[3])) * w_s2 + 32) >> 6);
            }

            var trial_alpha_err: u64 = 0;
            var trial_alpha_selectors: [16]i32 = undefined;

            trial_alpha_err = alphaSelectors(alpha, vals[0..if (index_selector == 0) 8 else 4], pParams.weights[3], &trial_alpha_selectors);

            if (trial_alpha_err < best_alpha_err) {
                best_alpha_err = trial_alpha_err;
                best_la = la;
                best_ha = ha;
                best_alpha_selectors = trial_alpha_selectors;
            }

            if (pass == 0) {
                var xl: f32 = 0;
                var xh: f32 = 0;
                computeLeastSquaresEndpointsA(
                    16,
                    &trial_alpha_selectors,
                    if (index_selector != 0) &tables.weights2x else &tables.weights3x,
                    &xl,
                    &xh,
                    pPixels,
                );
                if (xl > xh) std.mem.swap(f32, &xl, &xh);
                la = @intCast(clampi(toI(@floor(xl * (63.0 / 255.0) + 0.5)), 0, 63));
                ha = @intCast(clampi(toI(@floor(xh * (63.0 / 255.0) + 0.5)), 0, 63));
            }
        }

        // A candidate replaces the best only with a strictly smaller error,
        // so a best of zero — every opaque block's unrotated alpha — makes
        // the window below a search that cannot find anything.
        if (pComp_params.uber_level > 0 and best_alpha_err != 0) {
            const D: i32 = @intCast(@min(pComp_params.uber_level, 3));
            var ld: i32 = -D;
            while (ld <= D) : (ld += 1) {
                var hd: i32 = -D;
                while (hd <= D) : (hd += 1) {
                    la = @intCast(clampi(@as(i32, @intCast(best_la)) + ld, 0, 63));
                    ha = @intCast(clampi(@as(i32, @intCast(best_ha)) + hd, 0, 63));

                    var vals: [8]i32 = undefined;

                    if (index_selector == 0) {
                        vals[0] = @intCast((la << 2) | (la >> 4));
                        vals[7] = @intCast((ha << 2) | (ha >> 4));
                        var i: u32 = 1;
                        while (i < 7) : (i += 1) {
                            vals[i] = @intCast((@as(u32, @intCast(vals[0])) * (64 - tables.weights3[i]) + @as(u32, @intCast(vals[7])) * tables.weights3[i] + 32) >> 6);
                        }
                    } else {
                        vals[0] = @intCast((la << 2) | (la >> 4));
                        vals[3] = @intCast((ha << 2) | (ha >> 4));
                        const w_s1: u32 = 21;
                        const w_s2: u32 = 43;
                        vals[1] = @intCast((@as(u32, @intCast(vals[0])) * (64 - w_s1) + @as(u32, @intCast(vals[3])) * w_s1 + 32) >> 6);
                        vals[2] = @intCast((@as(u32, @intCast(vals[0])) * (64 - w_s2) + @as(u32, @intCast(vals[3])) * w_s2 + 32) >> 6);
                    }

                    var trial_alpha_err: u64 = 0;
                    var trial_alpha_selectors: [16]i32 = undefined;

                    trial_alpha_err = alphaError(alpha, vals[0..if (index_selector == 0) 8 else 4], pParams.weights[3]);

                    if (trial_alpha_err < best_alpha_err) {
                        alphaPick(alpha, vals[0..if (index_selector == 0) 8 else 4], &trial_alpha_selectors);
                        best_alpha_err = trial_alpha_err;
                        best_la = la;
                        best_ha = ha;
                        best_alpha_selectors = trial_alpha_selectors;
                    }
                }
            }
        }

        trial_err += best_alpha_err;

        if (trial_err < pMode4_err.*) {
            pMode4_err.* = trial_err;

            pOpt_results4.mode = 4;
            pOpt_results4.index_selector = index_selector;
            pOpt_results4.rotation = 0;
            pOpt_results4.partition = 0;

            pOpt_results4.low[0] = results.low_endpoint;
            pOpt_results4.high[0] = results.high_endpoint;
            pOpt_results4.low[0].c[3] = @intCast(best_la);
            pOpt_results4.high[0].c[3] = @intCast(best_ha);

            pOpt_results4.selectors = selectors;
            pOpt_results4.alpha_selectors = best_alpha_selectors;
        }
    }
}

fn handleAlphaBlockMode5(
    pPixels: *const [16]ColorQuad,
    pComp_params: *const Params,
    pParams: *CompressorParams,
    lo_a_in: u32,
    hi_a_in: u32,
    pOpt_results5: *OptResults,
    pMode5_err: *u64,
) void {
    const alpha = alphaLane(pPixels);
    var lo_a = lo_a_in;
    var hi_a = hi_a_in;

    pParams.selector_weights = &tables.weights2;
    pParams.selector_weightsx = &tables.weights2x;
    pParams.num_selector_weights = 4;

    pParams.comp_bits = 7;
    pParams.has_alpha = false;
    pParams.has_pbits = false;
    pParams.endpoints_share_pbit = false;
    pParams.perceptual = pComp_params.perceptual;

    var selectors_temp: [16]i32 = undefined;
    var results5 = CompressorResults{
        .best_overall_err = 0,
        .low_endpoint = ColorQuad.set(0, 0, 0, 0),
        .high_endpoint = ColorQuad.set(0, 0, 0, 0),
        .pbits = .{ 0, 0 },
        .selectors = &pOpt_results5.selectors,
        .selectors_temp = &selectors_temp,
    };

    pMode5_err.* = colorCellCompression(5, pParams, &results5, pComp_params, 16, pPixels, true);

    pOpt_results5.low[0] = results5.low_endpoint;
    pOpt_results5.high[0] = results5.high_endpoint;

    if (lo_a == hi_a) {
        pOpt_results5.low[0].c[3] = @intCast(lo_a);
        pOpt_results5.high[0].c[3] = @intCast(hi_a);
        for (0..16) |i| pOpt_results5.alpha_selectors[i] = 0;
    } else {
        var mode5_alpha_err: u64 = std.math.maxInt(u64);

        var pass: u32 = 0;
        while (pass < 2) : (pass += 1) {
            var vals: [4]i32 = undefined;
            vals[0] = @intCast(lo_a);
            vals[3] = @intCast(hi_a);

            const w_s1: u32 = 21;
            const w_s2: u32 = 43;
            vals[1] = @intCast((@as(u32, @intCast(vals[0])) * (64 - w_s1) + @as(u32, @intCast(vals[3])) * w_s1 + 32) >> 6);
            vals[2] = @intCast((@as(u32, @intCast(vals[0])) * (64 - w_s2) + @as(u32, @intCast(vals[3])) * w_s2 + 32) >> 6);

            var trial_alpha_selectors: [16]i32 = undefined;
            var trial_alpha_err: u64 = 0;

            trial_alpha_err = alphaSelectors(alpha, &vals, pParams.weights[3], &trial_alpha_selectors);

            if (trial_alpha_err < mode5_alpha_err) {
                mode5_alpha_err = trial_alpha_err;
                pOpt_results5.low[0].c[3] = @intCast(lo_a);
                pOpt_results5.high[0].c[3] = @intCast(hi_a);
                pOpt_results5.alpha_selectors = trial_alpha_selectors;
            }

            if (pass == 0) {
                var xl: f32 = 0;
                var xh: f32 = 0;
                computeLeastSquaresEndpointsA(16, &trial_alpha_selectors, &tables.weights2x, &xl, &xh, pPixels);

                var new_lo_a: u32 = @intCast(clampi(toI(@floor(xl + 0.5)), 0, 255));
                var new_hi_a: u32 = @intCast(clampi(toI(@floor(xh + 0.5)), 0, 255));
                if (new_lo_a > new_hi_a) std.mem.swap(u32, &new_lo_a, &new_hi_a);

                if (new_lo_a == lo_a and new_hi_a == hi_a) break;

                lo_a = new_lo_a;
                hi_a = new_hi_a;
            }
        }

        // As in mode 4: nothing is smaller than zero.
        if (pComp_params.uber_level > 0 and mode5_alpha_err != 0) {
            const D: i32 = @intCast(@min(pComp_params.uber_level, 3));
            var ld: i32 = -D;
            while (ld <= D) : (ld += 1) {
                var hd: i32 = -D;
                while (hd <= D) : (hd += 1) {
                    lo_a = @intCast(clampi(pOpt_results5.low[0].c[3] + ld, 0, 255));
                    hi_a = @intCast(clampi(pOpt_results5.high[0].c[3] + hd, 0, 255));

                    var vals: [4]i32 = undefined;
                    vals[0] = @intCast(lo_a);
                    vals[3] = @intCast(hi_a);

                    const w_s1: u32 = 21;
                    const w_s2: u32 = 43;
                    vals[1] = @intCast((@as(u32, @intCast(vals[0])) * (64 - w_s1) + @as(u32, @intCast(vals[3])) * w_s1 + 32) >> 6);
                    vals[2] = @intCast((@as(u32, @intCast(vals[0])) * (64 - w_s2) + @as(u32, @intCast(vals[3])) * w_s2 + 32) >> 6);

                    var trial_alpha_selectors: [16]i32 = undefined;
                    var trial_alpha_err: u64 = 0;

                    trial_alpha_err = alphaError(alpha, &vals, pParams.weights[3]);

                    if (trial_alpha_err < mode5_alpha_err) {
                        alphaPick(alpha, &vals, &trial_alpha_selectors);
                        mode5_alpha_err = trial_alpha_err;
                        pOpt_results5.low[0].c[3] = @intCast(lo_a);
                        pOpt_results5.high[0].c[3] = @intCast(hi_a);
                        pOpt_results5.alpha_selectors = trial_alpha_selectors;
                    }
                }
            }
        }

        pMode5_err.* += mode5_alpha_err;
    }

    pOpt_results5.mode = 5;
    pOpt_results5.index_selector = 0;
    pOpt_results5.rotation = 0;
    pOpt_results5.partition = 0;
}

fn handleAlphaBlock(
    pBlock: *[16]u8,
    pPixels: *const [16]ColorQuad,
    pComp_params: *const Params,
    pParams: *CompressorParams,
    lo_a: u32,
    hi_a: u32,
) bool {
    pParams.perceptual = pComp_params.perceptual;

    var opt_results: OptResults = .{};
    var best_err: u64 = std.math.maxInt(u64);

    if (pComp_params.alpha_settings.use_mode4) {
        var params4 = pParams.*;
        const num_rotations: u32 = if (pComp_params.perceptual or !pComp_params.alpha_settings.use_mode4_rotation) 1 else 4;

        var rotation: u32 = 0;
        while (rotation < num_rotations) : (rotation += 1) {
            if ((pComp_params.mode4_rotation_mask & (@as(u32, 1) << @intCast(rotation))) == 0) continue;

            params4.weights = pParams.weights;
            if (rotation != 0) std.mem.swap(u32, &params4.weights[rotation - 1], &params4.weights[3]);

            var rot_pixels: [16]ColorQuad = undefined;
            var pTrial_pixels: *const [16]ColorQuad = pPixels;
            var trial_lo_a = lo_a;
            var trial_hi_a = hi_a;

            if (rotation != 0) {
                const range = rotatePixels(pPixels, rotation, &rot_pixels);
                trial_lo_a = range.lo;
                trial_hi_a = range.hi;
                pTrial_pixels = &rot_pixels;
            }

            var trial_opt_results4: OptResults = .{};
            var trial_mode4_err = best_err;

            handleAlphaBlockMode4(pTrial_pixels, pComp_params, &params4, trial_lo_a, trial_hi_a, &trial_opt_results4, &trial_mode4_err);

            if (trial_mode4_err < best_err) {
                best_err = trial_mode4_err;
                opt_results.mode = 4;
                opt_results.index_selector = trial_opt_results4.index_selector;
                opt_results.rotation = rotation;
                opt_results.partition = 0;
                opt_results.low[0] = trial_opt_results4.low[0];
                opt_results.high[0] = trial_opt_results4.high[0];
                opt_results.selectors = trial_opt_results4.selectors;
                opt_results.alpha_selectors = trial_opt_results4.alpha_selectors;
            }
        }
    }

    if (pComp_params.alpha_settings.use_mode6) {
        var params6 = pParams.*;
        for (0..4) |i| params6.weights[i] *%= pComp_params.alpha_settings.mode67_error_weight_mul[i];

        var selectors: [16]i32 = undefined;
        var selectors_temp: [16]i32 = undefined;
        var results6 = CompressorResults{
            .best_overall_err = 0,
            .low_endpoint = ColorQuad.set(0, 0, 0, 0),
            .high_endpoint = ColorQuad.set(0, 0, 0, 0),
            .pbits = .{ 0, 0 },
            .selectors = &selectors,
            .selectors_temp = &selectors_temp,
        };

        params6.selector_weights = &tables.weights4;
        params6.selector_weightsx = &tables.weights4x;
        params6.num_selector_weights = 16;
        params6.comp_bits = 7;
        params6.has_pbits = true;
        params6.endpoints_share_pbit = false;
        params6.has_alpha = true;

        const mode6_err = colorCellCompression(6, &params6, &results6, pComp_params, 16, pPixels, true);

        if (mode6_err < best_err) {
            best_err = mode6_err;
            opt_results.mode = 6;
            opt_results.index_selector = 0;
            opt_results.rotation = 0;
            opt_results.partition = 0;
            opt_results.low[0] = results6.low_endpoint;
            opt_results.high[0] = results6.high_endpoint;
            opt_results.pbits[0][0] = results6.pbits[0];
            opt_results.pbits[0][1] = results6.pbits[1];
            opt_results.selectors = selectors;
        }
    }

    if (pComp_params.alpha_settings.use_mode5) {
        var params5 = pParams.*;
        const num_rotations: u32 = if (pComp_params.perceptual or !pComp_params.alpha_settings.use_mode5_rotation) 1 else 4;

        var rotation: u32 = 0;
        while (rotation < num_rotations) : (rotation += 1) {
            if ((pComp_params.mode5_rotation_mask & (@as(u32, 1) << @intCast(rotation))) == 0) continue;

            params5.weights = pParams.weights;
            if (rotation != 0) std.mem.swap(u32, &params5.weights[rotation - 1], &params5.weights[3]);

            var rot_pixels: [16]ColorQuad = undefined;
            var pTrial_pixels: *const [16]ColorQuad = pPixels;
            var trial_lo_a = lo_a;
            var trial_hi_a = hi_a;

            if (rotation != 0) {
                const range = rotatePixels(pPixels, rotation, &rot_pixels);
                trial_lo_a = range.lo;
                trial_hi_a = range.hi;
                pTrial_pixels = &rot_pixels;
            }

            var trial_opt_results5: OptResults = .{};
            var trial_mode5_err: u64 = 0;

            handleAlphaBlockMode5(pTrial_pixels, pComp_params, &params5, trial_lo_a, trial_hi_a, &trial_opt_results5, &trial_mode5_err);

            if (trial_mode5_err < best_err) {
                best_err = trial_mode5_err;
                opt_results = trial_opt_results5;
                opt_results.rotation = rotation;
            }
        }
    }

    if (pComp_params.alpha_settings.use_mode7) {
        var solutions: [MAX_PARTITIONS7]Solution = undefined;
        const num_solutions = estimatePartitionList(7, pPixels, pComp_params, &solutions, partitionRequest(pComp_params.alpha_settings.max_mode7_partitions_to_try, MAX_PARTITIONS7));

        var params7 = pParams.*;
        for (0..4) |i| params7.weights[i] *%= pComp_params.alpha_settings.mode67_error_weight_mul[i];

        params7.selector_weights = &tables.weights2;
        params7.selector_weightsx = &tables.weights2x;
        params7.num_selector_weights = 4;
        params7.comp_bits = 5;
        params7.has_pbits = true;
        params7.endpoints_share_pbit = false;
        params7.has_alpha = true;

        var selectors_temp: [16]i32 = undefined;

        var solution_index: u32 = 0;
        while (solution_index < num_solutions) : (solution_index += 1) {
            const trial_partition = solutions[solution_index].index;
            var split: Split2 = .{};
            const trial_err = compressTwoSubsets(
                7,
                pPixels,
                trial_partition,
                &params7,
                pComp_params,
                &selectors_temp,
                num_solutions <= 2,
                best_err,
                &split,
            );

            if (trial_err < best_err) {
                best_err = trial_err;
                acceptTwoSubsets(&opt_results, &split, 7, trial_partition, true);
            }
        }

        if (num_solutions > 2 and opt_results.mode == 7) {
            const trial_partition = opt_results.partition;
            var split: Split2 = .{};
            const trial_err = compressTwoSubsets(7, pPixels, trial_partition, &params7, pComp_params, &selectors_temp, true, best_err, &split);

            if (trial_err < best_err) acceptTwoSubsets(&opt_results, &split, 7, trial_partition, true);
        }
    }

    // Upstream leaves the block undefined when the parameter set enables no
    // alpha mode: its `opt_results` is uninitialised there. The port reports
    // that instead, so the caller can fall back to mode 6 (see `compressBlock`).
    if (best_err == std.math.maxInt(u64)) return false;
    encodeBc7Block(pBlock, &opt_results);
    return true;
}
const Split2 = struct {
    total: [2]u32 = .{ 0, 0 },
    pixel_index: [2][16]i32 = undefined,
    selectors: [2][16]i32 = undefined,
    results: [2]CompressorResults = undefined,
};

fn compressTwoSubsets(
    mode: u32,
    pPixels: *const [16]ColorQuad,
    partition_index: u32,
    params: *const CompressorParams,
    comp_params: *const Params,
    selectors_temp: *[16]i32,
    refinement: bool,
    max_err: u64,
    out: *Split2,
) u64 {
    const pPartition = tables.partition2[partition_index * 16 ..][0..16];

    out.total = .{ 0, 0 };
    var subset_colors: [2][16]ColorQuad = undefined;
    for (0..16) |idx| {
        const p = pPartition[idx];
        subset_colors[p][out.total[p]] = pPixels[idx];
        out.pixel_index[p][out.total[p]] = @intCast(idx);
        out.total[p] += 1;
    }

    var trial_err: u64 = 0;
    var subset: u32 = 0;
    while (subset < 2) : (subset += 1) {
        const pResults = &out.results[subset];
        pResults.best_overall_err = 0;
        pResults.low_endpoint = ColorQuad.set(0, 0, 0, 0);
        pResults.high_endpoint = ColorQuad.set(0, 0, 0, 0);
        pResults.pbits = .{ 0, 0 };
        pResults.selectors = &out.selectors[subset];
        pResults.selectors_temp = selectors_temp;

        const err = colorCellCompression(
            mode,
            params,
            pResults,
            comp_params,
            out.total[subset],
            subset_colors[subset][0..out.total[subset]],
            refinement,
        );

        trial_err += err;
        if (trial_err > max_err) break;
    }

    return trial_err;
}

const Split3 = struct {
    total: [3]u32 = .{ 0, 0, 0 },
    pixel_index: [3][16]i32 = undefined,
    selectors: [3][16]i32 = undefined,
    results: [3]CompressorResults = undefined,
};

fn compressThreeSubsets(
    mode: u32,
    pPixels: *const [16]ColorQuad,
    partition_index: u32,
    params: *const CompressorParams,
    comp_params: *const Params,
    selectors_temp: *[16]i32,
    max_err: u64,
    out: *Split3,
) u64 {
    const pPartition = tables.partition3[partition_index * 16 ..][0..16];

    out.total = .{ 0, 0, 0 };
    var subset_colors: [3][16]ColorQuad = undefined;
    for (0..16) |idx| {
        const p = pPartition[idx];
        subset_colors[p][out.total[p]] = pPixels[idx];
        out.pixel_index[p][out.total[p]] = @intCast(idx);
        out.total[p] += 1;
    }

    var trial_err: u64 = 0;
    var subset: u32 = 0;
    while (subset < 3) : (subset += 1) {
        const pResults = &out.results[subset];
        pResults.best_overall_err = 0;
        pResults.low_endpoint = ColorQuad.set(0, 0, 0, 0);
        pResults.high_endpoint = ColorQuad.set(0, 0, 0, 0);
        pResults.pbits = .{ 0, 0 };
        pResults.selectors = &out.selectors[subset];
        pResults.selectors_temp = selectors_temp;

        const err = colorCellCompression(
            mode,
            params,
            pResults,
            comp_params,
            out.total[subset],
            subset_colors[subset][0..out.total[subset]],
            true,
        );

        trial_err += err;
        if (trial_err > max_err) break;
    }

    return trial_err;
}

fn acceptTwoSubsets(opt: *OptResults, split: *const Split2, mode: u32, partition_index: u32, second_pbit: bool) void {
    opt.mode = mode;
    opt.index_selector = 0;
    opt.rotation = 0;
    opt.partition = partition_index;

    for (0..2) |s| {
        for (0..split.total[s]) |i| {
            const pixel_index = split.pixel_index[s][i];
            opt.selectors[@intCast(pixel_index)] = split.selectors[s][i];
        }
        opt.low[s] = split.results[s].low_endpoint;
        opt.high[s] = split.results[s].high_endpoint;
        opt.pbits[s][0] = split.results[s].pbits[0];
        if (second_pbit) opt.pbits[s][1] = split.results[s].pbits[1];
    }
}

fn acceptThreeSubsets(opt: *OptResults, split: *const Split3, mode: u32, partition_index: u32) void {
    opt.mode = mode;
    opt.index_selector = 0;
    opt.rotation = 0;
    opt.partition = partition_index;

    for (0..3) |s| {
        for (0..split.total[s]) |i| {
            const pixel_index = split.pixel_index[s][i];
            opt.selectors[@intCast(pixel_index)] = split.selectors[s][i];
        }
        opt.low[s] = split.results[s].low_endpoint;
        opt.high[s] = split.results[s].high_endpoint;
        opt.pbits[s][0] = split.results[s].pbits[0];
        opt.pbits[s][1] = split.results[s].pbits[1];
    }
}

fn rotatePixels(pPixels: *const [16]ColorQuad, rotation: u32, rot_pixels: *[16]ColorQuad) struct { lo: u32, hi: u32 } {
    var lo: u32 = 255;
    var hi: u32 = 0;
    for (0..16) |i| {
        var c = pPixels[i];
        std.mem.swap(i32, &c.c[3], &c.c[rotation - 1]);
        rot_pixels[i] = c;
        lo = @min(lo, @as(u32, @intCast(c.c[3])));
        hi = @max(hi, @as(u32, @intCast(c.c[3])));
    }
    return .{ .lo = lo, .hi = hi };
}

fn handleOpaqueBlock(
    pBlock: *[16]u8,
    pPixels: *const [16]ColorQuad,
    pComp_params: *const Params,
    pParams: *CompressorParams,
) bool {
    var selectors_temp: [16]i32 = undefined;

    var opt_results: OptResults = .{};
    var best_err: u64 = std.math.maxInt(u64);

    if (pComp_params.opaque_settings.use_mode[6]) {
        pParams.selector_weights = &tables.weights4;
        pParams.selector_weightsx = &tables.weights4x;
        pParams.num_selector_weights = 16;
        pParams.comp_bits = 7;
        pParams.has_pbits = true;
        pParams.endpoints_share_pbit = false;
        pParams.perceptual = pComp_params.perceptual;

        var results6 = CompressorResults{
            .best_overall_err = 0,
            .low_endpoint = ColorQuad.set(0, 0, 0, 0),
            .high_endpoint = ColorQuad.set(0, 0, 0, 0),
            .pbits = .{ 0, 0 },
            .selectors = &opt_results.selectors,
            .selectors_temp = &selectors_temp,
        };

        best_err = colorCellCompression(6, pParams, &results6, pComp_params, 16, pPixels, true);

        opt_results.mode = 6;
        opt_results.index_selector = 0;
        opt_results.rotation = 0;
        opt_results.partition = 0;
        opt_results.low[0] = results6.low_endpoint;
        opt_results.high[0] = results6.high_endpoint;
        opt_results.pbits[0][0] = results6.pbits[0];
        opt_results.pbits[0][1] = results6.pbits[1];
    }

    var solutions2: [MAX_PARTITIONS3]Solution = undefined;
    var num_solutions2: u32 = 0;
    if (pComp_params.opaque_settings.use_mode[1] or pComp_params.opaque_settings.use_mode[3]) {
        if (pComp_params.opaque_settings.max_mode13_partitions_to_try == 1) {
            solutions2[0] = .{ .index = estimatePartition(1, pPixels, pComp_params), .err = 0 };
            num_solutions2 = 1;
        } else {
            num_solutions2 = estimatePartitionList(1, pPixels, pComp_params, &solutions2, partitionRequest(pComp_params.opaque_settings.max_mode13_partitions_to_try, MAX_PARTITIONS1));
        }
    }

    const disable_faster_part_selection = false;

    if (pComp_params.opaque_settings.use_mode[1]) {
        pParams.selector_weights = &tables.weights3;
        pParams.selector_weightsx = &tables.weights3x;
        pParams.num_selector_weights = 8;
        pParams.comp_bits = 6;
        pParams.has_pbits = true;
        pParams.endpoints_share_pbit = true;
        pParams.perceptual = pComp_params.perceptual;

        var solution_index: u32 = 0;
        while (solution_index < num_solutions2) : (solution_index += 1) {
            const trial_partition = solutions2[solution_index].index;

            var split: Split2 = .{};
            const trial_err = compressTwoSubsets(
                1,
                pPixels,
                trial_partition,
                pParams,
                pComp_params,
                &selectors_temp,
                (num_solutions2 <= 2) or disable_faster_part_selection,
                best_err,
                &split,
            );

            if (trial_err < best_err) {
                best_err = trial_err;
                acceptTwoSubsets(&opt_results, &split, 1, trial_partition, false);
            }
        }

        if (num_solutions2 > 2 and opt_results.mode == 1 and !disable_faster_part_selection) {
            const trial_partition = opt_results.partition;
            var split: Split2 = .{};
            const trial_err = compressTwoSubsets(1, pPixels, trial_partition, pParams, pComp_params, &selectors_temp, true, best_err, &split);

            if (trial_err < best_err) {
                best_err = trial_err;
                acceptTwoSubsets(&opt_results, &split, 1, trial_partition, false);
            }
        }
    }

    if (pComp_params.opaque_settings.use_mode[0]) {
        var solutions3: [MAX_PARTITIONS0]Solution = undefined;
        var num_solutions3: u32 = 0;
        if (pComp_params.opaque_settings.max_mode0_partitions_to_try == 1) {
            solutions3[0] = .{ .index = estimatePartition(0, pPixels, pComp_params), .err = 0 };
            num_solutions3 = 1;
        } else {
            num_solutions3 = estimatePartitionList(0, pPixels, pComp_params, &solutions3, partitionRequest(pComp_params.opaque_settings.max_mode0_partitions_to_try, MAX_PARTITIONS0));
        }

        pParams.selector_weights = &tables.weights3;
        pParams.selector_weightsx = &tables.weights3x;
        pParams.num_selector_weights = 8;
        pParams.comp_bits = 4;
        pParams.has_pbits = true;
        pParams.endpoints_share_pbit = false;
        pParams.perceptual = pComp_params.perceptual;

        var solution_index: u32 = 0;
        while (solution_index < num_solutions3) : (solution_index += 1) {
            const best_partition0 = solutions3[solution_index].index;

            var split: Split3 = .{};
            const mode0_err = compressThreeSubsets(0, pPixels, best_partition0, pParams, pComp_params, &selectors_temp, best_err, &split);

            if (mode0_err < best_err) {
                best_err = mode0_err;
                acceptThreeSubsets(&opt_results, &split, 0, best_partition0);
            }
        }
    }

    if (pComp_params.opaque_settings.use_mode[3]) {
        pParams.selector_weights = &tables.weights2;
        pParams.selector_weightsx = &tables.weights2x;
        pParams.num_selector_weights = 4;
        pParams.comp_bits = 7;
        pParams.has_pbits = true;
        pParams.endpoints_share_pbit = false;
        pParams.perceptual = pComp_params.perceptual;

        var solution_index: u32 = 0;
        while (solution_index < num_solutions2) : (solution_index += 1) {
            const trial_partition = solutions2[solution_index].index;

            var split: Split2 = .{};
            const trial_err = compressTwoSubsets(
                3,
                pPixels,
                trial_partition,
                pParams,
                pComp_params,
                &selectors_temp,
                (num_solutions2 <= 2) or disable_faster_part_selection,
                best_err,
                &split,
            );

            if (trial_err < best_err) {
                best_err = trial_err;
                acceptTwoSubsets(&opt_results, &split, 3, trial_partition, true);
            }
        }

        if (num_solutions2 > 2 and opt_results.mode == 3 and !disable_faster_part_selection) {
            const trial_partition = opt_results.partition;
            var split: Split2 = .{};
            const trial_err = compressTwoSubsets(3, pPixels, trial_partition, pParams, pComp_params, &selectors_temp, true, best_err, &split);

            if (trial_err < best_err) {
                best_err = trial_err;
                acceptTwoSubsets(&opt_results, &split, 3, trial_partition, true);
            }
        }
    }

    if (!pComp_params.perceptual and pComp_params.opaque_settings.use_mode[5]) {
        var params5 = pParams.*;

        var rotation: u32 = 0;
        while (rotation < 4) : (rotation += 1) {
            if ((pComp_params.mode5_rotation_mask & (@as(u32, 1) << @intCast(rotation))) == 0) continue;

            params5.weights = pParams.weights;
            if (rotation != 0) std.mem.swap(u32, &params5.weights[rotation - 1], &params5.weights[3]);

            var rot_pixels: [16]ColorQuad = undefined;
            var pTrial_pixels: *const [16]ColorQuad = pPixels;
            var trial_lo_a: u32 = 255;
            var trial_hi_a: u32 = 255;

            if (rotation != 0) {
                const range = rotatePixels(pPixels, rotation, &rot_pixels);
                trial_lo_a = range.lo;
                trial_hi_a = range.hi;
                pTrial_pixels = &rot_pixels;
            }

            var trial_opt_results5: OptResults = .{};
            var trial_mode5_err: u64 = 0;

            handleAlphaBlockMode5(pTrial_pixels, pComp_params, &params5, trial_lo_a, trial_hi_a, &trial_opt_results5, &trial_mode5_err);

            if (trial_mode5_err < best_err) {
                best_err = trial_mode5_err;
                opt_results = trial_opt_results5;
                opt_results.rotation = rotation;
            }
        }
    }

    if (pComp_params.opaque_settings.use_mode[2]) {
        var solutions3: [MAX_PARTITIONS2]Solution = undefined;
        var num_solutions3: u32 = 0;
        if (pComp_params.opaque_settings.max_mode2_partitions_to_try == 1) {
            solutions3[0] = .{ .index = estimatePartition(2, pPixels, pComp_params), .err = 0 };
            num_solutions3 = 1;
        } else {
            num_solutions3 = estimatePartitionList(2, pPixels, pComp_params, &solutions3, partitionRequest(pComp_params.opaque_settings.max_mode2_partitions_to_try, MAX_PARTITIONS2));
        }

        pParams.selector_weights = &tables.weights2;
        pParams.selector_weightsx = &tables.weights2x;
        pParams.num_selector_weights = 4;
        pParams.comp_bits = 5;
        pParams.has_pbits = false;
        pParams.endpoints_share_pbit = false;
        pParams.perceptual = pComp_params.perceptual;

        var solution_index: u32 = 0;
        while (solution_index < num_solutions3) : (solution_index += 1) {
            const best_partition2 = solutions3[solution_index].index;

            var split: Split3 = .{};
            const mode2_err = compressThreeSubsets(2, pPixels, best_partition2, pParams, pComp_params, &selectors_temp, best_err, &split);

            if (mode2_err < best_err) {
                best_err = mode2_err;
                acceptThreeSubsets(&opt_results, &split, 2, best_partition2);
            }
        }
    }

    if (!pComp_params.perceptual and pComp_params.opaque_settings.use_mode[4]) {
        var params4 = pParams.*;

        var rotation: u32 = 0;
        while (rotation < 4) : (rotation += 1) {
            if ((pComp_params.mode4_rotation_mask & (@as(u32, 1) << @intCast(rotation))) == 0) continue;

            params4.weights = pParams.weights;
            if (rotation != 0) std.mem.swap(u32, &params4.weights[rotation - 1], &params4.weights[3]);

            var rot_pixels: [16]ColorQuad = undefined;
            var pTrial_pixels: *const [16]ColorQuad = pPixels;
            var trial_lo_a: u32 = 255;
            var trial_hi_a: u32 = 255;

            if (rotation != 0) {
                const range = rotatePixels(pPixels, rotation, &rot_pixels);
                trial_lo_a = range.lo;
                trial_hi_a = range.hi;
                pTrial_pixels = &rot_pixels;
            }

            var trial_opt_results4: OptResults = .{};
            var trial_mode4_err = best_err;

            handleAlphaBlockMode4(pTrial_pixels, pComp_params, &params4, trial_lo_a, trial_hi_a, &trial_opt_results4, &trial_mode4_err);

            if (trial_mode4_err < best_err) {
                best_err = trial_mode4_err;
                opt_results.mode = 4;
                opt_results.index_selector = trial_opt_results4.index_selector;
                opt_results.rotation = rotation;
                opt_results.partition = 0;
                opt_results.low[0] = trial_opt_results4.low[0];
                opt_results.high[0] = trial_opt_results4.high[0];
                opt_results.selectors = trial_opt_results4.selectors;
                opt_results.alpha_selectors = trial_opt_results4.alpha_selectors;
            }
        }
    }

    // As in `handleAlphaBlock`: upstream's block is uninitialised when no opaque
    // mode is enabled, so the port reports it and the caller falls back to mode 6.
    if (best_err == std.math.maxInt(u64)) return false;
    encodeBc7Block(pBlock, &opt_results);
    return true;
}

// All solid-colour blocks can be encoded perfectly with mode 5.
fn handleBlockSolid(pBlock: *[16]u8, cr: u32, cg: u32, cb: u32, ca: u32) void {
    const er = g_mode_5_optimal_endpoints[cr];
    const eg = g_mode_5_optimal_endpoints[cg];
    const eb = g_mode_5_optimal_endpoints[cb];

    const lp = ColorQuad.set(@intCast(er & 0xFF), @intCast(eg & 0xFF), @intCast(eb & 0xFF), @intCast(ca));
    const hp = ColorQuad.set(@intCast(er >> 8), @intCast(eg >> 8), @intCast(eb >> 8), @intCast(ca));

    var opt: OptResults = .{};
    opt.mode = 5;
    opt.low[0] = lp;
    opt.high[0] = hp;
    opt.pbits[0][0] = 0;
    opt.pbits[0][1] = 0;
    opt.index_selector = 0;
    opt.rotation = 0;
    opt.partition = 0;
    for (0..16) |i| opt.selectors[i] = MODE5_OPTIMAL_INDEX;
    for (0..16) |i| opt.alpha_selectors[i] = 0;
    encodeBc7Block(pBlock, &opt);
}

fn handleOpaqueBlockMode6(
    pBlock: *[16]u8,
    pPixels: *const [16]ColorQuad,
    pComp_params: *const Params,
    pParams: *CompressorParams,
) void {
    var selectors_temp: [16]i32 = undefined;

    var opt_results: OptResults = .{};

    pParams.selector_weights = &tables.weights4;
    pParams.selector_weightsx = &tables.weights4x;
    pParams.num_selector_weights = 16;
    pParams.comp_bits = 7;
    pParams.has_pbits = true;
    pParams.endpoints_share_pbit = false;
    pParams.perceptual = pComp_params.perceptual;

    var results6 = CompressorResults{
        .best_overall_err = 0,
        .low_endpoint = ColorQuad.set(0, 0, 0, 0),
        .high_endpoint = ColorQuad.set(0, 0, 0, 0),
        .pbits = .{ 0, 0 },
        .selectors = &opt_results.selectors,
        .selectors_temp = &selectors_temp,
    };

    _ = colorCellCompression(6, pParams, &results6, pComp_params, 16, pPixels, true);

    opt_results.mode = 6;
    opt_results.index_selector = 0;
    opt_results.rotation = 0;
    opt_results.partition = 0;
    opt_results.low[0] = results6.low_endpoint;
    opt_results.high[0] = results6.high_endpoint;
    opt_results.pbits[0][0] = results6.pbits[0];
    opt_results.pbits[0][1] = results6.pbits[1];

    encodeBc7BlockMode6(pBlock, &opt_results);
}

/// Compress one block of 16 RGBA8 texels into 16 BC7 bytes.
/// Uses this compilation's code. Batch calls through `compressBlocks` or
/// `compressBlocksThreaded` use the selected kernel.
pub fn compressBlock(pixels: *const [16][4]u8, params: *const Params) [16]u8 {
    initTables();
    var block: [16]u8 = undefined;
    compressBlockInto(&block, pixels, params);
    return block;
}

// The caller prepares this kernel's endpoint tables before encoding.
fn compressBlockInto(block: *[16]u8, pixels: *const [16][4]u8, params: *const Params) void {
    var temp_pixels: [16]ColorQuad = undefined;

    var lo_r: i32 = 255;
    var hi_r: i32 = 0;
    var lo_g: i32 = 255;
    var hi_g: i32 = 0;
    var lo_b: i32 = 255;
    var hi_b: i32 = 0;
    var lo_a: f32 = 255;
    var hi_a: f32 = 0;

    for (0..16) |i| {
        const c = pixels[i];
        const r: i32 = c[0];
        const g: i32 = c[1];
        const b: i32 = c[2];
        const a: i32 = c[3];

        temp_pixels[i] = ColorQuad.set(r, g, b, a);

        lo_r = @min(lo_r, r);
        hi_r = @max(hi_r, r);
        lo_g = @min(lo_g, g);
        hi_g = @max(hi_g, g);
        lo_b = @min(lo_b, b);
        hi_b = @max(hi_b, b);

        const fa: f32 = toF(a);
        lo_a = @min(lo_a, fa);
        hi_a = @max(hi_a, fa);
    }

    const all_same = lo_r == hi_r and lo_g == hi_g and lo_b == hi_b and lo_a == hi_a;

    if (all_same) {
        handleBlockSolid(block, @intCast(lo_r), @intCast(lo_g), @intCast(lo_b), @intFromFloat(lo_a));
    } else if (lo_a < 255) {
        var params_inner: CompressorParams = .{};
        params_inner.weights = params.weights;
        if (!handleAlphaBlock(block, &temp_pixels, params, &params_inner, @intFromFloat(lo_a), @intFromFloat(hi_a))) {
            // No alpha mode was enabled, which upstream leaves undefined. Encode
            // the block with mode 6 alone, the fallback the contract promises.
            var fallback = params.*;
            fallback.alpha_settings.use_mode4 = false;
            fallback.alpha_settings.use_mode5 = false;
            fallback.alpha_settings.use_mode6 = true;
            fallback.alpha_settings.use_mode7 = false;
            _ = handleAlphaBlock(block, &temp_pixels, &fallback, &params_inner, @intFromFloat(lo_a), @intFromFloat(hi_a));
        }
    } else {
        var params_inner: CompressorParams = .{};
        params_inner.weights = params.weights;
        if (params.mode6_only) {
            handleOpaqueBlockMode6(block, &temp_pixels, params, &params_inner);
        } else if (!handleOpaqueBlock(block, &temp_pixels, params, &params_inner)) {
            // As above, for the opaque mode set.
            handleOpaqueBlockMode6(block, &temp_pixels, params, &params_inner);
        }
    }
}

fn compressBlockSlice(block: []u8, pixels: []const [4]u8, params: *const Params) void {
    // The sixteen texels are already contiguous, and the block is written
    // straight into the caller's bytes. `compressBlock` reads the texels into
    // its own colours before it produces a block.
    const px: *const [16][4]u8 = @ptrCast(pixels.ptr);
    const out: *[16]u8 = @ptrCast(block.ptr);
    compressBlockInto(out, px, params);
}

fn validate(blocks: []const u8, pixels: []const [4]u8) !void {
    if (blocks.len % 16 != 0) return error.LengthMismatch;
    const nblocks = blocks.len / 16;
    if (nblocks == 0) {
        if (pixels.len != 0) return error.LengthMismatch;
        return;
    }
    if (pixels.len != nblocks * 16) return error.LengthMismatch;
}

/// Compress a run of blocks with this compilation's own code. The lengths were
/// checked by the caller. Public for `bc7e_kernel.zig`, which exports it.
pub fn compressRange(blocks: []u8, pixels: []const [4]u8, params: *const Params) void {
    initTables();
    const nblocks = blocks.len / 16;
    var i: usize = 0;
    while (i < nblocks) : (i += 1) {
        compressBlockSlice(blocks[i * 16 ..][0..16], pixels[i * 16 ..][0..16], params);
    }
}

// Kernels. The encoder's loops are vectors of sixteen lanes, and how fast they
// run depends on what the compiler may assume about the CPU: built for plain
// x86-64, `@floor` is a library call per lane. So on x86-64 the build also
// compiles this file for the feature levels in `bc7e/levels.zig` that the
// target does not already guarantee, a ReleaseSafe build compiles it again
// without safety checks, and the first call picks the last usable one in that
// order. Every kernel is this same source with the same strict float
// semantics, so they all write the same bytes; the golden test runs each one
// the machine can execute.

pub const kernel_symbol_prefix = "bc7enc_bc7e_";

const Kernel = *const fn ([*]u8, [*]const [4]u8, usize, *const Params) callconv(.c) void;

/// The kernel names linked by `build.zig`. Empty inside a kernel object.
/// Outside x86-64, the only possible entry is ReleaseSafe's `base`.
const linked_kernels: []const []const u8 = if (@hasDecl(build_options, "bc7e_kernels")) build_options.bc7e_kernels else &.{};

fn ownKernel(blocks: [*]u8, pixels: [*]const [4]u8, count: usize, params: *const Params) callconv(.c) void {
    compressRange(blocks[0 .. count * 16], pixels[0 .. count * 16], params);
}

const KernelChoice = struct { name: []const u8, run: Kernel };

/// The kernels the running CPU can execute, slowest first: this compilation's
/// own code, then each linked level it supports.
const UsableKernels = struct {
    items: [levels.levels.len + 2]KernelChoice = undefined,
    len: usize = 0,

    fn add(self: *UsableKernels, choice: KernelChoice) void {
        self.items[self.len] = choice;
        self.len += 1;
    }
};

fn usableKernels() UsableKernels {
    var usable: UsableKernels = .{};
    usable.add(.{ .name = "build", .run = &ownKernel });
    // A ReleaseSafe build links its own target again without safety checks.
    const has_base = comptime for (linked_kernels) |name| {
        if (std.mem.eql(u8, name, "base")) break true;
    } else false;
    if (has_base) usable.add(.{ .name = "base", .run = @extern(Kernel, .{ .name = kernel_symbol_prefix ++ "base" }) });
    if (builtin.cpu.arch != .x86_64) return usable;
    const cpu = cpuFeatures();
    inline for (levels.levels) |level| {
        const linked = comptime for (linked_kernels) |name| {
            if (std.mem.eql(u8, name, level.name)) break true;
        } else false;
        if (linked) {
            const supported = for (level.features) |feature| {
                if (!cpu.isEnabled(@backingInt(feature))) break false;
            } else true;
            if (supported) usable.add(.{
                .name = level.name,
                .run = @extern(Kernel, .{ .name = kernel_symbol_prefix ++ level.name }),
            });
        }
    }
    return usable;
}

var chosen_kernel: std.atomic.Value(?Kernel) = .init(null);

fn kernel() Kernel {
    if (chosen_kernel.load(.acquire)) |run| return run;
    // Two threads racing here choose the same kernel.
    const usable = usableKernels();
    const best = usable.items[usable.len - 1].run;
    chosen_kernel.store(best, .release);
    return best;
}

/// The kernel the batch encoder uses on this machine. `build` is the
/// compilation's own code, `base` is its target without safety checks, and
/// `v2` or `v3` names the x86-64 feature level. The kernel preserves the bytes.
pub fn kernelName() []const u8 {
    const usable = usableKernels();
    return usable.items[usable.len - 1].name;
}

/// The instruction-set features `bc7e/levels.zig` names, read from CPUID, with
/// the AVX family cleared unless the operating system saves its registers.
fn cpuFeatures() std.Target.Cpu.Feature.Set {
    const Feature = std.Target.x86.Feature;
    var set = std.Target.Cpu.Feature.Set.empty;
    const Leaf = struct { eax: u32, ebx: u32, ecx: u32, edx: u32 };
    const cpuid = struct {
        fn f(leaf: u32, sub: u32) Leaf {
            var eax: u32 = undefined;
            var ebx: u32 = undefined;
            var ecx: u32 = undefined;
            var edx: u32 = undefined;
            asm volatile ("cpuid"
                : [_] "={eax}" (eax),
                  [_] "={ebx}" (ebx),
                  [_] "={ecx}" (ecx),
                  [_] "={edx}" (edx),
                : [_] "{eax}" (leaf),
                  [_] "{ecx}" (sub),
            );
            return .{ .eax = eax, .ebx = ebx, .ecx = ecx, .edx = edx };
        }
    }.f;
    const add = struct {
        fn f(s: *std.Target.Cpu.Feature.Set, feature: Feature, present: bool) void {
            if (present) s.addFeature(@backingInt(feature));
        }
    }.f;
    const bit = struct {
        fn f(word: u32, n: u5) bool {
            return (word >> n) & 1 != 0;
        }
    }.f;

    const max_leaf = cpuid(0, 0).eax;
    if (max_leaf < 1) return set;
    const one = cpuid(1, 0);
    add(&set, .sse3, bit(one.ecx, 0));
    add(&set, .ssse3, bit(one.ecx, 9));
    add(&set, .cx16, bit(one.ecx, 13));
    add(&set, .sse4_1, bit(one.ecx, 19));
    add(&set, .sse4_2, bit(one.ecx, 20));
    add(&set, .movbe, bit(one.ecx, 22));
    add(&set, .popcnt, bit(one.ecx, 23));

    // XCR0 bits 1 and 2: the system saves the SSE and AVX register state.
    var saves_avx = false;
    if (bit(one.ecx, 26) and bit(one.ecx, 27) and bit(one.ecx, 28)) {
        const xcr0 = asm volatile ("xgetbv"
            : [_] "={eax}" (-> u32),
            : [_] "{ecx}" (@as(u32, 0)),
            : .{ .edx = true });
        saves_avx = xcr0 & 0b110 == 0b110;
    }
    add(&set, .xsave, bit(one.ecx, 26) and saves_avx);
    add(&set, .avx, saves_avx);
    add(&set, .fma, bit(one.ecx, 12) and saves_avx);
    add(&set, .f16c, bit(one.ecx, 29) and saves_avx);
    if (max_leaf >= 7) {
        const seven = cpuid(7, 0);
        add(&set, .bmi, bit(seven.ebx, 3));
        add(&set, .avx2, bit(seven.ebx, 5) and saves_avx);
        add(&set, .bmi2, bit(seven.ebx, 8));
    }
    if (cpuid(0x80000000, 0).eax >= 0x80000001) {
        const ext = cpuid(0x80000001, 0);
        add(&set, .sahf, bit(ext.ecx, 0));
        add(&set, .lzcnt, bit(ext.ecx, 5));
    }
    return set;
}

/// Compress `pixels` in blocks of 16 texels, one block per 16 output bytes.
/// Single-threaded; see `compressBlocksThreaded` for the parallel form.
pub fn compressBlocks(blocks: []u8, pixels: []const [4]u8, params: *const Params) !void {
    try validate(blocks, pixels);
    kernel()(blocks.ptr, pixels.ptr, blocks.len / 16, params);
}

/// Take chunks of blocks from the shared counter until none are left. Blocks
/// differ a great deal in cost — a flat one is a table lookup, a grainy one a
/// full search — so equal slices per worker left some workers idle while
/// others finished: 14% of the processor time at the slowest preset.
fn worker(ctx: *Work) void {
    const nblocks = ctx.blocks.len / 16;
    while (true) {
        const start = ctx.next.fetchAdd(ctx.chunk, .monotonic);
        if (start >= nblocks) return;
        const count = @min(ctx.chunk, nblocks - start);
        ctx.run(ctx.blocks[start * 16 ..].ptr, ctx.pixels[start * 16 ..].ptr, count, ctx.params);
    }
}

const Work = struct {
    blocks: []u8,
    pixels: []const [4]u8,
    params: *const Params,
    run: Kernel,
    chunk: usize,
    next: std.atomic.Value(usize) = .init(0),
};

/// The worker count a request resolves to: one per CPU when the request is
/// zero, then capped at four times the CPU count and at the block count. See
/// the same rule in `bc7enc.zig`: the multiple is the port's guard against a
/// mistyped thread count, and it cannot change the bytes.
fn workerCount(requested: usize, nblocks: usize, cpu_count: usize) usize {
    const base = if (requested == 0) cpu_count else requested;
    const ceiling = @max(cpu_count, 1) * 4;
    return @max(@min(base, @min(ceiling, nblocks)), 1);
}

/// The threaded form of `compressBlocks`. `thread_count` of 0 means one
/// worker per CPU; more workers than blocks is clamped. Blocks are pure, so
/// the bytes are identical to the single-threaded result.
pub fn compressBlocksThreaded(
    allocator: std.mem.Allocator,
    blocks: []u8,
    pixels: []const [4]u8,
    params: *const Params,
    thread_count: usize,
) !void {
    try validate(blocks, pixels);

    const nblocks = blocks.len / 16;
    if (nblocks == 0) return;

    const cpu_count = std.Thread.getCpuCount() catch 1;
    const nthreads = workerCount(thread_count, nblocks, cpu_count);
    if (nthreads <= 1) {
        try compressBlocks(blocks, pixels, params);
        return;
    }

    // Small enough that no worker is left holding the last hard chunk, large
    // enough that the counter is not contended.
    var ctx = Work{
        .blocks = blocks,
        .pixels = pixels,
        .params = params,
        .run = kernel(),
        .chunk = std.math.clamp(nblocks / (nthreads * 32), 16, 1024),
    };
    const threads = try allocator.alloc(std.Thread, nthreads - 1);
    defer allocator.free(threads);

    var spawned: usize = 0;
    errdefer {
        // Leave the started workers nothing more to take, then wait for them.
        ctx.next.store(nblocks, .monotonic);
        for (threads[0..spawned]) |t| t.join();
    }

    var t: usize = 0;
    while (t + 1 < nthreads) : (t += 1) {
        threads[t] = try std.Thread.spawn(.{}, worker, .{&ctx});
        spawned += 1;
    }

    // The caller's thread works too.
    worker(&ctx);

    for (threads[0..spawned]) |th| th.join();
}

fn presetParams(preset: u8, metric: Metric) Params {
    return switch (preset) {
        0 => Params.ultrafast(metric),
        1 => Params.veryfast(metric),
        2 => Params.fast(metric),
        3 => Params.basic(metric),
        4 => Params.slow(metric),
        5 => Params.veryslow(metric),
        else => Params.slowest(metric),
    };
}

/// The non-preset parameter sets `configParams` knows, for help text.
pub const config_names = [_][]const u8{
    "rotation-masks",  "index-mask1", "alpha-no-mode4",  "alpha-mul2",
    "maxpart8",        "uber1mask3",  "pbit-search-off", "refine-2",
    "opaque-no-mode1",
};

/// The slowest preset at the linear metric with one non-preset field changed,
/// named as `tools/bc7e-params-probe.cpp` names it. `null` for an unknown name.
pub fn configParams(name: []const u8) ?Params {
    var p = Params.slowest(.linear);
    if (std.mem.eql(u8, name, "rotation-masks")) {
        p.mode4_rotation_mask = 3;
        p.mode5_rotation_mask = 3;
    } else if (std.mem.eql(u8, name, "index-mask1")) {
        p.mode4_index_mask = 1;
    } else if (std.mem.eql(u8, name, "alpha-no-mode4")) {
        p.alpha_settings.use_mode4 = false;
    } else if (std.mem.eql(u8, name, "alpha-mul2")) {
        p.alpha_settings.mode67_error_weight_mul = .{ 2, 2, 2, 2 };
    } else if (std.mem.eql(u8, name, "maxpart8")) {
        p.max_partitions_mode[1] = 8;
        p.max_partitions_mode[2] = 8;
        p.max_partitions_mode[3] = 8;
        p.max_partitions_mode[7] = 8;
    } else if (std.mem.eql(u8, name, "uber1mask3")) {
        p.uber1_mask = 3;
    } else if (std.mem.eql(u8, name, "pbit-search-off")) {
        p.pbit_search = false;
    } else if (std.mem.eql(u8, name, "refine-2")) {
        p.refinement_passes = 2;
    } else if (std.mem.eql(u8, name, "opaque-no-mode1")) {
        p.opaque_settings.use_mode[1] = false;
    } else return null;
    return p;
}

test "the non-preset parameters match the reference encoder" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    const source = std.mem.bytesAsSlice([4]u8, raw);
    const block_count = raw.len / 64;

    // Gather each block's 16 texels: a block is 4x4 in a 128-pixel-wide image,
    // not 16 consecutive pixels of one row.
    var pixels: [block_count * 16][4]u8 = undefined;
    for (0..block_count) |b| {
        const bx = b % 32;
        const by = b / 32;
        for (0..16) |i| {
            const x = bx * 4 + (i & 3);
            const y = by * 4 + (i >> 2);
            pixels[b * 16 + i] = source[y * 128 + x];
        }
    }

    // The fields the reference honours at the slowest preset on this content;
    // tools/make-bc7e-param-fixtures.sh writes these from the ISPC object.
    const cases = [_]struct { name: []const u8, expected: []const u8 }{
        .{ .name = "rotation-masks", .expected = @embedFile("bc7e/fixtures/param_rotation-masks.bc7") },
        .{ .name = "index-mask1", .expected = @embedFile("bc7e/fixtures/param_index-mask1.bc7") },
        .{ .name = "alpha-no-mode4", .expected = @embedFile("bc7e/fixtures/param_alpha-no-mode4.bc7") },
        .{ .name = "alpha-mul2", .expected = @embedFile("bc7e/fixtures/param_alpha-mul2.bc7") },
    };

    var blocks: [block_count * 16]u8 = undefined;
    for (cases) |case| {
        try std.testing.expectEqual(block_count * 16, case.expected.len);
        const params = configParams(case.name).?;
        try compressBlocks(&blocks, &pixels, &params);
        try std.testing.expectEqualSlices(u8, case.expected, &blocks);
    }

    // The fields the reference ignores at this preset must not change the port
    // either: upstream wins, so "inert upstream" is inert here.
    const preset = @embedFile("bc7e/fixtures/mixed_128x64_p6_linear.bc7");
    const inert = [_][]const u8{ "maxpart8", "uber1mask3", "pbit-search-off", "refine-2", "opaque-no-mode1" };
    for (inert) |name| {
        const params = configParams(name).?;
        try compressBlocks(&blocks, &pixels, &params);
        try std.testing.expectEqualSlices(u8, preset, &blocks);
    }
}

test "every preset and metric matches the reference encoder byte for byte" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    const w = 128;
    const h = 64;
    const blocks_x = w / 4;
    const blocks_y = h / 4;

    var pixels: [w * h][4]u8 = undefined;
    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            for (0..4) |y| {
                for (0..4) |x| {
                    const dst = (by * blocks_x + bx) * 16 + y * 4 + x;
                    const src = (by * 4 + y) * w + bx * 4 + x;
                    pixels[dst] = .{ raw[src * 4], raw[src * 4 + 1], raw[src * 4 + 2], raw[src * 4 + 3] };
                }
            }
        }
    }

    const cases = [_]struct { preset: u8, metric: Metric, expected: []const u8 }{
        .{ .preset = 0, .metric = .linear, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p0_linear.bc7") },
        .{ .preset = 0, .metric = .perceptual, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p0_perceptual.bc7") },
        .{ .preset = 1, .metric = .linear, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p1_linear.bc7") },
        .{ .preset = 1, .metric = .perceptual, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p1_perceptual.bc7") },
        .{ .preset = 2, .metric = .linear, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p2_linear.bc7") },
        .{ .preset = 2, .metric = .perceptual, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p2_perceptual.bc7") },
        .{ .preset = 3, .metric = .linear, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p3_linear.bc7") },
        .{ .preset = 3, .metric = .perceptual, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p3_perceptual.bc7") },
        .{ .preset = 4, .metric = .linear, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p4_linear.bc7") },
        .{ .preset = 4, .metric = .perceptual, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p4_perceptual.bc7") },
        .{ .preset = 5, .metric = .linear, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p5_linear.bc7") },
        .{ .preset = 5, .metric = .perceptual, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p5_perceptual.bc7") },
        .{ .preset = 6, .metric = .linear, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p6_linear.bc7") },
        .{ .preset = 6, .metric = .perceptual, .expected = @embedFile("bc7e/fixtures/mixed_128x64_p6_perceptual.bc7") },
    };

    var blocks: [blocks_x * blocks_y * 16]u8 = undefined;
    for (cases) |case| {
        const params = presetParams(case.preset, case.metric);
        try compressBlocks(&blocks, &pixels, &params);
        try std.testing.expectEqualSlices(u8, case.expected, &blocks);
    }
}

test "a solid block matches the reference bytes" {
    const texel = [4]u8{ 17, 34, 51, 255 };
    const pixels: [16][4]u8 = @splat(texel);
    const params = Params.slowest(.linear);
    const block = compressBlock(&pixels, &params);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x20, 0x00, 0x0d, 0x80, 0x06, 0x68, 0xfe, 0xff, 0xaf, 0xaa, 0xaa, 0xaa, 0x00, 0x00, 0x00, 0x00 }, &block);
}

/// The default search result is mode 0 with every other byte clear. Its first
/// byte is nonzero, and it decodes to black, so a mode-bit check accepts it.
fn expectBc7NotVacant(block: *const [16]u8) !void {
    const vacant = [_]u8{ 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    try std.testing.expect(!std.mem.eql(u8, block, &vacant));
    var pixels: [16][4]u8 = undefined;
    try @import("decode.zig").decodeBlock(block, &pixels);
    var coloured = false;
    for (pixels) |px| {
        if (px[0] != 0 or px[1] != 0 or px[2] != 0) coloured = true;
    }
    try std.testing.expect(coloured);
}

test "a near-flat mode 6 block does not trap on a zero endpoint gap" {
    // One texel off an otherwise constant block is not the solid-colour
    // packer, so mode 6's selector projection runs. Matched endpoints make
    // that projection divide by zero.
    var pixels: [16][4]u8 = @splat(.{ 0, 0, 0, 255 });
    pixels[7][0] = 1;
    const params = Params.ultrafast(.linear);
    const block = compressBlock(&pixels, &params);
    // Mode 6 only: the lowest set bit is bit 6. A successful decode of any
    // other mode-6 block also passes that check, including one that dropped
    // the odd texel or painted the other fifteen with its red endpoint.
    try std.testing.expectEqual(@as(u8, 0x40), block[0] & 0x7F);
    var decoded: [16][4]u8 = undefined;
    try @import("decode.zig").decodeBlock(&block, &decoded);
    // Shared p-bits cannot hold red 0 and alpha 255 on the same endpoint, so
    // alpha lands on 254. Texel 7 is the only one whose red is 1.
    for (decoded, 0..) |px, i| {
        const want: [4]u8 = if (i == 7) .{ 1, 0, 0, 254 } else .{ 0, 0, 0, 254 };
        try std.testing.expectEqual(want, px);
    }
}

test "large weights do not overflow the error accumulators" {
    var pixels: [16][4]u8 = undefined;
    for (0..16) |i| {
        const v: u8 = @intCast((i * 29 + 7) & 0xFF);
        pixels[i] = .{ v, @intCast(255 - v), 96, 255 };
    }
    var params = Params.fast(.linear);
    params.weights = .{ std.math.maxInt(u32), std.math.maxInt(u32), std.math.maxInt(u32), std.math.maxInt(u32) };
    const block = compressBlock(&pixels, &params);
    try expectBc7NotVacant(&block);

    // The uber window's cast must not trap, nor its scan run away.
    var uber_params = Params.fast(.linear);
    uber_params.uber_level = std.math.maxInt(u32);
    const uber_block = compressBlock(&pixels, &uber_params);
    try expectBc7NotVacant(&uber_block);

    // The alpha path multiplies its weight vector by a public u32 vector, and
    // the partition-list request is a signed count. A u32-sized value in each
    // must neither trap nor wrap into a negative count.
    var alpha_params = Params.fast(.linear);
    alpha_params.weights = .{ std.math.maxInt(u32), std.math.maxInt(u32), std.math.maxInt(u32), std.math.maxInt(u32) };
    alpha_params.alpha_settings.mode67_error_weight_mul = .{ 2, 2, 2, 2 };
    alpha_params.alpha_settings.max_mode7_partitions_to_try = std.math.maxInt(u32);
    alpha_params.opaque_settings.max_mode13_partitions_to_try = std.math.maxInt(u32);
    alpha_params.opaque_settings.max_mode0_partitions_to_try = std.math.maxInt(u32);
    alpha_params.opaque_settings.max_mode2_partitions_to_try = std.math.maxInt(u32);
    var alpha_pixels = pixels;
    alpha_pixels[3][3] = 128;
    const alpha_block = compressBlock(&alpha_pixels, &alpha_params);
    try expectBc7NotVacant(&alpha_block);
    const alpha_opaque_block = compressBlock(&pixels, &alpha_params);
    try expectBc7NotVacant(&alpha_opaque_block);
}

test "the threaded encoder matches the single-threaded one" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    var pixels: [32 * 16][4]u8 = undefined;
    @memcpy(std.mem.sliceAsBytes(&pixels), raw[0 .. 32 * 16 * 4]);

    const params = Params.slow(.linear);
    var one: [32 * 16]u8 = undefined;
    var many: [32 * 16]u8 = undefined;
    try compressBlocks(&one, &pixels, &params);
    try compressBlocksThreaded(std.testing.allocator, &many, &pixels, &params, 4);
    try std.testing.expectEqualSlices(u8, &one, &many);

    // A mistyped thread count must not decide how many threads are spawned.
    var wild: [32 * 16]u8 = undefined;
    try compressBlocksThreaded(std.testing.allocator, &wild, &pixels, &params, 1_000_000);
    try std.testing.expectEqualSlices(u8, &one, &wild);
}

test "banded blocks match one thread on odd counts and fewer blocks than bands" {
    // The destination starts as noise, so a chunk that was never stored stays
    // visible. Counts that are not a multiple of the chunk, and counts below
    // the requested band count, both have to come back byte for byte. A
    // failing allocator must be refused whenever more than one band is
    // required: that is the spawn, and a one-thread fallback would encode
    // instead and compare the single-threaded path with itself.
    const params = Params.ultrafast(.linear);
    const cpu = std.Thread.getCpuCount() catch 1;
    const counts = [_]usize{ 1, 3, 7, 17, 31 };

    var pixels: [31 * 16][4]u8 = undefined;
    for (&pixels, 0..) |*texel, i| {
        const v: u8 = @truncate(i *% 17 +% 3);
        texel.* = .{ v, v ^ 0x5a, @truncate(i), 255 };
    }

    for (counts) |nblocks| {
        const pix = pixels[0 .. nblocks * 16];
        var one: [31 * 16]u8 = @splat(0xA5);
        var many: [31 * 16]u8 = @splat(0xA5);
        const one_blocks = one[0 .. nblocks * 16];
        const many_blocks = many[0 .. nblocks * 16];

        try compressBlocks(one_blocks, pix, &params);
        try std.testing.expect(!std.mem.allEqual(u8, one_blocks, 0xA5));

        if (workerCount(8, nblocks, cpu) > 1) {
            try std.testing.expectError(error.OutOfMemory, compressBlocksThreaded(std.mem.Allocator.failing, many_blocks, pix, &params, 8));
            try std.testing.expect(std.mem.allEqual(u8, many_blocks, 0xA5));
        }

        try compressBlocksThreaded(std.testing.allocator, many_blocks, pix, &params, 8);
        try std.testing.expectEqualSlices(u8, one_blocks, many_blocks);
    }
}

/// Counts blocks a worker band claims. The scheduler's proof: each block of a
/// batch is handed out once, including a short last band and a batch smaller
/// than the worker count.
var probe_base: [*]u8 = undefined;
var probe_hits: [40]std.atomic.Value(u32) = undefined;
var probe_bands: std.atomic.Value(u32) = .init(0);

fn probeKernel(blocks: [*]u8, pixels: [*]const [4]u8, count: usize, params: *const Params) callconv(.c) void {
    _ = pixels;
    _ = params;
    _ = probe_bands.fetchAdd(1, .monotonic);
    const start = (@intFromPtr(blocks) - @intFromPtr(probe_base)) / 16;
    var i: usize = 0;
    while (i < count) : (i += 1) _ = probe_hits[start + i].fetchAdd(1, .monotonic);
}

fn joinWorkers(ctx: *Work, nthreads: usize) !void {
    if (nthreads <= 1) {
        worker(ctx);
        return;
    }
    const threads = try std.testing.allocator.alloc(std.Thread, nthreads - 1);
    defer std.testing.allocator.free(threads);
    var spawned: usize = 0;
    errdefer for (threads[0..spawned]) |t| t.join();
    var t: usize = 0;
    while (t + 1 < nthreads) : (t += 1) {
        threads[t] = try std.Thread.spawn(.{}, worker, .{ctx});
        spawned += 1;
    }
    worker(ctx);
    for (threads[0..spawned]) |th| th.join();
}

fn proveEveryBlockOnce(nblocks: usize, nthreads: usize, chunk: usize) !void {
    var blocks: [40 * 16]u8 = undefined;
    var pixels: [40 * 16][4]u8 = undefined;
    @memset(&blocks, 0xA5);
    for (&probe_hits) |*hit| hit.* = .init(0);
    probe_bands.store(0, .monotonic);
    probe_base = &blocks;
    const params = Params.ultrafast(.linear);
    var ctx = Work{
        .blocks = blocks[0 .. nblocks * 16],
        .pixels = pixels[0 .. nblocks * 16],
        .params = &params,
        .run = probeKernel,
        .chunk = chunk,
    };
    try joinWorkers(&ctx, nthreads);
    const bands = (nblocks + chunk - 1) / chunk;
    try std.testing.expectEqual(bands, probe_bands.load(.monotonic));
    for (probe_hits[0..nblocks]) |hit| try std.testing.expectEqual(@as(u32, 1), hit.load(.monotonic));
}

test "every block is claimed once, including a short last band" {
    // The production chunk is at least 16, so a multiple of 16 never exercises
    // the tail. 17 and 31 leave a tail; 5 with a chunk of 1 is one block per
    // claim; 3 blocks and 8 workers is fewer blocks than workers.
    try proveEveryBlockOnce(17, 4, 16);
    try proveEveryBlockOnce(31, 4, 16);
    try proveEveryBlockOnce(5, 3, 1);
    try proveEveryBlockOnce(8, 3, 3);
    try proveEveryBlockOnce(3, 8, 16);
    try proveEveryBlockOnce(1, 4, 16);

    const cpu = std.Thread.getCpuCount() catch 1;
    const nthreads = workerCount(4, 17, cpu);
    try std.testing.expect(nthreads > 1);
    const chunk = std.math.clamp(17 / (nthreads * 32), 16, 1024);
    try std.testing.expect(chunk < 17);
    try proveEveryBlockOnce(17, nthreads, chunk);
}

test "a short last band matches one thread when the destination starts as noise" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    const params = Params.ultrafast(.linear);
    const cpu = std.Thread.getCpuCount() catch 1;

    const cases = [_]struct { nblocks: usize, threads: usize }{
        .{ .nblocks = 17, .threads = 4 },
        .{ .nblocks = 31, .threads = 4 },
        .{ .nblocks = 3, .threads = 8 },
        .{ .nblocks = 1, .threads = 4 },
    };
    for (cases) |case| {
        var pixels: [31 * 16][4]u8 = undefined;
        @memcpy(std.mem.sliceAsBytes(pixels[0 .. case.nblocks * 16]), raw[0 .. case.nblocks * 16 * 4]);
        var one: [31 * 16]u8 = @splat(0xA5);
        var many: [31 * 16]u8 = @splat(0xA5);
        try compressBlocks(one[0 .. case.nblocks * 16], pixels[0 .. case.nblocks * 16], &params);
        try std.testing.expect(!std.mem.allEqual(u8, one[0 .. case.nblocks * 16], 0xA5));
        // More than one worker whenever the block count allows it, so this
        // does not compare the one-thread path with itself.
        try std.testing.expectEqual(workerCount(case.threads, case.nblocks, cpu) > 1, case.nblocks > 1);
        try compressBlocksThreaded(std.testing.allocator, many[0 .. case.nblocks * 16], pixels[0 .. case.nblocks * 16], &params, case.threads);
        try std.testing.expectEqualSlices(u8, one[0 .. case.nblocks * 16], many[0 .. case.nblocks * 16]);
    }
}

test "the worker count caps at four times the CPU count and at the block count" {
    try std.testing.expectEqual(@as(usize, 4), workerCount(0, 100, 4));
    try std.testing.expectEqual(@as(usize, 3), workerCount(3, 100, 8));
    try std.testing.expectEqual(@as(usize, 32), workerCount(1_000_000, 1_000_000, 8));
    try std.testing.expectEqual(@as(usize, 10), workerCount(1_000_000, 10, 8));
    try std.testing.expectEqual(@as(usize, 1), workerCount(0, 1, 64));
    // A CPU count that comes back zero is floored to one worker.
    try std.testing.expectEqual(@as(usize, 1), workerCount(0, 100, 0));
    try std.testing.expectEqual(@as(usize, 2), workerCount(2, 100, 0));
}

test "a parameter set that enables a mode but none of its sub-options still encodes" {
    // Every gating field can switch a mode off without clearing its `use_mode`
    // bit: a partition count of zero for modes 0/1/2/3/7, a rotation mask of
    // zero or an index mask of zero for mode 4, a rotation mask of zero for
    // mode 5. Upstream leaves the block uninitialised in some of those; the
    // port must not trap and must still write a block with a mode bit set.
    const opaque_pixels: [16][4]u8 = @splat(.{ 200, 40, 90, 255 });
    var alpha_pixels: [16][4]u8 = undefined;
    for (&alpha_pixels, 0..) |*p, i| p.* = .{ @intCast(i * 16), 90, @intCast(255 - i * 15), @intCast(i * 17) };

    var cases: [10]Params = undefined;
    var count: usize = 0;

    // Mode 1 and 3 on, their partition counts zero.
    cases[count] = Params.slowest(.linear);
    cases[count].opaque_settings.use_mode = @splat(false);
    cases[count].opaque_settings.use_mode[1] = true;
    cases[count].opaque_settings.use_mode[3] = true;
    cases[count].opaque_settings.max_mode13_partitions_to_try = 0;
    count += 1;

    // Mode 0 and 2 on, their partition counts zero.
    cases[count] = Params.slowest(.linear);
    cases[count].opaque_settings.use_mode = @splat(false);
    cases[count].opaque_settings.use_mode[0] = true;
    cases[count].opaque_settings.use_mode[2] = true;
    cases[count].opaque_settings.max_mode0_partitions_to_try = 0;
    cases[count].opaque_settings.max_mode2_partitions_to_try = 0;
    count += 1;

    // Mode 4 on, every rotation and index mask clear.
    cases[count] = Params.slowest(.linear);
    cases[count].alpha_settings.use_mode4 = true;
    cases[count].alpha_settings.use_mode5 = false;
    cases[count].alpha_settings.use_mode6 = false;
    cases[count].alpha_settings.use_mode7 = false;
    cases[count].mode4_rotation_mask = 0;
    cases[count].mode4_index_mask = 0;
    count += 1;

    // Mode 5 on, its rotation mask clear.
    cases[count] = Params.slowest(.linear);
    cases[count].alpha_settings.use_mode4 = false;
    cases[count].alpha_settings.use_mode5 = true;
    cases[count].alpha_settings.use_mode6 = false;
    cases[count].alpha_settings.use_mode7 = false;
    cases[count].mode5_rotation_mask = 0;
    count += 1;

    // Mode 7 on, its partition count zero.
    cases[count] = Params.slowest(.linear);
    cases[count].alpha_settings.use_mode4 = false;
    cases[count].alpha_settings.use_mode5 = false;
    cases[count].alpha_settings.use_mode6 = false;
    cases[count].alpha_settings.use_mode7 = true;
    cases[count].alpha_settings.max_mode7_partitions_to_try = 0;
    count += 1;

    // No refinement passes, the lowest uber level, and no p-bit search.
    cases[count] = Params.slowest(.linear);
    cases[count].refinement_passes = 0;
    cases[count].uber_level = 0;
    cases[count].pbit_search = false;
    count += 1;

    // No refinement at the highest uber level, with the p-bit search on.
    cases[count] = Params.slowest(.linear);
    cases[count].refinement_passes = 0;
    cases[count].uber_level = 4;
    cases[count].pbit_search = true;
    count += 1;

    // A partition count far past any mode's partition count.
    cases[count] = Params.slowest(.linear);
    cases[count].opaque_settings.max_mode13_partitions_to_try = 1 << 20;
    cases[count].alpha_settings.max_mode7_partitions_to_try = 1 << 20;
    count += 1;

    // Everything the struct can switch off at once, apart from mode 6.
    cases[count] = Params.slowest(.linear);
    cases[count].opaque_settings.use_mode = @splat(false);
    cases[count].alpha_settings.use_mode4 = false;
    cases[count].alpha_settings.use_mode5 = false;
    cases[count].alpha_settings.use_mode7 = false;
    count += 1;

    // One partition, which is the boundary below the defaults.
    cases[count] = Params.slowest(.linear);
    cases[count].opaque_settings.max_mode13_partitions_to_try = 1;
    cases[count].alpha_settings.max_mode7_partitions_to_try = 1;
    count += 1;

    for (cases[0..count]) |params| {
        for ([_][16][4]u8{ opaque_pixels, alpha_pixels }) |pixels| {
            const block = compressBlock(&pixels, &params);
            // A mode bit alone is the vacant mode-0 block, which decodes to black.
            try expectBc7NotVacant(&block);
        }
    }
}

test "length mismatches are rejected" {
    const params = Params.init(.linear);
    const texels: [16][4]u8 = @splat(.{ 0, 0, 0, 255 });
    var block: [16]u8 = undefined;
    var short: [1]u8 = undefined;
    try std.testing.expectError(error.LengthMismatch, compressBlocks(&block, texels[0..8], &params));
    try std.testing.expectError(error.LengthMismatch, compressBlocks(&short, &texels, &params));
}

test "the mode 7 endpoint table keeps upstream's running minimum" {
    // Upstream declares `best` once per component and writes it once per p-bit
    // pair without resetting it, so a later pair's entry can carry an earlier
    // pair's endpoints and error. The port reproduces that: some cell's stored
    // lo/hi must be worse for its own p-bits than the error it records, which
    // cannot happen if each pair is searched independently.
    init();
    var stale: usize = 0;
    for (0..256) |c| {
        for (0..2) |hp| {
            for (0..2) |lp| {
                const entry = g_mode_7_optimal_endpoints[c][hp][lp];
                var low: u32 = ((@as(u32, @intCast(entry.lo)) << 1) | @as(u32, @intCast(lp))) << 2;
                low |= (low >> 6);
                var high: u32 = ((@as(u32, @intCast(entry.hi)) << 1) | @as(u32, @intCast(hp))) << 2;
                high |= (high >> 6);
                const k: i32 = @intCast((low * (64 - tables.weights2[MODE7_OPTIMAL_INDEX]) + high * tables.weights2[MODE7_OPTIMAL_INDEX] + 32) >> 6);
                const err: u32 = @intCast((k - @as(i32, @intCast(c))) * (k - @as(i32, @intCast(c))));
                if (err > entry.err) stale += 1;
            }
        }
    }
    try std.testing.expect(stale > 0);

    // The stored errors are non-increasing across the pair order, which is what
    // a running minimum produces.
    for (0..256) |c| {
        const pairs = [4]EndpointErr{
            g_mode_7_optimal_endpoints[c][0][0],
            g_mode_7_optimal_endpoints[c][0][1],
            g_mode_7_optimal_endpoints[c][1][0],
            g_mode_7_optimal_endpoints[c][1][1],
        };
        for (1..4) |i| try std.testing.expect(pairs[i].err <= pairs[i - 1].err);
    }
}

test "linear selector scores match the scalar distance in every texel lane" {
    const low = ColorQuad.set(11, 27, 43, 59);
    const high = ColorQuad.set(75, 91, 107, 123);
    var candidates: [tables.weights2.len]ColorQuad = undefined;
    for (&candidates, tables.weights2) |*color, weight| {
        const w: i32 = @intCast(weight);
        for (&color.c, low.c, high.c) |*component, lo, hi| {
            component.* = (lo * (64 - w) + hi * w + 32) >> 6;
        }
    }

    var prng = std.Random.DefaultPrng.init(0x53454c);
    const random = prng.random();
    inline for (.{ .{ 8, 5 }, .{ 16, 13 }, .{ 16, 16 } }) |shape| {
        const count: u32 = shape[1];
        for ([_]bool{ false, true }) |has_alpha| {
            for ([_][4]u32{ .{ 1, 1, 1, 1 }, .{ 3, 5, 7, 1 } }) |weights| {
                const params: CompressorParams = .{
                    .num_selector_weights = candidates.len,
                    .selector_weights = &tables.weights2,
                    .weights = weights,
                    .has_alpha = has_alpha,
                };
                for (0..count) |lane| {
                    // Other live lanes alternate between exact endpoints, so
                    // the reduction exposes this lane's float score unchanged.
                    var pixels: [16]ColorQuad = undefined;
                    var expected: [16]i32 = undefined;
                    for (pixels[0..count], expected[0..count], 0..) |*pixel, *selector, i| {
                        pixel.* = if (i % 2 == 0) low else high;
                        selector.* = if (i % 2 == 0) 0 else candidates.len - 1;
                    }
                    pixels[lane] = switch (lane % 5) {
                        0 => ColorQuad.set(0, 0, 0, 0),
                        1 => ColorQuad.set(255, 255, 255, 255),
                        2 => ColorQuad.set(43, 59, 75, 91), // Midpoint tie.
                        3 => low,
                        else => ColorQuad.set(random.int(u8), random.int(u8), random.int(u8), random.int(u8)),
                    };

                    var best: u64 = std.math.maxInt(u64);
                    for (&candidates, 0..) |*color, index| {
                        const texel = pixels[lane..][0..1];
                        const distance = if (has_alpha)
                            sumColorDistanceRgba(color, texel, false, weights)
                        else
                            sumColorDistanceRgb(color, texel, false, weights);
                        if (distance <= best) {
                            best = distance;
                            expected[lane] = @intCast(index);
                        }
                    }

                    const cell: CellTexels = .{
                        .px = texelLanes(pixels[0..count], count),
                        .sum_is_exact = sumIsExact(weights, if (has_alpha) 4 else 3),
                    };
                    var selectors: [16]i32 = undefined;
                    const score = evaluateLanes(8, shape[0], &low, &high, &params, count, &cell, &selectors);
                    // These weights keep the score integral and exactly
                    // representable in f32, so the scalar cast loses no bits.
                    try std.testing.expectEqual(@as(u32, @bitCast(toF(best))), @as(u32, @bitCast(score)));
                    try std.testing.expectEqualSlices(i32, expected[0..count], selectors[0..count]);
                }
            }
        }
    }
}

test "cell luma and chroma lanes match scalar bits before scoring" {
    var prng = std.Random.DefaultPrng.init(0x7bc7e2126);
    const random = prng.random();
    const edges = [_]ColorQuad{
        ColorQuad.set(0, 0, 0, 0),
        ColorQuad.set(255, 255, 255, 255),
        ColorQuad.set(255, 0, 0, 0),
        ColorQuad.set(0, 255, 0, 255),
        ColorQuad.set(0, 0, 255, 0),
    };

    for (0..64) |trial| {
        const count: u32 = @intCast(1 + trial % 16);
        var pixels: [16]ColorQuad = undefined;
        for (pixels[0..count], 0..) |*pixel, i| {
            if (trial < 16) {
                pixel.* = edges[i % edges.len];
            } else {
                for (&pixel.c) |*component| component.* = random.int(u8);
            }
        }

        var cell: CellTexels = .{ .px = texelLanes(pixels[0..count], count), .sum_is_exact = false };
        if (count <= 8) fillCellChroma(8, &cell) else fillCellChroma(16, &cell);
        const y_lanes: [16]f32 = cell.y;
        const cr_lanes: [16]f32 = cell.cr;
        const cb_lanes: [16]f32 = cell.cb;
        for (0..16) |i| {
            const pixel = if (i < count) pixels[i] else ColorQuad.set(0, 0, 0, 0);
            // Use the scalar transform in sumColorDistanceRgb before it squares
            // or truncates the differences.
            const r = toF(pixel.c[0]);
            const g = toF(pixel.c[1]);
            const b = toF(pixel.c[2]);
            const y = r * @as(f32, 0.2126) + g * @as(f32, 0.7152) + b * @as(f32, 0.0722);
            const expected: [3]f32 = .{ y, r - y, b - y };
            const actual: [3]f32 = .{ y_lanes[i], cr_lanes[i], cb_lanes[i] };
            try std.testing.expectEqual(@as([3]u32, @bitCast(expected)), @as([3]u32, @bitCast(actual)));
        }
    }
}

test "least-squares endpoint lanes match the scalar fit bit for bit" {
    var prng = std.Random.DefaultPrng.init(0x7bc7e);
    const random = prng.random();
    for ([_][]const f32{ &tables.weights2x, &tables.weights3x, &tables.weights4x }) |weights| {
        for (0..64) |trial| {
            const count: u32 = @intCast(1 + trial % 16);
            var colors: [16]ColorQuad = undefined;
            var selectors: [16]i32 = undefined;
            for (colors[0..count], selectors[0..count]) |*color, *selector| {
                for (&color.c) |*component| component.* = random.int(u8);
                // A cell using only selector 0 has a singular fit.
                selector.* = if (trial < 16) 0 else @intCast(@as(usize, random.int(u8)) % (weights.len / 4));
            }
            colors[0] = ColorQuad.set(0, 255, 0, 255);

            var expected_low: [4]f32 = undefined;
            var expected_high: [4]f32 = undefined;
            for (0..4) |channel| {
                // The scalar alpha fit works on any channel placed in alpha.
                var scalar_colors: [16]ColorQuad = undefined;
                for (colors[0..count], scalar_colors[0..count]) |color, *scalar| {
                    scalar.* = color;
                    scalar.c[3] = color.c[channel];
                }
                computeLeastSquaresEndpointsA(count, selectors[0..count], weights, &expected_low[channel], &expected_high[channel], scalar_colors[0..count]);
            }

            inline for (3..5) |channels| {
                var low = Vec4.scalar(-1.0);
                var high = Vec4.scalar(-2.0);
                computeLeastSquaresEndpoints(channels, count, selectors[0..count], weights, &low, &high, colors[0..count]);
                for (0..channels) |channel| {
                    try std.testing.expectEqual(@as(u32, @bitCast(expected_low[channel])), @as(u32, @bitCast(low.c[channel])));
                    try std.testing.expectEqual(@as(u32, @bitCast(expected_high[channel])), @as(u32, @bitCast(high.c[channel])));
                }
                if (channels == 3) {
                    try std.testing.expectEqual(@as(u32, @bitCast(@as(f32, -1.0))), @as(u32, @bitCast(low.c[3])));
                    try std.testing.expectEqual(@as(u32, @bitCast(@as(f32, -2.0))), @as(u32, @bitCast(high.c[3])));
                }
            }
        }
    }
}

test "the alpha error term wraps in 32 bits as upstream's does" {
    try std.testing.expectEqual(@as(u64, 4), alphaErrorTerm(2, 1));
    try std.testing.expectEqual(@as(u64, 65025 * 4), alphaErrorTerm(255, 4));
    // 4 * 0x80000000 is 2^33, which wraps to 0 in uint32_t.
    try std.testing.expectEqual(@as(u64, 0), alphaErrorTerm(2, 0x80000000));
    // 65025 * 70000 = 4_551_750_000, which leaves 2^32 by 256_782_704.
    try std.testing.expectEqual(@as(u64, 65025 * 70000 - (1 << 32)), alphaErrorTerm(255, 70000));
}

test "least-squares endpoint lanes match the scalar fit at extreme selectors" {
    var prng = std.Random.DefaultPrng.init(0x42534337);
    const random = prng.random();
    for ([_][]const f32{ &tables.weights2x, &tables.weights3x, &tables.weights4x }) |weights| {
        const selector_count: u32 = @intCast(weights.len / 4);
        for (0..34) |sample| {
            const count: u32 = switch (sample) {
                0 => 1, // A singular fit with a single selector.
                1 => 2, // A short cell with both extreme selectors and colors.
                else => 1 + random.uintLessThan(u32, 16),
            };
            var colors: [16]ColorQuad = undefined;
            var selectors: [16]i32 = undefined;
            for (colors[0..count], selectors[0..count], 0..) |*color, *selector, i| {
                if (sample < 2) {
                    color.* = if (i == 0) ColorQuad.set(0, 255, 0, 255) else ColorQuad.set(255, 0, 255, 0);
                    selector.* = if (i == 0) 0 else @intCast(selector_count - 1);
                } else {
                    for (&color.c) |*channel| channel.* = random.int(u8);
                    selector.* = @intCast(random.uintLessThan(u32, selector_count));
                }
            }

            inline for (.{ 3, 4 }) |channels| {
                var lo = Vec4.scalar(-1);
                var hi = Vec4.scalar(-1);
                computeLeastSquaresEndpoints(channels, count, selectors[0..count], weights, &lo, &hi, colors[0..count]);

                // The scalar fit reads alpha. Feed it one channel at a time
                // and compare before quantization, including the sign of zero.
                var scalar_colors: [16]ColorQuad = undefined;
                for (0..channels) |c| {
                    for (scalar_colors[0..count], colors[0..count]) |*scalar, color| {
                        scalar.* = ColorQuad.set(0, 0, 0, color.c[c]);
                    }
                    var scalar_lo: f32 = undefined;
                    var scalar_hi: f32 = undefined;
                    computeLeastSquaresEndpointsA(count, selectors[0..count], weights, &scalar_lo, &scalar_hi, scalar_colors[0..count]);
                    try std.testing.expectEqual(@as(u32, @bitCast(scalar_lo)), @as(u32, @bitCast(lo.c[c])));
                    try std.testing.expectEqual(@as(u32, @bitCast(scalar_hi)), @as(u32, @bitCast(hi.c[c])));
                }
            }
        }
    }
}

test "alpha lanes match a scalar search on ties, edges and a short value list" {
    // The vector search keeps the first nearest value and wraps each texel's
    // product in 32 bits before the sum. A tie, a one-entry list, and a weight
    // whose sixteen worst terms do not fit in a u32 all have to match the
    // scalar bits, including which selector won.
    const Scalar = struct {
        fn search(alpha: [16]u8, vals: []const i32, weight: u32) struct { err: u64, sel: [16]i32 } {
            var sel: [16]i32 = undefined;
            var err: u64 = 0;
            for (alpha, 0..) |a, i| {
                var best: u8 = 255;
                var best_j: i32 = 0;
                for (vals, 0..) |v, j| {
                    const vv: u8 = @intCast(v);
                    const d: u8 = if (a > vv) a - vv else vv - a;
                    if (d < best) {
                        best = d;
                        best_j = @intCast(j);
                    }
                }
                sel[i] = best_j;
                err += @as(u32, @as(u32, best) * @as(u32, best)) *% weight;
            }
            return .{ .err = err, .sel = sel };
        }
    };

    const cases = [_]struct { alpha: [16]u8, vals: []const i32, weight: u32 }{
        .{ .alpha = @splat(0), .vals = &.{ 0, 255 }, .weight = 1 },
        .{ .alpha = @splat(255), .vals = &.{ 0, 255 }, .weight = 1 },
        // 10 is equidistant from 0 and 20; the first index wins.
        .{ .alpha = @splat(10), .vals = &.{ 0, 20 }, .weight = 3 },
        .{ .alpha = @splat(128), .vals = &.{40}, .weight = 0 },
        .{
            .alpha = .{ 0, 1, 2, 3, 10, 20, 21, 40, 41, 63, 64, 100, 127, 128, 200, 255 },
            .vals = &.{ 0, 21, 43, 64 },
            .weight = 7,
        },
        .{
            .alpha = @splat(255),
            .vals = &.{ 0, 255 },
            .weight = 4128,
        },
        .{
            .alpha = @splat(0),
            .vals = &.{255},
            .weight = 4129,
        },
        .{
            .alpha = @splat(255),
            .vals = &.{0},
            .weight = 70000,
        },
        .{
            .alpha = .{ 0, 255, 10, 20, 1, 254, 128, 64, 63, 100, 0, 255, 7, 8, 9, 200 },
            .vals = &.{ 0, 9, 18, 27, 37, 46, 55, 64 },
            .weight = std.math.maxInt(u32),
        },
    };

    for (cases) |case| {
        const expect = Scalar.search(case.alpha, case.vals, case.weight);
        var picked: [16]i32 = @splat(-1);
        alphaPick(case.alpha, case.vals, &picked);
        try std.testing.expectEqualSlices(i32, &expect.sel, &picked);
        try std.testing.expectEqual(expect.err, alphaError(case.alpha, case.vals, case.weight));
        var both: [16]i32 = @splat(-1);
        const err = alphaSelectors(case.alpha, case.vals, case.weight, &both);
        try std.testing.expectEqual(expect.err, err);
        try std.testing.expectEqualSlices(i32, &expect.sel, &both);
    }

    // A fixed sequence, so a lane that drifts fails on more than the edges.
    var state: u32 = 0x12345678;
    var alpha: [16]u8 = undefined;
    var vals: [8]i32 = undefined;
    for (0..32) |n| {
        for (&alpha) |*a| {
            state = state *% 1664525 +% 1013904223;
            a.* = @truncate(state >> 16);
        }
        const nvals = 1 + (n % 8);
        for (vals[0..nvals]) |*v| {
            state = state *% 1664525 +% 1013904223;
            v.* = @intCast((state >> 16) % 256);
        }
        const weight: u32 = switch (n % 4) {
            0 => 1,
            1 => 4128,
            2 => 4129,
            else => state | 1,
        };
        const expect = Scalar.search(alpha, vals[0..nvals], weight);
        var sel: [16]i32 = @splat(-1);
        const err = alphaSelectors(alpha, vals[0..nvals], weight, &sel);
        try std.testing.expectEqual(expect.err, err);
        try std.testing.expectEqualSlices(i32, &expect.sel, &sel);
    }
}

test "a parameter set with no mode falls back to mode 6" {
    // Upstream leaves the block uninitialised here; the contract promises mode
    // 6, and the port encodes that rather than a zeroed mode 0 block.
    const opaque_pixels: [16][4]u8 = @splat(.{ 40, 90, 200, 255 });
    var mixed: [16][4]u8 = opaque_pixels;
    mixed[3] = .{ 10, 20, 30, 255 };

    var no_modes = Params.slowest(.linear);
    no_modes.opaque_settings.use_mode = @splat(false);
    const fallback = compressBlock(&mixed, &no_modes);
    var mode6 = Params.slowest(.linear);
    mode6.mode6_only = true;
    try std.testing.expectEqualSlices(u8, &compressBlock(&mixed, &mode6), &fallback);
    try std.testing.expectEqual(@as(u5, 6), @ctz(fallback[0]));

    var alpha_pixels: [16][4]u8 = undefined;
    for (&alpha_pixels, 0..) |*p, i| p.* = .{ @intCast(i * 16), 100, 50, @intCast(i * 15) };

    var no_alpha_modes = Params.slowest(.linear);
    no_alpha_modes.alpha_settings.use_mode4 = false;
    no_alpha_modes.alpha_settings.use_mode5 = false;
    no_alpha_modes.alpha_settings.use_mode6 = false;
    no_alpha_modes.alpha_settings.use_mode7 = false;
    const alpha_fallback = compressBlock(&alpha_pixels, &no_alpha_modes);

    var mode6_alpha = Params.slowest(.linear);
    mode6_alpha.alpha_settings.use_mode4 = false;
    mode6_alpha.alpha_settings.use_mode5 = false;
    mode6_alpha.alpha_settings.use_mode7 = false;
    try std.testing.expectEqualSlices(u8, &compressBlock(&alpha_pixels, &mode6_alpha), &alpha_fallback);
    try std.testing.expectEqual(@as(u5, 6), @ctz(alpha_fallback[0]));
}

test "an allocation failure in the threaded wrapper is returned, not leaked" {
    const Harness = struct {
        fn run(allocator: std.mem.Allocator) !void {
            var blocks: [4 * 16]u8 = undefined;
            var pixels: [4 * 16][4]u8 = undefined;
            for (&pixels, 0..) |*pixel, i| pixel.* = .{ @truncate(i), @truncate(i * 3), @truncate(i * 11), 255 };
            const params = Params.ultrafast(.linear);
            try compressBlocksThreaded(allocator, &blocks, &pixels, &params, 2);
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Harness.run, .{});
}

/// A 128x128 picture built from integers only, so every machine builds the
/// same texels: slow colour ramps with grain on the left, a cut-out alpha
/// pattern top right, and a smooth alpha ramp with grain bottom right. The
/// texels come back block-major, 16 per block.
fn goldenPicture() [1024 * 16][4]u8 {
    @setEvalBranchQuota(10_000_000);
    const side = 128;
    var state: u32 = 0x2468ace1;
    var texels: [side * side][4]u8 = undefined;
    for (0..side) |y| {
        for (0..side) |x| {
            state = state *% 1664525 +% 1013904223;
            const grain: i32 = @as(i32, @intCast((state >> 16) % 13)) - 6;
            const tri = struct {
                fn f(v: usize, period: usize) i32 {
                    const p = v % period;
                    return @intCast(if (p * 2 < period) p * 510 / period else (period - p) * 510 / period);
                }
            }.f;
            const r = std.math.clamp(tri(x + y, 97) + grain, 0, 255);
            const g = std.math.clamp(tri(x * 2 + 30, 151) + grain, 0, 255);
            const b = std.math.clamp(tri(y * 3 + x, 211) + grain, 0, 255);
            const a: i32 = if (x < side / 2)
                255
            else if (y < side / 2)
                (if (((x / 5) + (y / 7)) % 3 == 0) 0 else 255)
            else
                std.math.clamp(tri(x + y * 2, 173) + grain, 0, 255);
            texels[y * side + x] = .{ @intCast(r), @intCast(g), @intCast(b), @intCast(a) };
        }
    }
    var blocks: [1024 * 16][4]u8 = undefined;
    for (0..1024) |b| {
        for (0..16) |i| {
            blocks[b * 16 + i] = texels[((b / 32) * 4 + (i >> 2)) * side + (b % 32) * 4 + (i & 3)];
        }
    }
    return blocks;
}

/// What the golden picture must encode to: the SHA-256 of the blocks and the
/// summed squared RGBA error of their decode. Index is preset * 2 + metric.
const golden = [14]struct { sha: []const u8, sse: u64 }{
    .{ .sha = "99e71e23db043de1e6fe4645361af87ca40c6f5589a806855f1aefd92f9f5bb0", .sse = 999265 },
    .{ .sha = "6b50762d9cff38931ac2059ee2f6b08b4e845ad25515ff6087679f9e497a2793", .sse = 1745647 },
    .{ .sha = "5da0119bc98d5ee0febc13d862e57934fdce791e958179f59aa5029db1c88861", .sse = 623177 },
    .{ .sha = "333f3962341d214fee131e51531f88a4d36b2ba747e475f78b68921601d5e010", .sse = 1137418 },
    .{ .sha = "0457d03883d1374b04242c98c561e3cf5213b43fb1b2cd63894ce89ca9821f0a", .sse = 632341 },
    .{ .sha = "333f3962341d214fee131e51531f88a4d36b2ba747e475f78b68921601d5e010", .sse = 1137418 },
    .{ .sha = "75c7b1c49aedbf7acba7b40113521895f4c2bd327068e804decd32a71359f37d", .sse = 554312 },
    .{ .sha = "58a476de284b01c6af70e72aae7f7c3fecec014d9b539ee9ac4bef1379efb8b6", .sse = 1158593 },
    .{ .sha = "6b7e8d176f1efeaafc81342dbef5112d1b1b5d35da50e224d41f983675c53e43", .sse = 566713 },
    .{ .sha = "737f24f19c70f235a17e2e3b06cf96b52e5f0be9ef93545ae72829a7d3f77c1e", .sse = 1062495 },
    .{ .sha = "c2f1622d1a92ad02b2238603fa35c514c633347ac9db65d7fcb5c254ced89d85", .sse = 528309 },
    .{ .sha = "6325f65b653f84d5e42ce4af7ef1d1914d7e3a6eaf5076671a6cbf78b22beebd", .sse = 1060139 },
    .{ .sha = "1c6f73d742cbf3075fb95832b54a5b2236babe4d1f876b8d5eac2e94f45fe0a9", .sse = 522558 },
    .{ .sha = "643f7f685264cc10fea7ecf7907eafd8176ebafe74ab0213f8ab426bc7e65e65", .sse = 1078754 },
};

test "the golden picture encodes to the recorded bytes and closeness at every preset, metric and thread count" {
    const decode = @import("decode.zig");
    const pixels = goldenPicture();
    var blocks: [1024 * 16]u8 = undefined;
    var threaded: [1024 * 16]u8 = undefined;
    for (0..14) |case| {
        const params = presetParams(@intCast(case / 2), if (case % 2 == 0) .linear else .perceptual);
        try compressBlocks(&blocks, &pixels, &params);

        // Every kernel this machine can run writes the same bytes.
        const usable = usableKernels();
        for (usable.items[0..usable.len]) |choice| {
            choice.run(&threaded, &pixels, 1024, &params);
            try std.testing.expectEqualSlices(u8, &blocks, &threaded);
        }

        // Bytes: one digest per case, and the same bytes at every worker count.
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(&blocks, &digest, .{});
        const hex = std.fmt.bytesToHex(digest, .lower);
        for ([_]usize{ 2, 3, 7 }) |threads| {
            try compressBlocksThreaded(std.testing.allocator, &threaded, &pixels, &params, threads);
            try std.testing.expectEqualSlices(u8, &blocks, &threaded);
        }

        // Closeness: the decode may not be further from the source than recorded.
        var sse: u64 = 0;
        for (0..1024) |b| {
            var out: [16]decode.Rgba = undefined;
            try decode.decodeBlock(blocks[b * 16 ..][0..16], &out);
            for (0..16) |i| {
                const got: [4]u8 = @bitCast(out[i]);
                for (0..4) |c| {
                    const d = @as(i64, got[c]) - @as(i64, pixels[b * 16 + i][c]);
                    sse += @intCast(d * d);
                }
            }
        }
        try std.testing.expectEqualStrings(golden[case].sha, &hex);
        try std.testing.expect(sse <= golden[case].sse);
    }
}

/// The kernel a ReleaseSafe build compiles without safety checks must write
/// the same block as the checked encoder. That block must decode, and a solid
/// colour must come back unchanged: the solid path stores the texel itself.
fn expectEncoded(pixels: *const [16][4]u8) !void {
    const decode = @import("decode.zig");
    var solid = true;
    for (pixels[1..]) |px| {
        if (!std.mem.eql(u8, &px, &pixels[0])) {
            solid = false;
            break;
        }
    }
    for ([_]Metric{ .linear, .perceptual }) |metric| {
        const params = Params.ultrafast(metric);
        const checked = compressBlock(pixels, &params);
        var via_kernel: [16]u8 = undefined;
        try compressBlocks(&via_kernel, pixels, &params);
        try std.testing.expectEqualSlices(u8, &checked, &via_kernel);
        var out: [16]decode.Rgba = undefined;
        try decode.decodeBlock(&via_kernel, &out);
        if (!solid) continue;
        for (out) |px| try std.testing.expectEqual(pixels[0], px);
    }
}

/// One fuzz input: 64 bytes, sixteen RGBA8 texels. A shorter input is a block
/// whose trailing texels are black.
fn fuzzEncode(_: void, smith: *std.testing.Smith) !void {
    var raw: [64]u8 = @splat(0);
    if (smith.in) |in| {
        const n = @min(in.len, raw.len);
        @memcpy(raw[0..n], in[0..n]);
    } else {
        smith.bytes(&raw);
    }
    const pixels: *const [16][4]u8 = @ptrCast(&raw);
    try expectEncoded(pixels);
}

fn repeatTexel(texel: [4]u8) [64]u8 {
    var raw: [64]u8 = undefined;
    for (0..16) |i| @memcpy(raw[i * 4 ..][0..4], &texel);
    return raw;
}

test "fuzz: an arbitrary block encodes, decodes, and matches the checked kernel" {
    const solid = repeatTexel(.{ 17, 34, 51, 255 });
    const solid_alpha = repeatTexel(.{ 200, 10, 30, 40 });
    var gradient: [64]u8 = undefined;
    for (&gradient, 0..) |*b, i| b.* = @truncate(i *% 17);
    var alpha_mix: [64]u8 = undefined;
    for (0..16) |i| {
        const v: u8 = @truncate(i * 15);
        alpha_mix[i * 4 + 0] = v;
        alpha_mix[i * 4 + 1] = 128;
        alpha_mix[i * 4 + 2] = 255 - v;
        alpha_mix[i * 4 + 3] = if (i % 2 == 0) 255 else 0;
    }
    const white = repeatTexel(.{ 255, 255, 255, 255 });
    try std.testing.fuzz({}, fuzzEncode, .{
        .corpus = &.{
            &solid,
            &solid_alpha,
            &gradient,
            &alpha_mix,
            &white,
        },
    });
}
