//! The scalar BC7 compressor, ported from bc7enc.cpp.
//!
//! Original: bc7enc.cpp, Copyright (C) 2020-2021 Richard Geldreich, Jr.,
//! MIT licence or public domain. See LICENSES/MIT.txt,
//! LICENSES/Unlicense.txt and NOTICE.
//!
//! Modes 1 and 6 encode opaque blocks; modes 5, 6 and 7 encode blocks with
//! alpha. The port keeps the upstream integer widths and f32 operation order,
//! because the output bytes depend on them. The published BC7 tables come from
//! bc7e/tables.zig; the lookup tables the encoder derives from them are built
//! by `init()`.

const std = @import("std");
const bc7e = @import("bc7e.zig");
const tables = @import("bc7e/tables.zig");

pub const Metric = bc7e.Metric;

pub const MAX_PARTITIONS: u32 = 64;
pub const MAX_UBER_LEVEL: u32 = 4;

/// The upstream single-colour table indices (`BC7ENC_MODE_1_OPTIMAL_INDEX`,
/// `BC7E_MODE_7_OPTIMAL_INDEX`).
const MODE1_OPTIMAL_INDEX: u32 = 2;
const MODE7_OPTIMAL_INDEX: u32 = 1;

/// `bc7enc_compress_block_params` from bc7enc.h, field for field.
pub const Params = struct {
    /// Bit i enables mode i. If no eligible mode is enabled, mode 6 is forced.
    mode_mask: u32 = std.math.maxInt(u32),
    /// Mode 1 partition scan, 0 disables mode 1, up to MAX_PARTITIONS.
    max_partitions: u32 = MAX_PARTITIONS,
    /// Relative RGBA or YCbCrA weights.
    weights: [4]u32 = .{ 128, 64, 16, 32 },
    /// 0..MAX_UBER_LEVEL; higher is slower and better.
    uber_level: u32 = 0,
    /// YCbCr error instead of RGB.
    perceptual: bool = true,
    try_least_squares: bool = true,
    /// Skip lesser-used mode 1/7 partitions unless a key partition predicts
    /// them. Slightly lower quality, up to 11% faster.
    mode17_partition_estimation_filterbank: bool = true,
    force_alpha: bool = false,
    force_selectors: bool = false,
    selectors: [16]u8 = @splat(0),
    quant_mode6_endpoints: bool = false,
    bias_mode1_pbits: bool = false,
    pbit1_weight: f32 = 1.0,
    mode1_error_weight: f32 = 1.0,
    mode5_error_weight: f32 = 1.0,
    mode6_error_weight: f32 = 1.0,
    mode7_error_weight: f32 = 1.0,
    low_frequency_partition_weight: f32 = 1.0,

    /// `bc7enc_compress_block_params_init`: defaults with perceptual weights.
    pub fn init() Params {
        var p: Params = .{};
        p.setPerceptualWeights();
        return p;
    }

    /// The default followed by `bc7enc_compress_block_params_init_linear_weights`.
    pub fn initLinear() Params {
        var p: Params = .{};
        p.setLinearWeights();
        return p;
    }

    /// The default followed by `..._init_perceptual_weights`.
    pub fn initPerceptual() Params {
        var p: Params = .{};
        p.setPerceptualWeights();
        return p;
    }

    pub fn setLinearWeights(p: *Params) void {
        p.perceptual = false;
        p.weights = .{ 1, 1, 1, 1 };
    }

    pub fn setPerceptualWeights(p: *Params) void {
        p.perceptual = true;
        p.weights = .{ 128, 64, 16, 32 };
    }
};

/// Which of the reduced-entropy weight changes to apply. Upstream's `-e`
/// turns all four on, and its `-zw`, `-zp`, `-zq` and `-zo` options turn one
/// off each; a field left `true` here is the `-e` behaviour.
pub const ReducedEntropyPolicy = struct {
    /// `-zw`: bias the mode 5 and mode 6 error weights.
    weight_modes: bool = true,
    /// `-zp`: slightly prefer lower-frequency mode 1/7 partitions.
    low_frequency_partitions: bool = true,
    /// `-zq`: quantise mode 6 endpoints.
    quant_mode6_endpoints: bool = true,
    /// `-zo`: disfavour p-bit 1.
    pbit1_weighting: bool = true,
    /// Which weight pair `weight_modes` selects: the opaque pair or the
    /// alpha-bearing one.
    has_alpha: bool = false,
};

/// The parameters `rdo_bc_encoder::init_encoder_params` uses when
/// `m_bc7enc_reduce_entropy` is set, on top of the metric defaults.
///
/// The filterbank is always off in this mode; each further change is gated by
/// its field in `policy`, so turning one off reproduces upstream's `-z` toggle
/// for it rather than reverting the whole set.
pub fn reducedEntropyParamsPolicy(metric: Metric, policy: ReducedEntropyPolicy) Params {
    var p = switch (metric) {
        .linear => Params.initLinear(),
        .perceptual => Params.initPerceptual(),
    };
    p.mode17_partition_estimation_filterbank = false;
    if (policy.weight_modes) {
        if (policy.has_alpha) {
            p.mode5_error_weight = 0.7;
            p.mode6_error_weight = 0.6;
        } else {
            p.mode6_error_weight = 0.4;
        }
    }
    if (policy.low_frequency_partitions) p.low_frequency_partition_weight = 0.9999;
    if (policy.quant_mode6_endpoints) p.quant_mode6_endpoints = true;
    if (policy.pbit1_weighting) p.pbit1_weight = 1.3;
    return p;
}

/// `reducedEntropyParamsPolicy` with every toggle on: what upstream's plain
/// `-e` does.
pub fn reducedEntropyParams(metric: Metric, has_alpha: bool) Params {
    return reducedEntropyParamsPolicy(metric, .{ .has_alpha = has_alpha });
}

const ColorQuad = struct {
    c: [4]u8,

    inline fn set(r: i32, g: i32, b: i32, a: i32) ColorQuad {
        return .{ .c = .{ @intCast(r), @intCast(g), @intCast(b), @intCast(a) } };
    }

    inline fn setClamped(r: i32, g: i32, b: i32, a: i32) ColorQuad {
        return .{ .c = .{
            @intCast(clampi(r, 0, 255)),
            @intCast(clampi(g, 0, 255)),
            @intCast(clampi(b, 0, 255)),
            @intCast(clampi(a, 0, 255)),
        } };
    }

    inline fn notEquals(a: ColorQuad, b: ColorQuad) bool {
        return a.c[0] != b.c[0] or a.c[1] != b.c[1] or a.c[2] != b.c[2] or a.c[3] != b.c[3];
    }
};

const Vec4F = struct {
    c: [4]f32,
};

inline fn clampi(v: i32, lo: i32, hi: i32) i32 {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

inline fn clampf(v: f32, lo: f32, hi: f32) f32 {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

inline fn saturate(v: f32) f32 {
    return clampf(v, 0.0, 1.0);
}

inline fn sqi(v: i32) i32 {
    return v * v;
}

inline fn sqf(v: f32) f32 {
    return v * v;
}

inline fn iabs32(v: i32) i32 {
    return if (v < 0) -v else v;
}

inline fn toF(v: anytype) f32 {
    return @floatFromInt(v);
}

/// Scale a mode-error estimate by a public weight and round it, staying total
/// for every finite weight.
///
/// Upstream multiplies in f32 and casts straight to `uint64_t`; that cast is
/// undefined for a negative or non-finite weight and for a product at or above
/// 2^64. The port keeps upstream's f32 arithmetic for every case upstream
/// defines — any weight at or above 0 whose product fits — maps an undefined
/// weight to the neutral 1.0, and saturates a product that would overflow.
/// A weight the arithmetic can use: an undefined value (negative or
/// non-finite) behaves as the neutral 1.0, which is the port's choice for what
/// upstream leaves undefined.
fn neutralWeight(weight: f32) f32 {
    return if (std.math.isFinite(weight) and weight >= 0.0) weight else 1.0;
}

fn scaledError(err: u64, weight_in: f32) u64 {
    const weight = neutralWeight(weight_in);
    const scaled = toF(err) * weight + 0.5;
    const limit: f32 = @floatFromInt(std.math.maxInt(u64));
    if (!(scaled < limit)) return std.math.maxInt(u64);
    return @intFromFloat(scaled);
}

/// Scale a channel weight by a float factor, saturating at u32's limit.
/// Upstream's `(int)(weight * factor)` is undefined when the product leaves the
/// int range; this port promises a total call for in-range weights, so the
/// result saturates instead of trapping.
fn scaledWeight(weight: u32, factor: f32) u32 {
    const scaled = toF(weight) * factor;
    const limit: f32 = @floatFromInt(std.math.maxInt(u32));
    if (!(scaled < limit)) return std.math.maxInt(u32);
    return @intFromFloat(scaled);
}

inline fn signExtendU64(v: i32) u64 {
    return @bitCast(@as(i64, v));
}

inline fn vec4FSetScalar(x: f32) Vec4F {
    return .{ .c = .{ x, x, x, x } };
}

inline fn vec4FFromColor(pc: ColorQuad) Vec4F {
    return .{ .c = .{ toF(pc.c[0]), toF(pc.c[1]), toF(pc.c[2]), toF(pc.c[3]) } };
}

inline fn vec4FAdd(a: Vec4F, b: Vec4F) Vec4F {
    return .{ .c = .{ a.c[0] + b.c[0], a.c[1] + b.c[1], a.c[2] + b.c[2], a.c[3] + b.c[3] } };
}

inline fn vec4FSub(a: Vec4F, b: Vec4F) Vec4F {
    return .{ .c = .{ a.c[0] - b.c[0], a.c[1] - b.c[1], a.c[2] - b.c[2], a.c[3] - b.c[3] } };
}

inline fn vec4FDot(a: Vec4F, b: Vec4F) f32 {
    return a.c[0] * b.c[0] + a.c[1] * b.c[1] + a.c[2] * b.c[2] + a.c[3] * b.c[3];
}

inline fn vec4FMul(a: Vec4F, s: f32) Vec4F {
    return .{ .c = .{ a.c[0] * s, a.c[1] * s, a.c[2] * s, a.c[3] * s } };
}

fn vec4FNormalizeInPlace(v: *Vec4F) void {
    var s = v.c[0] * v.c[0] + v.c[1] * v.c[1] + v.c[2] * v.c[2] + v.c[3] * v.c[3];
    if (s != 0.0) {
        s = 1.0 / @sqrt(s);
        v.c[0] *= s;
        v.c[1] *= s;
        v.c[2] *= s;
        v.c[3] *= s;
    }
}

fn vec4FSaturateInPlace(v: *Vec4F) void {
    v.c[0] = saturate(v.c[0]);
    v.c[1] = saturate(v.c[1]);
    v.c[2] = saturate(v.c[2]);
    v.c[3] = saturate(v.c[3]);
}

fn vec4FSaturate(v: Vec4F) Vec4F {
    return .{ .c = .{ saturate(v.c[0]), saturate(v.c[1]), saturate(v.c[2]), saturate(v.c[3]) } };
}

const EndpointErr = struct {
    err: u16,
    lo: u8,
    hi: u8,
};

var g_bc7_mode_1_optimal_endpoints: [256][2]EndpointErr = undefined;
var g_bc7_mode_7_optimal_endpoints: [256][2][2]EndpointErr = undefined;

var g_mode1_rgba_midpoints: [64][2]f32 = undefined;
var g_mode5_rgba_midpoints: [128]f32 = undefined;
var g_mode7_rgba_midpoints: [32][2]f32 = undefined;

var g_mode6_reduced_quant: [2048][2]u8 = undefined;

/// The BT.709 chroma scale factors `bc7enc_compress_block` folds into the
/// perceptual weights. Computed in `init()` so the operations happen in f32,
/// exactly as the C++ does.
var g_pr_weight: f32 = undefined;
var g_pb_weight: f32 = undefined;

var init_mutex: std.atomic.Mutex = .unlocked;
var initialized: bool = false;

/// Build the endpoint-quantisation lookup tables and the midpoint tables.
/// Idempotent and thread-safe; `compressBlock` calls it, so a caller cannot
/// forget it.
pub fn init() void {
    if (@atomicLoad(bool, &initialized, .acquire)) return;
    while (!init_mutex.tryLock()) std.atomic.spinLoopHint();
    defer init_mutex.unlock();
    if (initialized) return;

    // Mode 7 endpoint midpoints.
    for (0..2) |pi| {
        const p: u32 = @intCast(pi);
        for (0..32) |i| {
            var vl: u32 = ((@as(u32, @intCast(i)) << 1) | p) << 2;
            vl |= (vl >> 6);
            const lo: f32 = toF(vl) / 255.0;

            const ih: u32 = @min(@as(u32, 31), @as(u32, @intCast(i)) + 1);
            var vh: u32 = ((ih << 1) | p) << 2;
            vh |= (vh >> 6);
            const hi: f32 = toF(vh) / 255.0;

            g_mode7_rgba_midpoints[i][pi] = if (i == 31) 1.0 else (lo + hi) / 2.0;
        }
    }

    // Mode 1 endpoint midpoints.
    for (0..2) |pi| {
        const p: u32 = @intCast(pi);
        for (0..64) |i| {
            var vl: u32 = ((@as(u32, @intCast(i)) << 1) | p) << 1;
            vl |= (vl >> 7);
            const lo: f32 = toF(vl) / 255.0;

            const ih: u32 = @min(@as(u32, 63), @as(u32, @intCast(i)) + 1);
            var vh: u32 = ((ih << 1) | p) << 1;
            vh |= (vh >> 7);
            const hi: f32 = toF(vh) / 255.0;

            g_mode1_rgba_midpoints[i][pi] = if (i == 63) 1.0 else (lo + hi) / 2.0;
        }
    }

    // Mode 5 endpoint midpoints.
    for (0..128) |i| {
        var vl: u32 = @as(u32, @intCast(i)) << 1;
        vl |= (vl >> 7);
        const lo: f32 = toF(vl) / 255.0;

        const ih: u32 = @min(@as(u32, 127), @as(u32, @intCast(i)) + 1);
        var vh: u32 = ih << 1;
        vh |= (vh >> 7);
        const hi: f32 = toF(vh) / 255.0;

        g_mode5_rgba_midpoints[i] = if (i == 127) 1.0 else (lo + hi) / 2.0;
    }

    // The nearest 7-bit mode 6 value to each 11-bit level, for each p-bit.
    for (0..2) |pi| {
        const p: u32 = @intCast(pi);
        for (0..2048) |i| {
            const f: f32 = toF(@as(u32, @intCast(i))) / 2047.0;

            var best_err: f32 = 1e+9;
            var best_index: i32 = 0;
            for (0..64) |j| {
                const jj: i32 = @intCast(j);
                const ik: i32 = @divTrunc(jj * 127 + 31, 63);
                const k: f32 = toF(@as(u32, @intCast((ik << 1))) + p) / 255.0;

                const e: f32 = @abs(k - f);
                if (e < best_err) {
                    best_err = e;
                    best_index = ik;
                }
            }

            g_mode6_reduced_quant[i][pi] = @intCast(best_index);
        }
    }

    // Mode 1: 666.1 single-colour table.
    for (0..256) |ci| {
        const c: i32 = @intCast(ci);
        for (0..2) |lpi| {
            const lp: u32 = @intCast(lpi);
            var best: EndpointErr = .{ .err = std.math.maxInt(u16), .lo = 0, .hi = 0 };
            for (0..64) |li| {
                const l: u32 = @intCast(li);
                var low: u32 = ((l << 1) | lp) << 1;
                low |= (low >> 7);
                for (0..64) |hi| {
                    const h: u32 = @intCast(hi);
                    var high: u32 = ((h << 1) | lp) << 1;
                    high |= (high >> 7);
                    const k: i32 = @intCast((low * (64 - tables.weights3[MODE1_OPTIMAL_INDEX]) + high * tables.weights3[MODE1_OPTIMAL_INDEX] + 32) >> 6);
                    const err = (k - c) * (k - c);
                    if (err < @as(i32, best.err)) {
                        best = .{ .err = @intCast(err), .lo = @intCast(l), .hi = @intCast(h) };
                    }
                }
            }
            g_bc7_mode_1_optimal_endpoints[ci][lpi] = best;
        }
    }

    // Mode 7: 555.1 2-bit indices.
    for (0..256) |ci| {
        const c: i32 = @intCast(ci);
        for (0..2) |hpi| {
            const hp: u32 = @intCast(hpi);
            for (0..2) |lpi| {
                const lp: u32 = @intCast(lpi);
                var best: EndpointErr = .{ .err = std.math.maxInt(u16), .lo = 0, .hi = 0 };
                for (0..32) |li| {
                    const l: u32 = @intCast(li);
                    var low: u32 = ((l << 1) | lp) << 2;
                    low |= (low >> 6);
                    for (0..32) |hi| {
                        const h: u32 = @intCast(hi);
                        var high: u32 = ((h << 1) | hp) << 2;
                        high |= (high >> 6);
                        const k: i32 = @intCast((low * (64 - tables.weights2[MODE7_OPTIMAL_INDEX]) + high * tables.weights2[MODE7_OPTIMAL_INDEX] + 32) >> 6);
                        const err = (k - c) * (k - c);
                        if (err < @as(i32, best.err)) {
                            best = .{ .err = @intCast(err), .lo = @intCast(l), .hi = @intCast(h) };
                        }
                    }
                }
                g_bc7_mode_7_optimal_endpoints[ci][hpi][lpi] = best;
            }
        }
    }

    // BT.709 chroma weights, in f32 steps.
    const half: f32 = 0.5;
    const one: f32 = 1.0;
    const luma_r: f32 = 0.2126;
    const luma_b: f32 = 0.0722;
    const a: f32 = half / (one - luma_r);
    g_pr_weight = a * a;
    const b: f32 = half / (one - luma_b);
    g_pb_weight = b * b;

    @atomicStore(bool, &initialized, true, .release);
}

const CellParams = struct {
    num_pixels: u32 = 0,
    pixels: []const ColorQuad = &.{},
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

const CellResults = struct {
    best_overall_err: u64 = std.math.maxInt(u64),
    low_endpoint: ColorQuad = .{ .c = .{ 0, 0, 0, 0 } },
    high_endpoint: ColorQuad = .{ .c = .{ 0, 0, 0, 0 } },
    pbits: [2]u32 = .{ 0, 0 },
    selectors: []u8 = &.{},
    selectors_temp: []u8 = &.{},
};

fn computeLeastSquaresEndpointsRgba(
    n: u32,
    selectors: []const u8,
    selector_weights: []const f32,
    xl: *Vec4F,
    xh: *Vec4F,
    colors: []const ColorQuad,
) void {
    var z00: f32 = 0.0;
    var z01: f32 = 0.0;
    var z10: f32 = 0.0;
    var z11: f32 = 0.0;
    var q00_r: f32 = 0.0;
    var q10_r: f32 = 0.0;
    var t_r: f32 = 0.0;
    var q00_g: f32 = 0.0;
    var q10_g: f32 = 0.0;
    var t_g: f32 = 0.0;
    var q00_b: f32 = 0.0;
    var q10_b: f32 = 0.0;
    var t_b: f32 = 0.0;
    var q00_a: f32 = 0.0;
    var q10_a: f32 = 0.0;
    var t_a: f32 = 0.0;
    for (0..n) |i| {
        const sel = selectors[i];
        const w4 = selector_weights[@as(usize, sel) * 4 ..];
        z00 += w4[0];
        z10 += w4[1];
        z11 += w4[2];
        const w = w4[3];
        const p = colors[i].c;
        q00_r += w * toF(p[0]);
        t_r += toF(p[0]);
        q00_g += w * toF(p[1]);
        t_g += toF(p[1]);
        q00_b += w * toF(p[2]);
        t_b += toF(p[2]);
        q00_a += w * toF(p[3]);
        t_a += toF(p[3]);
    }

    q10_r = t_r - q00_r;
    q10_g = t_g - q00_g;
    q10_b = t_b - q00_b;
    q10_a = t_a - q00_a;

    z01 = z10;

    var det = z00 * z11 - z01 * z10;
    if (det != 0.0) det = 1.0 / det;

    const iz00 = z11 * det;
    const iz01 = -z01 * det;
    const iz10 = -z10 * det;
    const iz11 = z00 * det;

    xl.c[0] = iz00 * q00_r + iz01 * q10_r;
    xh.c[0] = iz10 * q00_r + iz11 * q10_r;
    xl.c[1] = iz00 * q00_g + iz01 * q10_g;
    xh.c[1] = iz10 * q00_g + iz11 * q10_g;
    xl.c[2] = iz00 * q00_b + iz01 * q10_b;
    xh.c[2] = iz10 * q00_b + iz11 * q10_b;
    xl.c[3] = iz00 * q00_a + iz01 * q10_a;
    xh.c[3] = iz10 * q00_a + iz11 * q10_a;

    for (0..4) |c| {
        if (xl.c[c] < 0.0 or xh.c[c] > 255.0) {
            var lo_v: u32 = std.math.maxInt(u32);
            var hi_v: u32 = 0;
            for (0..n) |i| {
                lo_v = @min(lo_v, colors[i].c[c]);
                hi_v = @max(hi_v, colors[i].c[c]);
            }
            if (lo_v == hi_v) {
                xl.c[c] = toF(lo_v);
                xh.c[c] = toF(hi_v);
            }
        }
    }
}

fn computeLeastSquaresEndpointsRgb(
    n: u32,
    selectors: []const u8,
    selector_weights: []const f32,
    xl: *Vec4F,
    xh: *Vec4F,
    colors: []const ColorQuad,
) void {
    var z00: f32 = 0.0;
    var z01: f32 = 0.0;
    var z10: f32 = 0.0;
    var z11: f32 = 0.0;
    var q00_r: f32 = 0.0;
    var q10_r: f32 = 0.0;
    var t_r: f32 = 0.0;
    var q00_g: f32 = 0.0;
    var q10_g: f32 = 0.0;
    var t_g: f32 = 0.0;
    var q00_b: f32 = 0.0;
    var q10_b: f32 = 0.0;
    var t_b: f32 = 0.0;
    for (0..n) |i| {
        const sel = selectors[i];
        const w4 = selector_weights[@as(usize, sel) * 4 ..];
        z00 += w4[0];
        z10 += w4[1];
        z11 += w4[2];
        const w = w4[3];
        const p = colors[i].c;
        q00_r += w * toF(p[0]);
        t_r += toF(p[0]);
        q00_g += w * toF(p[1]);
        t_g += toF(p[1]);
        q00_b += w * toF(p[2]);
        t_b += toF(p[2]);
    }

    q10_r = t_r - q00_r;
    q10_g = t_g - q00_g;
    q10_b = t_b - q00_b;

    z01 = z10;

    var det = z00 * z11 - z01 * z10;
    if (det != 0.0) det = 1.0 / det;

    const iz00 = z11 * det;
    const iz01 = -z01 * det;
    const iz10 = -z10 * det;
    const iz11 = z00 * det;

    xl.c[0] = iz00 * q00_r + iz01 * q10_r;
    xh.c[0] = iz10 * q00_r + iz11 * q10_r;
    xl.c[1] = iz00 * q00_g + iz01 * q10_g;
    xh.c[1] = iz10 * q00_g + iz11 * q10_g;
    xl.c[2] = iz00 * q00_b + iz01 * q10_b;
    xh.c[2] = iz10 * q00_b + iz11 * q10_b;
    xl.c[3] = 255.0;
    xh.c[3] = 255.0;

    for (0..3) |c| {
        if (xl.c[c] < 0.0 or xh.c[c] > 255.0) {
            var lo_v: u32 = std.math.maxInt(u32);
            var hi_v: u32 = 0;
            for (0..n) |i| {
                lo_v = @min(lo_v, colors[i].c[c]);
                hi_v = @max(hi_v, colors[i].c[c]);
            }
            if (lo_v == hi_v) {
                xl.c[c] = toF(lo_v);
                xh.c[c] = toF(hi_v);
            }
        }
    }
}

fn computeLeastSquaresEndpointsA(
    n: u32,
    selectors: []const u8,
    selector_weights: []const f32,
    xl: *f32,
    xh: *f32,
    colors: []const ColorQuad,
) void {
    var z00: f32 = 0.0;
    var z01: f32 = 0.0;
    var z10: f32 = 0.0;
    var z11: f32 = 0.0;
    var q00_a: f32 = 0.0;
    var q10_a: f32 = 0.0;
    var t_a: f32 = 0.0;
    for (0..n) |i| {
        const sel = selectors[i];
        const w4 = selector_weights[@as(usize, sel) * 4 ..];
        z00 += w4[0];
        z10 += w4[1];
        z11 += w4[2];
        const w = w4[3];
        q00_a += w * toF(colors[i].c[3]);
        t_a += toF(colors[i].c[3]);
    }

    q10_a = t_a - q00_a;

    z01 = z10;

    var det = z00 * z11 - z01 * z10;
    if (det != 0.0) det = 1.0 / det;

    const iz00 = z11 * det;
    const iz01 = -z01 * det;
    const iz10 = -z10 * det;
    const iz11 = z00 * det;

    xl.* = iz00 * q00_a + iz01 * q10_a;
    xh.* = iz10 * q00_a + iz11 * q10_a;

    if (xl.* < 0.0 or xh.* > 255.0) {
        var lo_v: u32 = std.math.maxInt(u32);
        var hi_v: u32 = 0;
        for (0..n) |i| {
            lo_v = @min(lo_v, colors[i].c[3]);
            hi_v = @max(hi_v, colors[i].c[3]);
        }
        if (lo_v == hi_v) {
            xl.* = toF(lo_v);
            xh.* = toF(hi_v);
        }
    }
}

fn scaleColor(pc: ColorQuad, params: *const CellParams) ColorQuad {
    const n: u32 = params.comp_bits + @as(u32, @intFromBool(params.has_pbits));
    var res: ColorQuad = undefined;
    for (0..4) |i| {
        var v: u32 = @as(u32, pc.c[i]) << @intCast(8 - n);
        v |= (v >> @intCast(n));
        res.c[i] = @intCast(v);
    }
    return res;
}

/// Luma and chroma of one colour, the integer form `computeColorDistanceRgb`
/// uses when the metric is perceptual. The three products depend only on that
/// colour, so a loop that scores one colour against many computes them once.
const PerceptualAxes = struct {
    l: i32,
    cr: i32,
    cb: i32,
};

inline fn perceptualAxes(e: ColorQuad) PerceptualAxes {
    const l: i32 = @as(i32, e.c[0]) * 109 + @as(i32, e.c[1]) * 366 + @as(i32, e.c[2]) * 37;
    return .{
        .l = l,
        .cr = (@as(i32, e.c[0]) << 9) - l,
        .cb = (@as(i32, e.c[2]) << 9) - l,
    };
}

inline fn perceptualRgbError(a: PerceptualAxes, b: PerceptualAxes, w0: u32, w1: u32, w2: u32) u64 {
    const dr: i32 = (a.l - b.l) >> 8;
    const dg: i32 = (a.cr - b.cr) >> 8;
    const db: i32 = (a.cb - b.cb) >> 8;
    const dr2: u32 = @bitCast(dr * dr);
    const dg2: u32 = @bitCast(dg * dg);
    const db2: u32 = @bitCast(db * db);
    return @as(u64, (w0 *% dr2) +% (w1 *% dg2) +% (w2 *% db2));
}

fn computeColorDistanceRgb(e1: ColorQuad, e2: ColorQuad, perceptual: bool, weights: *const [4]u32) u64 {
    var dr: i32 = 0;
    var dg: i32 = 0;
    var db: i32 = 0;

    if (perceptual) {
        return perceptualRgbError(perceptualAxes(e1), perceptualAxes(e2), weights[0], weights[1], weights[2]);
    } else {
        dr = @as(i32, e1.c[0]) - @as(i32, e2.c[0]);
        dg = @as(i32, e1.c[1]) - @as(i32, e2.c[1]);
        db = @as(i32, e1.c[2]) - @as(i32, e2.c[2]);
    }

    const dr2: u32 = @bitCast(dr * dr);
    const dg2: u32 = @bitCast(dg * dg);
    const db2: u32 = @bitCast(db * db);
    return @as(u64, (weights[0] *% dr2) +% (weights[1] *% dg2) +% (weights[2] *% db2));
}

fn computeColorDistanceRgba(e1: ColorQuad, e2: ColorQuad, perceptual: bool, weights: *const [4]u32) u64 {
    const da: i32 = @as(i32, e1.c[3]) - @as(i32, e2.c[3]);
    const da2: u32 = @bitCast(da * da);
    return computeColorDistanceRgb(e1, e2, perceptual, weights) + @as(u64, weights[3] *% da2);
}

fn packMode1ToOneColor(
    params: *const CellParams,
    results: *CellResults,
    r: u32,
    g: u32,
    b: u32,
    selectors: []u8,
) u64 {
    var best_err: u32 = std.math.maxInt(u32);
    var best_p: u32 = 0;

    for (0..2) |p| {
        const err: u32 = @as(u32, g_bc7_mode_1_optimal_endpoints[r][p].err) +
            @as(u32, g_bc7_mode_1_optimal_endpoints[g][p].err) +
            @as(u32, g_bc7_mode_1_optimal_endpoints[b][p].err);
        if (err < best_err) {
            best_err = err;
            best_p = @intCast(p);
            if (best_err == 0) break;
        }
    }

    const er = &g_bc7_mode_1_optimal_endpoints[r][best_p];
    const eg = &g_bc7_mode_1_optimal_endpoints[g][best_p];
    const eb = &g_bc7_mode_1_optimal_endpoints[b][best_p];

    results.low_endpoint = ColorQuad.set(er.lo, eg.lo, eb.lo, 0);
    results.high_endpoint = ColorQuad.set(er.hi, eg.hi, eb.hi, 0);
    results.pbits[0] = best_p;
    results.pbits[1] = 0;

    @memset(selectors[0..params.num_pixels], @intCast(MODE1_OPTIMAL_INDEX));

    var p: ColorQuad = undefined;
    for (0..3) |i| {
        var low: u32 = ((@as(u32, results.low_endpoint.c[i]) << 1) | results.pbits[0]) << 1;
        low |= (low >> 7);

        var high: u32 = ((@as(u32, results.high_endpoint.c[i]) << 1) | results.pbits[0]) << 1;
        high |= (high >> 7);

        p.c[i] = @intCast((low * (64 - tables.weights3[MODE1_OPTIMAL_INDEX]) + high * tables.weights3[MODE1_OPTIMAL_INDEX] + 32) >> 6);
    }
    p.c[3] = 255;

    var total_err: u64 = 0;
    const w0 = params.weights[0];
    const w1 = params.weights[1];
    const w2 = params.weights[2];
    if (params.perceptual) {
        const endpoint = perceptualAxes(p);
        for (0..params.num_pixels) |i| {
            total_err += perceptualRgbError(endpoint, perceptualAxes(params.pixels[i]), w0, w1, w2);
        }
    } else {
        // The endpoint and the weights are the same for every texel.
        const c0: i32 = p.c[0];
        const c1: i32 = p.c[1];
        const c2: i32 = p.c[2];
        for (0..params.num_pixels) |i| {
            const dr: i32 = c0 - @as(i32, params.pixels[i].c[0]);
            const dg: i32 = c1 - @as(i32, params.pixels[i].c[1]);
            const db: i32 = c2 - @as(i32, params.pixels[i].c[2]);
            const dr2: u32 = @bitCast(dr * dr);
            const dg2: u32 = @bitCast(dg * dg);
            const db2: u32 = @bitCast(db * db);
            total_err += @as(u64, (w0 *% dr2) +% (w1 *% dg2) +% (w2 *% db2));
        }
    }

    results.best_overall_err = total_err;
    return total_err;
}

fn packMode7ToOneColor(
    params: *const CellParams,
    results: *CellResults,
    r: u32,
    g: u32,
    b: u32,
    a: u32,
    selectors: []u8,
    num_pixels: u32,
    pixels: []const ColorQuad,
) u64 {
    var best_err: u32 = std.math.maxInt(u32);
    var best_p: u32 = 0;

    for (0..4) |p| {
        const hi_p = p >> 1;
        const lo_p = p & 1;
        const err: u32 = @as(u32, g_bc7_mode_7_optimal_endpoints[r][hi_p][lo_p].err) +
            @as(u32, g_bc7_mode_7_optimal_endpoints[g][hi_p][lo_p].err) +
            @as(u32, g_bc7_mode_7_optimal_endpoints[b][hi_p][lo_p].err) +
            @as(u32, g_bc7_mode_7_optimal_endpoints[a][hi_p][lo_p].err);
        if (err < best_err) {
            best_err = err;
            best_p = @intCast(p);
            if (best_err == 0) break;
        }
    }

    const best_hi_p = best_p >> 1;
    const best_lo_p = best_p & 1;

    const er = &g_bc7_mode_7_optimal_endpoints[r][best_hi_p][best_lo_p];
    const eg = &g_bc7_mode_7_optimal_endpoints[g][best_hi_p][best_lo_p];
    const eb = &g_bc7_mode_7_optimal_endpoints[b][best_hi_p][best_lo_p];
    const ea = &g_bc7_mode_7_optimal_endpoints[a][best_hi_p][best_lo_p];

    results.low_endpoint = ColorQuad.set(er.lo, eg.lo, eb.lo, ea.lo);
    results.high_endpoint = ColorQuad.set(er.hi, eg.hi, eb.hi, ea.hi);
    results.pbits[0] = best_lo_p;
    results.pbits[1] = best_hi_p;

    for (0..num_pixels) |i| selectors[i] = @intCast(MODE7_OPTIMAL_INDEX);

    var p: ColorQuad = undefined;
    for (0..4) |i| {
        var low: u32 = (@as(u32, results.low_endpoint.c[i]) << 1) | results.pbits[0];
        var high: u32 = (@as(u32, results.high_endpoint.c[i]) << 1) | results.pbits[1];

        low = (low << 2) | (low >> 6);
        high = (high << 2) | (high >> 6);

        p.c[i] = @intCast((low * (64 - tables.weights2[MODE7_OPTIMAL_INDEX]) + high * tables.weights2[MODE7_OPTIMAL_INDEX] + 32) >> 6);
    }

    var total_err: u64 = 0;
    const w0 = params.weights[0];
    const w1 = params.weights[1];
    const w2 = params.weights[2];
    const w3 = params.weights[3];
    const a1: i32 = p.c[3];
    if (params.perceptual) {
        const endpoint = perceptualAxes(p);
        for (0..num_pixels) |i| {
            const da: i32 = a1 - @as(i32, pixels[i].c[3]);
            const da2: u32 = @bitCast(da * da);
            total_err += perceptualRgbError(endpoint, perceptualAxes(pixels[i]), w0, w1, w2) + @as(u64, w3 *% da2);
        }
    } else {
        const c0: i32 = p.c[0];
        const c1: i32 = p.c[1];
        const c2: i32 = p.c[2];
        for (0..num_pixels) |i| {
            const da: i32 = a1 - @as(i32, pixels[i].c[3]);
            const da2: u32 = @bitCast(da * da);
            const dr: i32 = c0 - @as(i32, pixels[i].c[0]);
            const dg: i32 = c1 - @as(i32, pixels[i].c[1]);
            const db: i32 = c2 - @as(i32, pixels[i].c[2]);
            const dr2: u32 = @bitCast(dr * dr);
            const dg2: u32 = @bitCast(dg * dg);
            const db2: u32 = @bitCast(db * db);
            total_err += @as(u64, (w0 *% dr2) +% (w1 *% dg2) +% (w2 *% db2)) + @as(u64, w3 *% da2);
        }
    }

    results.best_overall_err = total_err;
    return total_err;
}

fn evaluateSolution(
    low: ColorQuad,
    high: ColorQuad,
    pbits: [2]u32,
    params: *const CellParams,
    results: *CellResults,
    comp_params: *const Params,
    pixel_axes: ?[]const PerceptualAxes,
) u64 {
    var quant_min = low;
    var quant_max = high;

    if (params.has_pbits) {
        var min_pbit: u32 = undefined;
        var max_pbit: u32 = undefined;
        if (params.endpoints_share_pbit) {
            max_pbit = pbits[0];
            min_pbit = pbits[0];
        } else {
            min_pbit = pbits[0];
            max_pbit = pbits[1];
        }

        quant_min.c[0] = @intCast((@as(u32, low.c[0]) << 1) | min_pbit);
        quant_min.c[1] = @intCast((@as(u32, low.c[1]) << 1) | min_pbit);
        quant_min.c[2] = @intCast((@as(u32, low.c[2]) << 1) | min_pbit);
        quant_min.c[3] = @intCast((@as(u32, low.c[3]) << 1) | min_pbit);

        quant_max.c[0] = @intCast((@as(u32, high.c[0]) << 1) | max_pbit);
        quant_max.c[1] = @intCast((@as(u32, high.c[1]) << 1) | max_pbit);
        quant_max.c[2] = @intCast((@as(u32, high.c[2]) << 1) | max_pbit);
        quant_max.c[3] = @intCast((@as(u32, high.c[3]) << 1) | max_pbit);
    }

    const actual_min = scaleColor(quant_min, params);
    const actual_max = scaleColor(quant_max, params);

    const n_sel = params.num_selector_weights;

    var weighted: [16]ColorQuad = @splat(actual_min);
    weighted[0] = actual_min;
    weighted[n_sel - 1] = actual_max;

    const nc: u32 = if (params.has_alpha) 4 else 3;
    for (1..n_sel - 1) |i| {
        for (0..nc) |j| {
            weighted[i].c[j] = @intCast((@as(u32, actual_min.c[j]) * (64 - params.selector_weights[i]) + @as(u32, actual_max.c[j]) * params.selector_weights[i] + 32) >> 6);
        }
    }

    const lr: i32 = actual_min.c[0];
    const lg: i32 = actual_min.c[1];
    const lb: i32 = actual_min.c[2];
    const dr: i32 = @as(i32, actual_max.c[0]) - lr;
    const dg: i32 = @as(i32, actual_max.c[1]) - lg;
    const db: i32 = @as(i32, actual_max.c[2]) - lb;

    var total_err: u64 = 0;

    if (comp_params.force_selectors) {
        for (0..params.num_pixels) |i| {
            const best_sel: u32 = comp_params.selectors[i];

            const best_err: u64 = if (params.has_alpha)
                computeColorDistanceRgba(weighted[best_sel], params.pixels[i], params.perceptual, &params.weights)
            else
                computeColorDistanceRgb(weighted[best_sel], params.pixels[i], params.perceptual, &params.weights);

            total_err += best_err;
            results.selectors_temp[i] = @intCast(best_sel);
        }
    } else if (!params.perceptual) {
        if (params.has_alpha) {
            const la: i32 = actual_min.c[3];
            const da: i32 = @as(i32, actual_max.c[3]) - la;

            const int_sum: i32 = sqi(dr) + sqi(dg) + sqi(db) + sqi(da);
            const f: f32 = toF(n_sel) / (toF(int_sum) + 0.00000125);

            for (0..params.num_pixels) |i| {
                const p = params.pixels[i].c;
                const r: i32 = p[0];
                const g: i32 = p[1];
                const b: i32 = p[2];
                const a: i32 = p[3];

                const inner: f32 = toF((r - lr) * dr + (g - lg) * dg + (b - lb) * db + (a - la) * da);
                var best_sel: i32 = @intFromFloat(inner * f + 0.5);
                best_sel = clampi(best_sel, 1, @intCast(n_sel - 1));

                const err0 = computeColorDistanceRgba(weighted[@intCast(best_sel - 1)], params.pixels[i], false, &params.weights);
                var err1 = computeColorDistanceRgba(weighted[@intCast(best_sel)], params.pixels[i], false, &params.weights);

                if (err1 > err0) {
                    err1 = err0;
                    best_sel -= 1;
                }
                total_err += err1;

                results.selectors_temp[i] = @intCast(best_sel);
            }
        } else {
            const int_sum: i32 = sqi(dr) + sqi(dg) + sqi(db);
            const f: f32 = toF(n_sel) / (toF(int_sum) + 0.00000125);

            for (0..params.num_pixels) |i| {
                const p = params.pixels[i].c;
                const r: i32 = p[0];
                const g: i32 = p[1];
                const b: i32 = p[2];

                var sel: i32 = @intFromFloat(toF((r - lr) * dr + (g - lg) * dg + (b - lb) * db) * f + 0.5);
                sel = clampi(sel, 1, @intCast(n_sel - 1));

                const err0 = computeColorDistanceRgb(weighted[@intCast(sel - 1)], params.pixels[i], false, &params.weights);
                const err1 = computeColorDistanceRgb(weighted[@intCast(sel)], params.pixels[i], false, &params.weights);

                var best_sel = sel;
                var best_err = err1;
                if (err0 < best_err) {
                    best_err = err0;
                    best_sel = sel - 1;
                }

                total_err += best_err;
                results.selectors_temp[i] = @intCast(best_sel);
            }
        }
    } else {
        // Each palette colour's luma and chroma are fixed for this endpoint
        // pair. Each texel's were built once for the cell: every pair scores
        // the same texels.
        var palette: [16]PerceptualAxes = undefined;
        for (0..n_sel) |j| palette[j] = perceptualAxes(weighted[j]);
        const w0 = params.weights[0];
        const w1 = params.weights[1];
        const w2 = params.weights[2];
        const w3 = params.weights[3];

        for (0..params.num_pixels) |i| {
            const pixel = params.pixels[i];
            const axes = pixel_axes.?[i];
            var best_err: u64 = std.math.maxInt(u64);
            var best_sel: u32 = 0;

            for (0..n_sel) |j| {
                var err = perceptualRgbError(palette[j], axes, w0, w1, w2);
                if (params.has_alpha) {
                    const da: i32 = @as(i32, weighted[j].c[3]) - @as(i32, pixel.c[3]);
                    const da2: u32 = @bitCast(da * da);
                    err += @as(u64, w3 *% da2);
                }
                if (err < best_err) {
                    best_err = err;
                    best_sel = @intCast(j);
                }
            }

            total_err += best_err;
            results.selectors_temp[i] = @intCast(best_sel);
        }
    }

    if (total_err < results.best_overall_err) {
        results.best_overall_err = total_err;
        results.low_endpoint = low;
        results.high_endpoint = high;
        results.pbits[0] = pbits[0];
        results.pbits[1] = pbits[1];
        @memcpy(results.selectors[0..params.num_pixels], results.selectors_temp[0..params.num_pixels]);
    }

    return total_err;
}

fn fixDegenerateEndpoints(
    mode: u32,
    min_color: *ColorQuad,
    max_color: *ColorQuad,
    xl: *const Vec4F,
    xh: *const Vec4F,
    iscale: u32,
    comp_params: *const Params,
) void {
    if (mode == 1 or (mode == 6 and comp_params.quant_mode6_endpoints)) {
        for (0..3) |i| {
            if (min_color.c[i] == max_color.c[i]) {
                if (@abs(xl.c[i] - xh.c[i]) > 0.0) {
                    if (@as(u32, min_color.c[i]) > (iscale >> 1)) {
                        if (min_color.c[i] > 0) {
                            min_color.c[i] -= 1;
                        } else if (@as(u32, max_color.c[i]) < iscale) {
                            max_color.c[i] += 1;
                        }
                    } else {
                        if (@as(u32, max_color.c[i]) < iscale) {
                            max_color.c[i] += 1;
                        } else if (min_color.c[i] > 0) {
                            min_color.c[i] -= 1;
                        }
                    }
                }
            }
        }
    }
}

fn findOptimalSolution(
    mode: u32,
    xl_in: Vec4F,
    xh_in: Vec4F,
    params: *const CellParams,
    results: *CellResults,
    comp_params: *const Params,
    pixel_axes: ?[]const PerceptualAxes,
) u64 {
    var xl = xl_in;
    var xh = xh_in;
    vec4FSaturateInPlace(&xl);
    vec4FSaturateInPlace(&xh);

    if (params.has_pbits) {
        const iscalep: i32 = (@as(i32, 1) << @intCast(params.comp_bits + 1)) - 1;
        const scalep: f32 = toF(iscalep);

        const total_comps: u32 = if (params.has_alpha) 4 else 3;

        var best_pbits: [2]u32 = undefined;
        var best_min: ColorQuad = undefined;
        var best_max: ColorQuad = undefined;

        if (!params.endpoints_share_pbit) {
            if (params.comp_bits == 7 and comp_params.quant_mode6_endpoints) {
                best_pbits[0] = 0;
                best_min.c[0] = g_mode6_reduced_quant[@intFromFloat(xl.c[0] * 2047.0 + 0.5)][0];
                best_min.c[1] = g_mode6_reduced_quant[@intFromFloat(xl.c[1] * 2047.0 + 0.5)][0];
                best_min.c[2] = g_mode6_reduced_quant[@intFromFloat(xl.c[2] * 2047.0 + 0.5)][0];
                best_min.c[3] = g_mode6_reduced_quant[@intFromFloat(xl.c[3] * 2047.0 + 0.5)][0];

                best_pbits[1] = 1;
                best_max.c[0] = g_mode6_reduced_quant[@intFromFloat(xh.c[0] * 2047.0 + 0.5)][1];
                best_max.c[1] = g_mode6_reduced_quant[@intFromFloat(xh.c[1] * 2047.0 + 0.5)][1];
                best_max.c[2] = g_mode6_reduced_quant[@intFromFloat(xh.c[2] * 2047.0 + 0.5)][1];
                best_max.c[3] = g_mode6_reduced_quant[@intFromFloat(xh.c[3] * 2047.0 + 0.5)][1];
            } else {
                var best_err0: f32 = 1e+9;
                var best_err1: f32 = 1e+9;

                for (0..2) |pi| {
                    const p: i32 = @intCast(pi);
                    const pf: f32 = toF(p);
                    var x_min: ColorQuad = undefined;
                    var x_max: ColorQuad = undefined;

                    if (params.comp_bits == 5) {
                        for (0..4) |c| {
                            var vl: i32 = @intFromFloat(xl.c[c] * 31.0);
                            vl += @intFromBool(xl.c[c] > g_mode7_rgba_midpoints[@intCast(vl)][pi]);
                            x_min.c[c] = @intCast(clampi(vl * 2 + p, p, 63 - 1 + p));

                            var vh: i32 = @intFromFloat(xh.c[c] * 31.0);
                            vh += @intFromBool(xh.c[c] > g_mode7_rgba_midpoints[@intCast(vh)][pi]);
                            x_max.c[c] = @intCast(clampi(vh * 2 + p, p, 63 - 1 + p));
                        }
                    } else {
                        for (0..4) |c| {
                            x_min.c[c] = @intCast(clampi(@as(i32, @intFromFloat((xl.c[c] * scalep - pf) / 2.0 + 0.5)) * 2 + p, p, iscalep - 1 + p));
                            x_max.c[c] = @intCast(clampi(@as(i32, @intFromFloat((xh.c[c] * scalep - pf) / 2.0 + 0.5)) * 2 + p, p, iscalep - 1 + p));
                        }
                    }

                    const scaled_low = scaleColor(x_min, params);
                    const scaled_high = scaleColor(x_max, params);

                    var err0: f32 = 0.0;
                    var err1: f32 = 0.0;
                    for (0..total_comps) |i| {
                        err0 += sqf(toF(scaled_low.c[i]) - xl.c[i] * 255.0);
                        err1 += sqf(toF(scaled_high.c[i]) - xh.c[i] * 255.0);
                    }

                    if (p == 1) {
                        const pbit1 = neutralWeight(comp_params.pbit1_weight);
                        err0 *= pbit1;
                        err1 *= pbit1;
                    }

                    if (err0 < best_err0) {
                        best_err0 = err0;
                        best_pbits[0] = @intCast(p);
                        best_min.c[0] = x_min.c[0] >> 1;
                        best_min.c[1] = x_min.c[1] >> 1;
                        best_min.c[2] = x_min.c[2] >> 1;
                        best_min.c[3] = x_min.c[3] >> 1;
                    }

                    if (err1 < best_err1) {
                        best_err1 = err1;
                        best_pbits[1] = @intCast(p);
                        best_max.c[0] = x_max.c[0] >> 1;
                        best_max.c[1] = x_max.c[1] >> 1;
                        best_max.c[2] = x_max.c[2] >> 1;
                        best_max.c[3] = x_max.c[3] >> 1;
                    }
                }
            }
        } else {
            if (mode == 1 and comp_params.bias_mode1_pbits) {
                var x: f32 = 0.0;
                for (0..3) |c| x = @max(@max(x, xl.c[c]), xh.c[c]);

                var p: i32 = 0;
                const threshold: f32 = 253.0 / 255.0;
                if (x > threshold) p = 1;

                var x_min: ColorQuad = undefined;
                var x_max: ColorQuad = undefined;
                for (0..4) |c| {
                    var vl: i32 = @intFromFloat(xl.c[c] * 63.0);
                    vl += @intFromBool(xl.c[c] > g_mode1_rgba_midpoints[@intCast(vl)][@intCast(p)]);
                    x_min.c[c] = @intCast(clampi(vl * 2 + p, p, 127 - 1 + p));

                    var vh: i32 = @intFromFloat(xh.c[c] * 63.0);
                    vh += @intFromBool(xh.c[c] > g_mode1_rgba_midpoints[@intCast(vh)][@intCast(p)]);
                    x_max.c[c] = @intCast(clampi(vh * 2 + p, p, 127 - 1 + p));
                }

                best_pbits[0] = @intCast(p);
                best_pbits[1] = @intCast(p);
                for (0..4) |j| {
                    best_min.c[j] = x_min.c[j] >> 1;
                    best_max.c[j] = x_max.c[j] >> 1;
                }
            } else {
                var best_err: f32 = 1e+9;

                for (0..2) |pi| {
                    const p: i32 = @intCast(pi);
                    const pf: f32 = toF(p);
                    var x_min: ColorQuad = undefined;
                    var x_max: ColorQuad = undefined;
                    if (params.comp_bits == 6) {
                        for (0..4) |c| {
                            var vl: i32 = @intFromFloat(xl.c[c] * 63.0);
                            vl += @intFromBool(xl.c[c] > g_mode1_rgba_midpoints[@intCast(vl)][pi]);
                            x_min.c[c] = @intCast(clampi(vl * 2 + p, p, 127 - 1 + p));

                            var vh: i32 = @intFromFloat(xh.c[c] * 63.0);
                            vh += @intFromBool(xh.c[c] > g_mode1_rgba_midpoints[@intCast(vh)][pi]);
                            x_max.c[c] = @intCast(clampi(vh * 2 + p, p, 127 - 1 + p));
                        }
                    } else {
                        for (0..4) |c| {
                            x_min.c[c] = @intCast(clampi(@as(i32, @intFromFloat((xl.c[c] * scalep - pf) / 2.0 + 0.5)) * 2 + p, p, iscalep - 1 + p));
                            x_max.c[c] = @intCast(clampi(@as(i32, @intFromFloat((xh.c[c] * scalep - pf) / 2.0 + 0.5)) * 2 + p, p, iscalep - 1 + p));
                        }
                    }

                    const scaled_low = scaleColor(x_min, params);
                    const scaled_high = scaleColor(x_max, params);

                    var err: f32 = 0.0;
                    for (0..total_comps) |i| {
                        err += sqf((toF(scaled_low.c[i]) / 255.0) - xl.c[i]) + sqf((toF(scaled_high.c[i]) / 255.0) - xh.c[i]);
                    }

                    if (p == 1) err *= neutralWeight(comp_params.pbit1_weight);

                    if (err < best_err) {
                        best_err = err;
                        best_pbits[0] = @intCast(p);
                        best_pbits[1] = @intCast(p);
                        for (0..4) |j| {
                            best_min.c[j] = x_min.c[j] >> 1;
                            best_max.c[j] = x_max.c[j] >> 1;
                        }
                    }
                }
            }
        }

        fixDegenerateEndpoints(mode, &best_min, &best_max, &xl, &xh, @intCast(iscalep >> 1), comp_params);

        if (results.best_overall_err == std.math.maxInt(u64) or
            ColorQuad.notEquals(best_min, results.low_endpoint) or
            ColorQuad.notEquals(best_max, results.high_endpoint) or
            best_pbits[0] != results.pbits[0] or
            best_pbits[1] != results.pbits[1])
        {
            _ = evaluateSolution(best_min, best_max, best_pbits, params, results, comp_params, pixel_axes);
        }
    } else {
        const iscale: i32 = (@as(i32, 1) << @intCast(params.comp_bits)) - 1;
        const scale: f32 = toF(iscale);

        var trial_min: ColorQuad = undefined;
        var trial_max: ColorQuad = undefined;
        if (params.comp_bits == 7) {
            for (0..4) |c| {
                var vl: i32 = @intFromFloat(xl.c[c] * 127.0);
                vl += @intFromBool(xl.c[c] > g_mode5_rgba_midpoints[@intCast(vl)]);
                trial_min.c[c] = @intCast(clampi(vl, 0, 127));

                var vh: i32 = @intFromFloat(xh.c[c] * 127.0);
                vh += @intFromBool(xh.c[c] > g_mode5_rgba_midpoints[@intCast(vh)]);
                trial_max.c[c] = @intCast(clampi(vh, 0, 127));
            }
        } else {
            trial_min = ColorQuad.setClamped(
                @intFromFloat(xl.c[0] * scale + 0.5),
                @intFromFloat(xl.c[1] * scale + 0.5),
                @intFromFloat(xl.c[2] * scale + 0.5),
                @intFromFloat(xl.c[3] * scale + 0.5),
            );
            trial_max = ColorQuad.setClamped(
                @intFromFloat(xh.c[0] * scale + 0.5),
                @intFromFloat(xh.c[1] * scale + 0.5),
                @intFromFloat(xh.c[2] * scale + 0.5),
                @intFromFloat(xh.c[3] * scale + 0.5),
            );
        }

        fixDegenerateEndpoints(mode, &trial_min, &trial_max, &xl, &xh, @intCast(iscale), comp_params);

        if (results.best_overall_err == std.math.maxInt(u64) or
            ColorQuad.notEquals(trial_min, results.low_endpoint) or
            ColorQuad.notEquals(trial_max, results.high_endpoint))
        {
            _ = evaluateSolution(trial_min, trial_max, results.pbits, params, results, comp_params, pixel_axes);
        }
    }

    return results.best_overall_err;
}

fn colorCellCompression(
    mode: u32,
    params: *const CellParams,
    results: *CellResults,
    comp_params: *const Params,
) u64 {
    results.best_overall_err = std.math.maxInt(u64);

    // If the partition's colours are all the same, pack them as one colour.
    if (mode == 1) {
        const cr = params.pixels[0].c[0];
        const cg = params.pixels[0].c[1];
        const cb = params.pixels[0].c[2];

        var all_same = true;
        for (1..@as(usize, params.num_pixels)) |i| {
            if (cr != params.pixels[i].c[0] or cg != params.pixels[i].c[1] or cb != params.pixels[i].c[2]) {
                all_same = false;
                break;
            }
        }

        if (all_same) return packMode1ToOneColor(params, results, cr, cg, cb, results.selectors);
    } else if (mode == 7) {
        const cr = params.pixels[0].c[0];
        const cg = params.pixels[0].c[1];
        const cb = params.pixels[0].c[2];
        const ca = params.pixels[0].c[3];

        var all_same = true;
        for (1..@as(usize, params.num_pixels)) |i| {
            if (cr != params.pixels[i].c[0] or cg != params.pixels[i].c[1] or cb != params.pixels[i].c[2] or ca != params.pixels[i].c[3]) {
                all_same = false;
                break;
            }
        }

        if (all_same) return packMode7ToOneColor(params, results, cr, cg, cb, ca, results.selectors, params.num_pixels, params.pixels);
    }

    // Luma and chroma of the cell's texels. Every endpoint pair below scores
    // these same texels, so the products are not repeated per pair.
    var pixel_axes_store: [16]PerceptualAxes = undefined;
    const pixel_axes: ?[]const PerceptualAxes = if (params.perceptual) blk: {
        for (0..params.num_pixels) |i| pixel_axes_store[i] = perceptualAxes(params.pixels[i]);
        break :blk pixel_axes_store[0..params.num_pixels];
    } else null;

    // Compute the partition's mean colour and principal axis.
    var mean_color = vec4FSetScalar(0.0);
    for (0..@as(usize, params.num_pixels)) |i| {
        mean_color = vec4FAdd(mean_color, vec4FFromColor(params.pixels[i]));
    }

    const nf: f32 = toF(params.num_pixels);
    const mean_color_scaled = vec4FMul(mean_color, 1.0 / nf);
    var mean = vec4FMul(mean_color, 1.0 / (nf * 255.0));
    vec4FSaturateInPlace(&mean);

    var axis: Vec4F = undefined;
    if (params.has_alpha) {
        // Incremental PCA for RGBA.
        axis = vec4FSetScalar(0.0);
        for (0..@as(usize, params.num_pixels)) |i| {
            var color = vec4FFromColor(params.pixels[i]);
            color = vec4FSub(color, mean_color_scaled);
            const a = vec4FMul(color, color.c[0]);
            const b = vec4FMul(color, color.c[1]);
            const c = vec4FMul(color, color.c[2]);
            const d = vec4FMul(color, color.c[3]);
            var n = if (i != 0) axis else color;
            vec4FNormalizeInPlace(&n);
            axis.c[0] += vec4FDot(a, n);
            axis.c[1] += vec4FDot(b, n);
            axis.c[2] += vec4FDot(c, n);
            axis.c[3] += vec4FDot(d, n);
        }
        vec4FNormalizeInPlace(&axis);
    } else {
        // Covariance for RGB; it needs no per-pixel normalisation.
        var cov: [6]f32 = .{ 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };

        for (0..@as(usize, params.num_pixels)) |i| {
            const p = params.pixels[i].c;
            const r = toF(p[0]) - mean_color_scaled.c[0];
            const g = toF(p[1]) - mean_color_scaled.c[1];
            const b = toF(p[2]) - mean_color_scaled.c[2];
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

            var m = @max(@max(@abs(r), @abs(g)), @abs(b));
            if (m > 1e-10) {
                m = 1.0 / m;
                r *= m;
                g *= m;
                b *= m;
            }

            vfr = r;
            vfg = g;
            vfb = b;
        }

        var len = vfr * vfr + vfg * vfg + vfb * vfb;
        if (len < 1e-10) {
            axis = vec4FSetScalar(0.0);
        } else {
            len = 1.0 / @sqrt(len);
            vfr *= len;
            vfg *= len;
            vfb *= len;
            axis = .{ .c = .{ vfr, vfg, vfb, 0.0 } };
        }
    }

    if (vec4FDot(axis, axis) < 0.5) {
        if (params.perceptual) {
            axis = .{ .c = .{ 0.213, 0.715, 0.072, if (params.has_alpha) 0.715 else 0.0 } };
        } else {
            axis = .{ .c = .{ 1.0, 1.0, 1.0, if (params.has_alpha) 1.0 else 0.0 } };
        }
        vec4FNormalizeInPlace(&axis);
    }

    var l: f32 = 1e+9;
    var h: f32 = -1e+9;

    for (0..@as(usize, params.num_pixels)) |i| {
        const color = vec4FFromColor(params.pixels[i]);
        const q = vec4FSub(color, mean_color_scaled);
        const d = vec4FDot(q, axis);
        l = @min(l, d);
        h = @max(h, d);
    }

    l *= 1.0 / 255.0;
    h *= 1.0 / 255.0;

    const b0 = vec4FMul(axis, l);
    const b1 = vec4FMul(axis, h);
    const c0 = vec4FAdd(mean, b0);
    const c1 = vec4FAdd(mean, b1);
    var min_color = vec4FSaturate(c0);
    var max_color = vec4FSaturate(c1);

    const white = vec4FSetScalar(1.0);
    if (vec4FDot(min_color, white) > vec4FDot(max_color, white)) {
        const temp = min_color;
        min_color = max_color;
        max_color = temp;
    }

    // First find a solution using the block's PCA.
    if (findOptimalSolution(mode, min_color, max_color, params, results, comp_params, pixel_axes) == 0) return 0;

    if (comp_params.try_least_squares) {
        // Refine with the optimal endpoints for the current selectors.
        var xl = vec4FSetScalar(0.0);
        var xh = vec4FSetScalar(0.0);
        if (params.has_alpha) {
            computeLeastSquaresEndpointsRgba(params.num_pixels, results.selectors, params.selector_weightsx, &xl, &xh, params.pixels);
        } else {
            computeLeastSquaresEndpointsRgb(params.num_pixels, results.selectors, params.selector_weightsx, &xl, &xh, params.pixels);
        }

        xl = vec4FMul(xl, 1.0 / 255.0);
        xh = vec4FMul(xh, 1.0 / 255.0);

        if (findOptimalSolution(mode, xl, xh, params, results, comp_params, pixel_axes) == 0) return 0;
    }

    if (comp_params.uber_level > 0) {
        var selectors_temp: [16]u8 = undefined;
        var selectors_temp1: [16]u8 = undefined;
        @memcpy(selectors_temp[0..params.num_pixels], results.selectors[0..params.num_pixels]);

        const max_selector: i32 = @intCast(params.num_selector_weights - 1);

        var min_sel: u32 = 16;
        var max_sel: u32 = 0;
        for (0..@as(usize, params.num_pixels)) |i| {
            const sel = selectors_temp[i];
            min_sel = @min(min_sel, sel);
            max_sel = @max(max_sel, sel);
        }

        for (0..@as(usize, params.num_pixels)) |i| {
            var sel: u32 = selectors_temp[i];
            if (sel == min_sel and sel < (params.num_selector_weights - 1)) sel += 1;
            selectors_temp1[i] = @intCast(sel);
        }

        var xl = vec4FSetScalar(0.0);
        var xh = vec4FSetScalar(0.0);
        if (params.has_alpha) {
            computeLeastSquaresEndpointsRgba(params.num_pixels, &selectors_temp1, params.selector_weightsx, &xl, &xh, params.pixels);
        } else {
            computeLeastSquaresEndpointsRgb(params.num_pixels, &selectors_temp1, params.selector_weightsx, &xl, &xh, params.pixels);
        }

        xl = vec4FMul(xl, 1.0 / 255.0);
        xh = vec4FMul(xh, 1.0 / 255.0);

        if (findOptimalSolution(mode, xl, xh, params, results, comp_params, pixel_axes) == 0) return 0;

        for (0..@as(usize, params.num_pixels)) |i| {
            var sel: u32 = selectors_temp[i];
            if (sel == max_sel and sel > 0) sel -= 1;
            selectors_temp1[i] = @intCast(sel);
        }

        if (params.has_alpha) {
            computeLeastSquaresEndpointsRgba(params.num_pixels, &selectors_temp1, params.selector_weightsx, &xl, &xh, params.pixels);
        } else {
            computeLeastSquaresEndpointsRgb(params.num_pixels, &selectors_temp1, params.selector_weightsx, &xl, &xh, params.pixels);
        }

        xl = vec4FMul(xl, 1.0 / 255.0);
        xh = vec4FMul(xh, 1.0 / 255.0);

        if (findOptimalSolution(mode, xl, xh, params, results, comp_params, pixel_axes) == 0) return 0;

        for (0..@as(usize, params.num_pixels)) |i| {
            var sel: u32 = selectors_temp[i];
            if (sel == min_sel and sel < (params.num_selector_weights - 1)) {
                sel += 1;
            } else if (sel == max_sel and sel > 0) {
                sel -= 1;
            }
            selectors_temp1[i] = @intCast(sel);
        }

        if (params.has_alpha) {
            computeLeastSquaresEndpointsRgba(params.num_pixels, &selectors_temp1, params.selector_weightsx, &xl, &xh, params.pixels);
        } else {
            computeLeastSquaresEndpointsRgb(params.num_pixels, &selectors_temp1, params.selector_weightsx, &xl, &xh, params.pixels);
        }

        xl = vec4FMul(xl, 1.0 / 255.0);
        xh = vec4FMul(xh, 1.0 / 255.0);

        if (findOptimalSolution(mode, xl, xh, params, results, comp_params, pixel_axes) == 0) return 0;

        // Uber level 2+ tries scaling the selectors in one direction or another.
        const uber_err_thresh: u64 = (@as(u64, params.num_pixels) * 56) >> 4;
        if (comp_params.uber_level >= 2 and results.best_overall_err > uber_err_thresh) {
            // Upstream extends the selector-scan window with the uber level and
            // casts it to int; above MAX_UBER_LEVEL that cast is undefined and
            // the window becomes unbounded, so the documented maximum is used.
            const q: i32 = if (comp_params.uber_level >= 4)
                @intCast(@min(comp_params.uber_level - 2, MAX_UBER_LEVEL - 2))
            else
                1;
            const max_f = toF(max_selector);
            var ly: i32 = -q;
            while (ly <= 1) : (ly += 1) {
                const ly_f = toF(ly);
                var hy: i32 = max_selector - 1;
                while (hy <= (max_selector + q)) : (hy += 1) {
                    if (ly == 0 and hy == max_selector) continue;

                    // The scale depends only on the window, not on the texel.
                    const denom = toF(hy) - ly_f;
                    for (0..@as(usize, params.num_pixels)) |i| {
                        const mapped = max_f * (toF(selectors_temp[i]) - ly_f) / denom + 0.5;
                        selectors_temp1[i] = @intFromFloat(clampf(@floor(mapped), 0.0, max_f));
                    }

                    xl = vec4FSetScalar(0.0);
                    xh = vec4FSetScalar(0.0);
                    if (params.has_alpha) {
                        computeLeastSquaresEndpointsRgba(params.num_pixels, &selectors_temp1, params.selector_weightsx, &xl, &xh, params.pixels);
                    } else {
                        computeLeastSquaresEndpointsRgb(params.num_pixels, &selectors_temp1, params.selector_weightsx, &xl, &xh, params.pixels);
                    }

                    xl = vec4FMul(xl, 1.0 / 255.0);
                    xh = vec4FMul(xh, 1.0 / 255.0);

                    if (findOptimalSolution(mode, xl, xh, params, results, comp_params, pixel_axes) == 0) return 0;
                }
            }
        }
    }

    if (mode == 1) {
        // Try encoding the partition as one colour, at the block mean.
        var avg_results = results.*;
        const r: u32 = @intFromFloat(0.5 + mean.c[0] * 255.0);
        const g: u32 = @intFromFloat(0.5 + mean.c[1] * 255.0);
        const b: u32 = @intFromFloat(0.5 + mean.c[2] * 255.0);
        const avg_err = packMode1ToOneColor(params, &avg_results, r, g, b, results.selectors_temp);
        if (avg_err < results.best_overall_err) {
            results.* = avg_results;
            @memcpy(results.selectors[0..params.num_pixels], results.selectors_temp[0..params.num_pixels]);
            results.best_overall_err = avg_err;
        }
    } else if (mode == 7) {
        var avg_results = results.*;
        const r: u32 = @intFromFloat(0.5 + mean.c[0] * 255.0);
        const g: u32 = @intFromFloat(0.5 + mean.c[1] * 255.0);
        const b: u32 = @intFromFloat(0.5 + mean.c[2] * 255.0);
        const a: u32 = @intFromFloat(0.5 + mean.c[3] * 255.0);
        const avg_err = packMode7ToOneColor(params, &avg_results, r, g, b, a, results.selectors_temp, params.num_pixels, params.pixels);
        if (avg_err < results.best_overall_err) {
            results.* = avg_results;
            @memcpy(results.selectors[0..params.num_pixels], results.selectors_temp[0..params.num_pixels]);
            results.best_overall_err = avg_err;
        }
    }

    return results.best_overall_err;
}

fn colorCellCompressionEstMode1(
    num_pixels: u32,
    pixels: []const ColorQuad,
    perceptual: bool,
    pweights: *const [4]u32,
    best_err_so_far: u64,
) u64 {
    // RGB bounds, as an approximation of the block's principal axis.
    var lr: u32 = 255;
    var lg: u32 = 255;
    var lb: u32 = 255;
    var hr: u32 = 0;
    var hg: u32 = 0;
    var hb: u32 = 0;
    for (0..@as(usize, num_pixels)) |i| {
        const p = pixels[i].c;
        if (p[0] < lr) lr = p[0];
        if (p[1] < lg) lg = p[1];
        if (p[2] < lb) lb = p[2];
        if (p[0] > hr) hr = p[0];
        if (p[1] > hg) hg = p[1];
        if (p[2] > hb) hb = p[2];
    }

    const low_color = ColorQuad.set(@intCast(lr), @intCast(lg), @intCast(lb), 0);
    const high_color = ColorQuad.set(@intCast(hr), @intCast(hg), @intCast(hb), 0);

    // Endpoints at the bbox diagonals, colours interpolated between them.
    const n = 8;
    var weighted: [8]ColorQuad = @splat(.{ .c = .{ 0, 0, 0, 0 } });

    weighted[0] = low_color;
    weighted[n - 1] = high_color;
    for (1..n - 1) |i| {
        weighted[i].c[0] = @intCast((@as(u32, low_color.c[0]) * (64 - tables.weights3[i]) + @as(u32, high_color.c[0]) * tables.weights3[i] + 32) >> 6);
        weighted[i].c[1] = @intCast((@as(u32, low_color.c[1]) * (64 - tables.weights3[i]) + @as(u32, high_color.c[1]) * tables.weights3[i] + 32) >> 6);
        weighted[i].c[2] = @intCast((@as(u32, low_color.c[2]) * (64 - tables.weights3[i]) + @as(u32, high_color.c[2]) * tables.weights3[i] + 32) >> 6);
    }

    const ar: i32 = @as(i32, high_color.c[0]) - @as(i32, low_color.c[0]);
    const ag: i32 = @as(i32, high_color.c[1]) - @as(i32, low_color.c[1]);
    const ab: i32 = @as(i32, high_color.c[2]) - @as(i32, low_color.c[2]);

    var dots: [8]i32 = undefined;
    for (0..n) |i| {
        dots[i] = @as(i32, weighted[i].c[0]) * ar + @as(i32, weighted[i].c[1]) * ag + @as(i32, weighted[i].c[2]) * ab;
    }

    var thresh: [n - 1]i32 = undefined;
    for (0..n - 1) |i| {
        thresh[i] = (dots[i] + dots[i + 1] + 1) >> 1;
    }

    var total_err: u64 = 0;
    if (perceptual) {
        var l1: [8]i32 = undefined;
        var cr1: [8]i32 = undefined;
        var cb1: [8]i32 = undefined;
        for (0..8) |j| {
            const e1 = weighted[j];
            l1[j] = @as(i32, e1.c[0]) * 109 + @as(i32, e1.c[1]) * 366 + @as(i32, e1.c[2]) * 37;
            cr1[j] = (@as(i32, e1.c[0]) << 9) - l1[j];
            cb1[j] = (@as(i32, e1.c[2]) << 9) - l1[j];
        }

        for (0..@as(usize, num_pixels)) |i| {
            const p = pixels[i].c;
            const d = ar * @as(i32, p[0]) + ag * @as(i32, p[1]) + ab * @as(i32, p[2]);

            var s: usize = 0;
            if (d >= thresh[6]) {
                s = 7;
            } else if (d >= thresh[5]) {
                s = 6;
            } else if (d >= thresh[4]) {
                s = 5;
            } else if (d >= thresh[3]) {
                s = 4;
            } else if (d >= thresh[2]) {
                s = 3;
            } else if (d >= thresh[1]) {
                s = 2;
            } else if (d >= thresh[0]) {
                s = 1;
            }

            const l2: i32 = @as(i32, p[0]) * 109 + @as(i32, p[1]) * 366 + @as(i32, p[2]) * 37;
            const cr2: i32 = (@as(i32, p[0]) << 9) - l2;
            const cb2: i32 = (@as(i32, p[2]) << 9) - l2;

            const dl = (l1[s] - l2) >> 8;
            const dcr = (cr1[s] - cr2) >> 8;
            const dcb = (cb1[s] - cb2) >> 8;

            const dl_u: u32 = @bitCast(dl);
            const dcr_u: u32 = @bitCast(dcr);
            const dcb_u: u32 = @bitCast(dcb);
            const ie: u32 = (pweights[0] *% dl_u *% dl_u) +% (pweights[1] *% dcr_u *% dcr_u) +% (pweights[2] *% dcb_u *% dcb_u);

            // Upstream accumulates this sign-extended error in a uint64_t,
            // so the addition is modular; a checked add would trap on the
            // negative terms it encodes.
            total_err +%= signExtendU64(@bitCast(ie));
            if (total_err > best_err_so_far) break;
        }
    } else {
        for (0..@as(usize, num_pixels)) |i| {
            const p = pixels[i].c;
            const d = ar * @as(i32, p[0]) + ag * @as(i32, p[1]) + ab * @as(i32, p[2]);

            var s: usize = 0;
            if (d >= thresh[6]) {
                s = 7;
            } else if (d >= thresh[5]) {
                s = 6;
            } else if (d >= thresh[4]) {
                s = 5;
            } else if (d >= thresh[3]) {
                s = 4;
            } else if (d >= thresh[2]) {
                s = 3;
            } else if (d >= thresh[1]) {
                s = 2;
            } else if (d >= thresh[0]) {
                s = 1;
            }

            const e1 = weighted[s];
            const dr: i32 = @as(i32, e1.c[0]) - @as(i32, p[0]);
            const dg: i32 = @as(i32, e1.c[1]) - @as(i32, p[1]);
            const db: i32 = @as(i32, e1.c[2]) - @as(i32, p[2]);

            const dr_u: u32 = @bitCast(dr);
            const dg_u: u32 = @bitCast(dg);
            const db_u: u32 = @bitCast(db);
            total_err += @as(u64, (pweights[0] *% dr_u *% dr_u) +% (pweights[1] *% dg_u *% dg_u) +% (pweights[2] *% db_u *% db_u));
            if (total_err > best_err_so_far) break;
        }
    }

    return total_err;
}

fn colorCellCompressionEstMode7(
    num_pixels: u32,
    pixels: []const ColorQuad,
    perceptual: bool,
    pweights: *const [4]u32,
    best_err_so_far: u64,
) u64 {
    var lr: u32 = 255;
    var lg: u32 = 255;
    var lb: u32 = 255;
    var la: u32 = 255;
    var hr: u32 = 0;
    var hg: u32 = 0;
    var hb: u32 = 0;
    var ha: u32 = 0;
    for (0..@as(usize, num_pixels)) |i| {
        const p = pixels[i].c;
        if (p[0] < lr) lr = p[0];
        if (p[1] < lg) lg = p[1];
        if (p[2] < lb) lb = p[2];
        if (p[3] < la) la = p[3];

        if (p[0] > hr) hr = p[0];
        if (p[1] > hg) hg = p[1];
        if (p[2] > hb) hb = p[2];
        if (p[3] > ha) ha = p[3];
    }

    const low_color = ColorQuad.set(@intCast(lr), @intCast(lg), @intCast(lb), @intCast(la));
    const high_color = ColorQuad.set(@intCast(hr), @intCast(hg), @intCast(hb), @intCast(ha));

    const n = 4;
    var weighted: [4]ColorQuad = @splat(.{ .c = .{ 0, 0, 0, 0 } });

    weighted[0] = low_color;
    weighted[n - 1] = high_color;
    for (1..n - 1) |i| {
        weighted[i].c[0] = @intCast((@as(u32, low_color.c[0]) * (64 - tables.weights2[i]) + @as(u32, high_color.c[0]) * tables.weights2[i] + 32) >> 6);
        weighted[i].c[1] = @intCast((@as(u32, low_color.c[1]) * (64 - tables.weights2[i]) + @as(u32, high_color.c[1]) * tables.weights2[i] + 32) >> 6);
        weighted[i].c[2] = @intCast((@as(u32, low_color.c[2]) * (64 - tables.weights2[i]) + @as(u32, high_color.c[2]) * tables.weights2[i] + 32) >> 6);
        weighted[i].c[3] = @intCast((@as(u32, low_color.c[3]) * (64 - tables.weights2[i]) + @as(u32, high_color.c[3]) * tables.weights2[i] + 32) >> 6);
    }

    const ar: i32 = @as(i32, high_color.c[0]) - @as(i32, low_color.c[0]);
    const ag: i32 = @as(i32, high_color.c[1]) - @as(i32, low_color.c[1]);
    const ab: i32 = @as(i32, high_color.c[2]) - @as(i32, low_color.c[2]);
    const aa: i32 = @as(i32, high_color.c[3]) - @as(i32, low_color.c[3]);

    var dots: [4]i32 = undefined;
    for (0..n) |i| {
        dots[i] = @as(i32, weighted[i].c[0]) * ar + @as(i32, weighted[i].c[1]) * ag + @as(i32, weighted[i].c[2]) * ab + @as(i32, weighted[i].c[3]) * aa;
    }

    var thresh: [n - 1]i32 = undefined;
    for (0..n - 1) |i| {
        thresh[i] = (dots[i] + dots[i + 1] + 1) >> 1;
    }

    var total_err: u64 = 0;
    if (perceptual) {
        var l1: [4]i32 = undefined;
        var cr1: [4]i32 = undefined;
        var cb1: [4]i32 = undefined;
        for (0..4) |j| {
            const e1 = weighted[j];
            l1[j] = @as(i32, e1.c[0]) * 109 + @as(i32, e1.c[1]) * 366 + @as(i32, e1.c[2]) * 37;
            cr1[j] = (@as(i32, e1.c[0]) << 9) - l1[j];
            cb1[j] = (@as(i32, e1.c[2]) << 9) - l1[j];
        }

        for (0..@as(usize, num_pixels)) |i| {
            const p = pixels[i].c;
            const d = ar * @as(i32, p[0]) + ag * @as(i32, p[1]) + ab * @as(i32, p[2]) + aa * @as(i32, p[3]);

            var s: usize = 0;
            if (d >= thresh[2]) {
                s = 3;
            } else if (d >= thresh[1]) {
                s = 2;
            } else if (d >= thresh[0]) {
                s = 1;
            }

            const l2: i32 = @as(i32, p[0]) * 109 + @as(i32, p[1]) * 366 + @as(i32, p[2]) * 37;
            const cr2: i32 = (@as(i32, p[0]) << 9) - l2;
            const cb2: i32 = (@as(i32, p[2]) << 9) - l2;

            const dl = (l1[s] - l2) >> 8;
            const dcr = (cr1[s] - cr2) >> 8;
            const dcb = (cb1[s] - cb2) >> 8;

            const dca: i32 = @as(i32, p[3]) - @as(i32, weighted[s].c[3]);

            const dl_u: u32 = @bitCast(dl);
            const dcr_u: u32 = @bitCast(dcr);
            const dcb_u: u32 = @bitCast(dcb);
            const dca_u: u32 = @bitCast(dca);
            const ie: u32 = (pweights[0] *% dl_u *% dl_u) +% (pweights[1] *% dcr_u *% dcr_u) +% (pweights[2] *% dcb_u *% dcb_u) +% (pweights[3] *% dca_u *% dca_u);

            // Upstream accumulates this sign-extended error in a uint64_t,
            // so the addition is modular; a checked add would trap on the
            // negative terms it encodes.
            total_err +%= signExtendU64(@bitCast(ie));
            if (total_err > best_err_so_far) break;
        }
    } else {
        for (0..@as(usize, num_pixels)) |i| {
            const p = pixels[i].c;
            const d = ar * @as(i32, p[0]) + ag * @as(i32, p[1]) + ab * @as(i32, p[2]) + aa * @as(i32, p[3]);

            var s: usize = 0;
            if (d >= thresh[2]) {
                s = 3;
            } else if (d >= thresh[1]) {
                s = 2;
            } else if (d >= thresh[0]) {
                s = 1;
            }

            const e1 = weighted[s];
            const dr: i32 = @as(i32, e1.c[0]) - @as(i32, p[0]);
            const dg: i32 = @as(i32, e1.c[1]) - @as(i32, p[1]);
            const db: i32 = @as(i32, e1.c[2]) - @as(i32, p[2]);
            const da: i32 = @as(i32, e1.c[3]) - @as(i32, p[3]);

            const dr_u: u32 = @bitCast(dr);
            const dg_u: u32 = @bitCast(dg);
            const db_u: u32 = @bitCast(db);
            const da_u: u32 = @bitCast(da);
            total_err += @as(u64, (pweights[0] *% dr_u *% dr_u) +% (pweights[1] *% dg_u *% dg_u) +% (pweights[2] *% db_u *% db_u) +% (pweights[3] *% da_u *% da_u));
            if (total_err > best_err_so_far) break;
        }
    }

    return total_err;
}

/// Bitmasks of the key partitions that must be best ranked before each
/// partition is worth evaluating. Indexed by partition number, 0..34.
const partition_predictors = [35]u32{
    std.math.maxInt(u32),
    std.math.maxInt(u32),
    std.math.maxInt(u32),
    std.math.maxInt(u32),
    std.math.maxInt(u32),
    (1 << 1) | (1 << 2) | (1 << 8),
    (1 << 1) | (1 << 3) | (1 << 7),
    std.math.maxInt(u32),
    std.math.maxInt(u32),
    (1 << 2) | (1 << 8) | (1 << 16),
    (1 << 7) | (1 << 3) | (1 << 15),
    std.math.maxInt(u32),
    (1 << 8) | (1 << 14) | (1 << 16),
    (1 << 7) | (1 << 14) | (1 << 15),
    std.math.maxInt(u32),
    std.math.maxInt(u32),
    std.math.maxInt(u32),
    std.math.maxInt(u32),
    (1 << 14) | (1 << 15),
    (1 << 16) | (1 << 22) | (1 << 14),
    (1 << 17) | (1 << 24) | (1 << 14),
    (1 << 2) | (1 << 14) | (1 << 15) | (1 << 1),
    std.math.maxInt(u32),
    (1 << 1) | (1 << 3) | (1 << 14) | (1 << 16) | (1 << 22),
    std.math.maxInt(u32),
    (1 << 1) | (1 << 2) | (1 << 15) | (1 << 17) | (1 << 24),
    (1 << 1) | (1 << 3) | (1 << 22),
    std.math.maxInt(u32),
    std.math.maxInt(u32),
    std.math.maxInt(u32),
    (1 << 14) | (1 << 15) | (1 << 16) | (1 << 17),
    std.math.maxInt(u32),
    std.math.maxInt(u32),
    (1 << 1) | (1 << 2) | (1 << 3) | (1 << 27) | (1 << 4) | (1 << 24),
    (1 << 14) | (1 << 15) | (1 << 16) | (1 << 11) | (1 << 17) | (1 << 27),
};

/// Partitions sorted by usage frequency, so scanning fewer keeps the useful
/// ones. Slot 34 is the checkerboard (partition 34).
const sorted_partition_order = [64]u8{
    1 - 1,  14 - 1, 2 - 1,  3 - 1,  16 - 1, 15 - 1, 11 - 1, 17 - 1,
    4 - 1,  24 - 1, 27 - 1, 7 - 1,  8 - 1,  22 - 1, 20 - 1, 30 - 1,
    9 - 1,  5 - 1,  10 - 1, 21 - 1, 6 - 1,  32 - 1, 23 - 1, 18 - 1,
    19 - 1, 12 - 1, 13 - 1, 31 - 1, 25 - 1, 26 - 1, 29 - 1, 28 - 1,
    33 - 1, 34 - 1, 35 - 1, 46 - 1, 47 - 1, 52 - 1, 50 - 1, 51 - 1,
    49 - 1, 39 - 1, 40 - 1, 38 - 1, 54 - 1, 53 - 1, 55 - 1, 37 - 1,
    58 - 1, 59 - 1, 56 - 1, 42 - 1, 41 - 1, 43 - 1, 44 - 1, 60 - 1,
    45 - 1, 57 - 1, 48 - 1, 36 - 1, 61 - 1, 64 - 1, 63 - 1, 62 - 1,
};

fn estimatePartition(
    pixels: *const [16]ColorQuad,
    comp_params: *const Params,
    pweights: *const [4]u32,
    mode: u32,
) u32 {
    const total_partitions = @min(comp_params.max_partitions, MAX_PARTITIONS);
    if (total_partitions <= 1) return 0;

    var best_err: u64 = std.math.maxInt(u64);
    var best_partition: u32 = 0;

    var best_key_partition: i32 = 0;

    var partition_iter: u32 = 0;
    while (partition_iter < total_partitions and best_err > 0) : (partition_iter += 1) {
        const partition: u32 = sorted_partition_order[partition_iter];

        if (comp_params.mode17_partition_estimation_filterbank) {
            if (partition_iter >= 14 and partition_iter <= 34) {
                const best_key_partition_bitmask: u32 = @as(u32, 1) << @intCast(best_key_partition + 1);
                if ((partition_predictors[partition] & best_key_partition_bitmask) == 0) {
                    if (partition_iter == 34) break;
                    continue;
                }
            }
        }

        const part = tables.partition2[partition * 16 ..][0..16];

        var subset_colors: [2][16]ColorQuad = undefined;
        var subset_total_colors: [2]u32 = .{ 0, 0 };
        for (0..16) |index| {
            const s = part[index];
            subset_colors[s][subset_total_colors[s]] = pixels[index];
            subset_total_colors[s] += 1;
        }

        var total_subset_err: u64 = 0;
        var subset: u32 = 0;
        while (subset < 2 and total_subset_err < best_err) : (subset += 1) {
            const count = subset_total_colors[subset];
            const err = if (mode == 7)
                colorCellCompressionEstMode7(count, &subset_colors[subset], comp_params.perceptual, pweights, best_err)
            else
                colorCellCompressionEstMode1(count, &subset_colors[subset], comp_params.perceptual, pweights, best_err);
            // Upstream accumulates the estimate in a uint64_t, so the addition
            // is modular; the estimate can encode a negative term.
            total_subset_err +%= err;
        }

        if (partition < 16) {
            // Upstream's cast is undefined when the product leaves the u64
            // range, which a low-frequency weight above 1 makes possible. A
            // weight outside the documented [0, 1] range that is also not
            // finite or negative behaves as upstream's default.
            const weight = if (std.math.isFinite(comp_params.low_frequency_partition_weight) and comp_params.low_frequency_partition_weight >= 0.0)
                comp_params.low_frequency_partition_weight
            else
                0.9999;
            const scaled = @as(f64, @floatFromInt(total_subset_err)) * @as(f64, weight) + 0.5;
            const limit: f64 = @floatFromInt(std.math.maxInt(u64));
            total_subset_err = if (!(scaled < limit))
                std.math.maxInt(u64)
            else if (scaled < 0.0)
                0
            else
                @intFromFloat(scaled);
        }

        if (total_subset_err < best_err) {
            best_err = total_subset_err;
            best_partition = partition;
        }

        if (partition == 34 and best_partition != 34) break;

        if (partition_iter == 13) best_key_partition = @intCast(best_partition);
    }

    return best_partition;
}

fn setBlockBits(bytes: *[16]u8, val_in: u32, num_bits_in: u32, cur_ofs: *u32) void {
    var val = val_in;
    var num_bits = num_bits_in;
    while (num_bits != 0) {
        const n: u32 = @min(8 - (cur_ofs.* & 7), num_bits);
        bytes[cur_ofs.* >> 3] |= @truncate(val << @intCast(cur_ofs.* & 7));
        val >>= @intCast(n);
        num_bits -= n;
        cur_ofs.* += n;
    }
}

const OptimizationResults = struct {
    mode: u32 = 0,
    partition: u32 = 0,
    selectors: [16]u8 = @splat(0),
    alpha_selectors: [16]u8 = @splat(0),
    low: [3]ColorQuad = @splat(ColorQuad{ .c = .{ 0, 0, 0, 0 } }),
    high: [3]ColorQuad = @splat(ColorQuad{ .c = .{ 0, 0, 0, 0 } }),
    pbits: [3][2]u32 = @splat(.{ 0, 0 }),
    rotation: u32 = 0,
    index_selector: u32 = 0,
};

inline fn colorIndexSize(mode: u32, index_selector: u32) u32 {
    return @as(u32, tables.color_index_bitcount[mode]) + index_selector;
}

inline fn alphaIndexSize(mode: u32, index_selector: u32) u32 {
    return @as(u32, tables.alpha_index_bitcount[mode]) - index_selector;
}

inline fn hasSeparateAlphaSelectors(mode: u32) bool {
    return mode == 4 or mode == 5;
}

fn encodeBc7Block(block: *[16]u8, r: *const OptimizationResults) void {
    const best_mode = r.mode;

    const total_subsets: u32 = tables.num_subsets[best_mode];
    const total_partitions: u32 = @as(u32, 1) << @intCast(tables.partition_bits[best_mode]);

    const part: []const u8 = if (total_subsets == 1)
        &tables.partition1
    else if (total_subsets == 2)
        tables.partition2[r.partition * 16 ..][0..16]
    else
        tables.partition3[r.partition * 16 ..][0..16];

    var color_selectors = r.selectors;
    var alpha_selectors = r.alpha_selectors;

    var low = r.low;
    var high = r.high;
    var pbits = r.pbits;

    var anchor: [3]i32 = .{ -1, -1, -1 };

    for (0..total_subsets) |k| {
        var anchor_index: u32 = 0;
        if (k != 0) {
            if (total_subsets == 3 and k == 1) {
                anchor_index = tables.anchor_third_subset_1[r.partition];
            } else if (total_subsets == 3 and k == 2) {
                anchor_index = tables.anchor_third_subset_2[r.partition];
            } else {
                anchor_index = tables.anchor_second_subset[r.partition];
            }
        }

        anchor[k] = @intCast(anchor_index);

        const color_index_bits = colorIndexSize(best_mode, r.index_selector);
        const num_color_indices = @as(u32, 1) << @intCast(color_index_bits);

        if ((color_selectors[anchor_index] & @as(u8, @truncate(num_color_indices >> 1))) != 0) {
            for (0..16) |i| {
                if (part[i] == k) {
                    color_selectors[i] = @intCast((num_color_indices - 1) - color_selectors[i]);
                }
            }

            if (hasSeparateAlphaSelectors(best_mode)) {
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

        if (hasSeparateAlphaSelectors(best_mode)) {
            const alpha_index_bits = alphaIndexSize(best_mode, r.index_selector);
            const num_alpha_indices = @as(u32, 1) << @intCast(alpha_index_bits);

            if ((alpha_selectors[anchor_index] & @as(u8, @truncate(num_alpha_indices >> 1))) != 0) {
                for (0..16) |i| {
                    if (part[i] == k) {
                        alpha_selectors[i] = @intCast((num_alpha_indices - 1) - alpha_selectors[i]);
                    }
                }

                const t = low[k].c[3];
                low[k].c[3] = high[k].c[3];
                high[k].c[3] = t;
            }
        }
    }

    block.* = @splat(0);

    var cur_bit_ofs: u32 = 0;
    setBlockBits(block, @as(u32, 1) << @intCast(best_mode), best_mode + 1, &cur_bit_ofs);

    if (best_mode == 4 or best_mode == 5) {
        setBlockBits(block, r.rotation, 2, &cur_bit_ofs);
    }

    if (best_mode == 4) {
        setBlockBits(block, r.index_selector, 1, &cur_bit_ofs);
    }

    if (total_partitions > 1) {
        setBlockBits(block, r.partition, if (total_partitions == 64) 6 else 4, &cur_bit_ofs);
    }

    const total_comps: u32 = if (best_mode >= 4) 4 else 3;
    for (0..total_comps) |comp| {
        for (0..total_subsets) |subset| {
            const precision: u32 = if (comp == 3) tables.alpha_precision[best_mode] else tables.color_precision[best_mode];
            setBlockBits(block, low[subset].c[comp], precision, &cur_bit_ofs);
            setBlockBits(block, high[subset].c[comp], precision, &cur_bit_ofs);
        }
    }

    if (tables.mode_has_p_bits[best_mode] != 0) {
        for (0..total_subsets) |subset| {
            setBlockBits(block, pbits[subset][0], 1, &cur_bit_ofs);
            if (tables.mode_has_shared_p_bits[best_mode] == 0) {
                setBlockBits(block, pbits[subset][1], 1, &cur_bit_ofs);
            }
        }
    }

    for (0..4) |y| {
        for (0..4) |x| {
            const idx = x + y * 4;

            var n: u32 = if (r.index_selector != 0)
                alphaIndexSize(best_mode, r.index_selector)
            else
                colorIndexSize(best_mode, r.index_selector);

            if (idx == @as(usize, @intCast(anchor[0])) or
                (anchor[1] >= 0 and idx == @as(usize, @intCast(anchor[1]))) or
                (anchor[2] >= 0 and idx == @as(usize, @intCast(anchor[2]))))
            {
                n -= 1;
            }

            const selector = if (r.index_selector != 0) alpha_selectors[idx] else color_selectors[idx];
            setBlockBits(block, selector, n, &cur_bit_ofs);
        }
    }

    if (hasSeparateAlphaSelectors(best_mode)) {
        for (0..4) |y| {
            for (0..4) |x| {
                const idx = x + y * 4;

                var n: u32 = if (r.index_selector != 0)
                    colorIndexSize(best_mode, r.index_selector)
                else
                    alphaIndexSize(best_mode, r.index_selector);

                if (idx == @as(usize, @intCast(anchor[0])) or
                    (anchor[1] >= 0 and idx == @as(usize, @intCast(anchor[1]))) or
                    (anchor[2] >= 0 and idx == @as(usize, @intCast(anchor[2]))))
                {
                    n -= 1;
                }

                const selector = if (r.index_selector != 0) color_selectors[idx] else alpha_selectors[idx];
                setBlockBits(block, selector, n, &cur_bit_ofs);
            }
        }
    }

    std.debug.assert(cur_bit_ofs == 128);
}

fn handleAlphaBlockMode5(
    pixels: *const [16]ColorQuad,
    comp_params: *const Params,
    params: *CellParams,
    lo_a_in: u32,
    hi_a_in: u32,
    opt_results5: *OptimizationResults,
    mode5_err: *u64,
    mode5_alpha_err: *u64,
) void {
    var lo_a = lo_a_in;
    var hi_a = hi_a_in;

    params.selector_weights = &tables.weights2;
    params.selector_weightsx = &tables.weights2x;
    params.num_selector_weights = 4;

    params.comp_bits = 7;
    params.has_pbits = false;
    params.endpoints_share_pbit = false;
    params.has_alpha = false;

    params.perceptual = comp_params.perceptual;

    params.num_pixels = 16;
    params.pixels = pixels;

    var results5 = CellResults{};
    results5.selectors = &opt_results5.selectors;

    var selectors_temp: [16]u8 = undefined;
    results5.selectors_temp = &selectors_temp;

    mode5_err.* = colorCellCompression(5, params, &results5, comp_params);
    std.debug.assert(mode5_err.* == results5.best_overall_err);

    opt_results5.low[0] = results5.low_endpoint;
    opt_results5.high[0] = results5.high_endpoint;

    if (lo_a == hi_a) {
        mode5_alpha_err.* = 0;
        opt_results5.low[0].c[3] = @intCast(lo_a);
        opt_results5.high[0].c[3] = @intCast(hi_a);
        @memset(&opt_results5.alpha_selectors, 0);
    } else {
        mode5_alpha_err.* = std.math.maxInt(u64);

        const total_passes: u32 = if (comp_params.uber_level >= 1) 3 else 2;
        for (0..total_passes) |pass| {
            var vals: [4]i32 = undefined;
            vals[0] = @intCast(lo_a);
            vals[3] = @intCast(hi_a);

            const w_s1: i32 = 21;
            const w_s2: i32 = 43;
            vals[1] = @divTrunc(vals[0] * (64 - w_s1) + vals[3] * w_s1 + 32, 64);
            vals[2] = @divTrunc(vals[0] * (64 - w_s2) + vals[3] * w_s2 + 32, 64);

            var trial_alpha_selectors: [16]u8 = undefined;

            var trial_alpha_err: u64 = 0;
            for (0..16) |i| {
                const a: i32 = pixels[i].c[3];

                var s: i32 = 0;
                var be = iabs32(a - vals[0]);
                var e = iabs32(a - vals[1]);
                if (e < be) {
                    be = e;
                    s = 1;
                }
                e = iabs32(a - vals[2]);
                if (e < be) {
                    be = e;
                    s = 2;
                }
                e = iabs32(a - vals[3]);
                if (e < be) {
                    be = e;
                    s = 3;
                }

                trial_alpha_selectors[i] = @intCast(s);

                const a_err: u32 = @as(u32, @intCast(be * be)) *% params.weights[3];

                trial_alpha_err += a_err;
            }

            if (trial_alpha_err < mode5_alpha_err.*) {
                mode5_alpha_err.* = trial_alpha_err;
                opt_results5.low[0].c[3] = @intCast(lo_a);
                opt_results5.high[0].c[3] = @intCast(hi_a);
                @memcpy(&opt_results5.alpha_selectors, &trial_alpha_selectors);
            }

            if (pass != total_passes - 1) {
                var xl: f32 = undefined;
                var xh: f32 = undefined;
                computeLeastSquaresEndpointsA(16, &trial_alpha_selectors, &tables.weights2x, &xl, &xh, pixels);

                const new_lo_a: u32 = @intCast(clampi(@intFromFloat(@floor(xl + 0.5)), 0, 255));
                const new_hi_a: u32 = @intCast(clampi(@intFromFloat(@floor(xh + 0.5)), 0, 255));
                var lo = new_lo_a;
                var hi = new_hi_a;
                if (lo > hi) {
                    const t = lo;
                    lo = hi;
                    hi = t;
                }

                if (lo == lo_a and hi == hi_a) break;

                lo_a = lo;
                hi_a = hi;
            }
        }

        mode5_err.* += mode5_alpha_err.*;
    }
}

fn handleAlphaBlock(
    block: *[16]u8,
    pixels: *const [16]ColorQuad,
    comp_params: *const Params,
    params: *CellParams,
) void {
    params.selector_weights = &tables.weights4;
    params.selector_weightsx = &tables.weights4x;
    params.num_selector_weights = 16;
    params.comp_bits = 7;
    params.has_pbits = true;
    params.endpoints_share_pbit = false;
    params.has_alpha = true;
    params.perceptual = comp_params.perceptual;
    params.num_pixels = 16;
    params.pixels = pixels;

    var opt_results6 = OptimizationResults{};
    var opt_results5 = OptimizationResults{};
    var opt_results7 = OptimizationResults{};
    var results6 = CellResults{};

    var best_err: u64 = std.math.maxInt(u64);
    var best_mode: u32 = 0;
    var selectors_temp: [16]u8 = undefined;

    if ((comp_params.mode_mask & (1 << 6)) != 0) {
        results6.selectors = &opt_results6.selectors;
        results6.selectors_temp = &selectors_temp;

        best_err = scaledError(colorCellCompression(6, params, &results6, comp_params), comp_params.mode6_error_weight);
        best_mode = 6;
    }

    if (best_err > 0 and (comp_params.mode_mask & (1 << 5)) != 0) {
        var lo_a: u32 = 255;
        var hi_a: u32 = 0;
        for (0..16) |i| {
            const a = pixels[i].c[3];
            lo_a = @min(lo_a, a);
            hi_a = @max(hi_a, a);
        }

        var mode5_err: u64 = undefined;
        var mode5_alpha_err: u64 = undefined;
        handleAlphaBlockMode5(pixels, comp_params, params, lo_a, hi_a, &opt_results5, &mode5_err, &mode5_alpha_err);

        mode5_err = scaledError(mode5_err, comp_params.mode5_error_weight);

        if (mode5_err < best_err) {
            best_err = mode5_err;
            best_mode = 5;
        }
    }

    if (best_err > 0 and (comp_params.mode_mask & (1 << 7)) != 0) {
        const trial_partition = estimatePartition(pixels, comp_params, &params.weights, 7);

        params.selector_weights = &tables.weights2;
        params.selector_weightsx = &tables.weights2x;
        params.num_selector_weights = 4;
        params.comp_bits = 5;
        params.has_pbits = true;
        params.endpoints_share_pbit = false;
        params.has_alpha = true;

        const part = tables.partition2[trial_partition * 16 ..][0..16];

        var subset_colors: [2][16]ColorQuad = undefined;

        var subset_total_colors7: [2]u32 = .{ 0, 0 };

        var subset_pixel_index7: [2][16]u8 = undefined;
        var subset_selectors7: [2][16]u8 = undefined;
        var subset_results7: [2]CellResults = undefined;

        for (0..16) |idx| {
            const p = part[idx];
            subset_colors[p][subset_total_colors7[p]] = pixels[idx];
            subset_pixel_index7[p][subset_total_colors7[p]] = @intCast(idx);
            subset_total_colors7[p] += 1;
        }

        var trial_err: u64 = 0;
        for (0..2) |subset| {
            params.num_pixels = subset_total_colors7[subset];
            params.pixels = &subset_colors[subset];

            const p_results = &subset_results7[subset];
            p_results.* = .{};
            p_results.selectors = &subset_selectors7[subset];
            p_results.selectors_temp = &selectors_temp;

            const err = colorCellCompression(7, params, p_results, comp_params);
            trial_err += err;
            if (scaledError(trial_err, comp_params.mode7_error_weight) > best_err) break;
        }

        const mode7_trial_err: u64 = scaledError(trial_err, comp_params.mode7_error_weight);

        if (mode7_trial_err < best_err) {
            best_err = mode7_trial_err;
            best_mode = 7;
            opt_results7.mode = 7;
            opt_results7.partition = trial_partition;
            opt_results7.index_selector = 0;
            opt_results7.rotation = 0;
            for (0..2) |subset| {
                for (0..@as(usize, subset_total_colors7[subset])) |i| {
                    opt_results7.selectors[subset_pixel_index7[subset][i]] = subset_selectors7[subset][i];
                }
                opt_results7.low[subset] = subset_results7[subset].low_endpoint;
                opt_results7.high[subset] = subset_results7[subset].high_endpoint;
                opt_results7.pbits[subset][0] = subset_results7[subset].pbits[0];
                opt_results7.pbits[subset][1] = subset_results7[subset].pbits[1];
            }
        }
    }

    if (best_mode == 7) {
        encodeBc7Block(block, &opt_results7);
    } else if (best_mode == 5) {
        opt_results5.mode = 5;
        opt_results5.partition = 0;
        opt_results5.rotation = 0;
        opt_results5.index_selector = 0;

        encodeBc7Block(block, &opt_results5);
    } else {
        std.debug.assert(best_mode == 6);
        opt_results6.mode = 6;
        opt_results6.partition = 0;
        opt_results6.low[0] = results6.low_endpoint;
        opt_results6.high[0] = results6.high_endpoint;
        opt_results6.pbits[0][0] = results6.pbits[0];
        opt_results6.pbits[0][1] = results6.pbits[1];
        opt_results6.rotation = 0;
        opt_results6.index_selector = 0;

        encodeBc7Block(block, &opt_results6);
    }
}

fn handleOpaqueBlock(
    block: *[16]u8,
    pixels: *const [16]ColorQuad,
    comp_params: *const Params,
    params: *CellParams,
) void {
    var selectors_temp: [16]u8 = undefined;

    var opt_results = OptimizationResults{};

    var best_err: u64 = std.math.maxInt(u64);

    params.perceptual = comp_params.perceptual;
    params.num_pixels = 16;
    params.pixels = pixels;
    params.has_alpha = false;

    opt_results.partition = 0;
    opt_results.index_selector = 0;
    opt_results.rotation = 0;

    // Mode 6.
    if ((comp_params.mode_mask & (1 << 6)) != 0) {
        params.selector_weights = &tables.weights4;
        params.selector_weightsx = &tables.weights4x;
        params.num_selector_weights = 16;
        params.comp_bits = 7;
        params.has_pbits = true;
        params.endpoints_share_pbit = false;

        var results6 = CellResults{};
        results6.selectors = &opt_results.selectors;
        results6.selectors_temp = &selectors_temp;

        best_err = scaledError(colorCellCompression(6, params, &results6, comp_params), comp_params.mode6_error_weight);

        opt_results.mode = 6;
        opt_results.low[0] = results6.low_endpoint;
        opt_results.high[0] = results6.high_endpoint;
        opt_results.pbits[0][0] = results6.pbits[0];
        opt_results.pbits[0][1] = results6.pbits[1];
    }

    // Mode 1.
    if (best_err > 0 and comp_params.max_partitions > 0 and (comp_params.mode_mask & (1 << 1)) != 0) {
        const trial_partition = estimatePartition(pixels, comp_params, &params.weights, 1);

        params.selector_weights = &tables.weights3;
        params.selector_weightsx = &tables.weights3x;
        params.num_selector_weights = 8;
        params.comp_bits = 6;
        params.has_pbits = true;
        params.endpoints_share_pbit = true;

        const part = tables.partition2[trial_partition * 16 ..][0..16];

        var subset_colors: [2][16]ColorQuad = undefined;

        var subset_total_colors1: [2]u32 = .{ 0, 0 };

        var subset_pixel_index1: [2][16]u8 = undefined;
        var subset_selectors1: [2][16]u8 = undefined;
        var subset_results1: [2]CellResults = undefined;

        for (0..16) |idx| {
            const p = part[idx];
            subset_colors[p][subset_total_colors1[p]] = pixels[idx];
            subset_pixel_index1[p][subset_total_colors1[p]] = @intCast(idx);
            subset_total_colors1[p] += 1;
        }

        var trial_err: u64 = 0;
        for (0..2) |subset| {
            params.num_pixels = subset_total_colors1[subset];
            params.pixels = &subset_colors[subset];

            const p_results = &subset_results1[subset];
            p_results.* = .{};
            p_results.selectors = &subset_selectors1[subset];
            p_results.selectors_temp = &selectors_temp;
            const err = colorCellCompression(1, params, p_results, comp_params);

            trial_err += err;
            if (scaledError(trial_err, comp_params.mode1_error_weight) > best_err) break;
        }

        const mode1_trial_err: u64 = scaledError(trial_err, comp_params.mode1_error_weight);
        if (mode1_trial_err < best_err) {
            best_err = mode1_trial_err;
            opt_results.mode = 1;
            opt_results.partition = trial_partition;
            for (0..2) |subset| {
                for (0..@as(usize, subset_total_colors1[subset])) |i| {
                    opt_results.selectors[subset_pixel_index1[subset][i]] = subset_selectors1[subset][i];
                }
                opt_results.low[subset] = subset_results1[subset].low_endpoint;
                opt_results.high[subset] = subset_results1[subset].high_endpoint;
                opt_results.pbits[subset][0] = subset_results1[subset].pbits[0];
            }
        }
    }

    encodeBc7Block(block, &opt_results);
}

/// Port of `bc7enc_compress_block`: writes one BC7 block for the 16 RGBA
/// texels and returns true when any texel has alpha < 255.
pub fn compressBlock(block: *[16]u8, pixels: *const [16][4]u8, params: *const Params) bool {
    init();
    return compressBlockWithTables(block, pixels, params);
}

// The caller prepares the endpoint tables before encoding.
fn compressBlockWithTables(block: *[16]u8, pixels: *const [16][4]u8, params: *const Params) bool {
    var quads: [16]ColorQuad = undefined;
    for (0..16) |i| quads[i] = .{ .c = pixels[i] };

    var has_alpha = params.force_alpha;
    if (!has_alpha) {
        for (0..16) |i| {
            if (pixels[i][3] < 255) {
                has_alpha = true;
                break;
            }
        }
    }

    // The upstream asserts when a parameter set disables every mode the block
    // needs. Force mode 6 instead of tripping an assertion in a library.
    //
    // `eligible` must name the modes that will actually run: mode 1 is also
    // gated on `max_partitions`, so a mask of `1 << 1` with zero partitions
    // runs nothing, and a mask that passes the test here would otherwise leave
    // `opt_results` at its default mode 0 and write a black block.
    var effective = params.*;
    const mode1_usable = params.max_partitions > 0;
    const eligible: u32 = if (has_alpha)
        (1 << 5) | (1 << 6) | (1 << 7)
    else
        (if (mode1_usable) @as(u32, 1 << 1) else 0) | (1 << 6);
    if ((effective.mode_mask & eligible) == 0) {
        effective.mode_mask |= 1 << 6;
    }

    // A forced selector indexes a 16-entry table, and the mode that uses it has
    // at most 16 selectors. Upstream reads uninitialised stack for a value at
    // or above the mode's count; the port states the range as a precondition
    // and asserts it, so a safe build says so instead of indexing out of
    // bounds.
    if (effective.force_selectors) {
        for (effective.selectors) |sel| std.debug.assert(sel <= 15);
    }

    var cell = CellParams{};
    if (effective.perceptual) {
        // https://en.wikipedia.org/wiki/YCbCr#ITU-R_BT.709_conversion
        // Upstream casts the float product straight to int, which is undefined
        // outside the int range; the scaled weights saturate at u32's limit so
        // a caller's large weight cannot trap. weights[3] wraps, as upstream's
        // unsigned multiply does.
        cell.weights[0] = scaledWeight(effective.weights[0], 4.0);
        cell.weights[1] = scaledWeight(effective.weights[1], 4.0 * g_pr_weight);
        cell.weights[2] = scaledWeight(effective.weights[2], 4.0 * g_pb_weight);
        cell.weights[3] = effective.weights[3] *% 4;
    } else {
        cell.weights = effective.weights;
    }

    if (has_alpha) {
        handleAlphaBlock(block, &quads, &effective, &cell);
        return true;
    }

    handleOpaqueBlock(block, &quads, &effective, &cell);
    return false;
}

fn compressBlockSlice(block: []u8, pixels: []const [4]u8, params: *const Params) void {
    // The sixteen texels are already contiguous, and the encoder copies
    // them into its cell before it writes the caller's block.
    const px: *const [16][4]u8 = @ptrCast(pixels.ptr);
    const out: *[16]u8 = @ptrCast(block.ptr);
    _ = compressBlockWithTables(out, px, params);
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

/// Compress `pixels` in blocks of 16 texels, one block per 16 output bytes.
/// Single-threaded; see `compressBlocksThreaded` for the parallel form.
pub fn compressBlocks(blocks: []u8, pixels: []const [4]u8, params: *const Params) !void {
    try validate(blocks, pixels);
    init();

    const nblocks = blocks.len / 16;
    var i: usize = 0;
    while (i < nblocks) : (i += 1) {
        compressBlockSlice(blocks[i * 16 ..][0..16], pixels[i * 16 ..][0..16], params);
    }
}

const Work = struct {
    blocks: []u8,
    pixels: []const [4]u8,
    params: *const Params,
};

fn worker(ctx: *const Work, start: usize, end: usize) void {
    var i = start;
    while (i < end) : (i += 1) {
        compressBlockSlice(ctx.blocks[i * 16 ..][0..16], ctx.pixels[i * 16 ..][0..16], ctx.params);
    }
}

fn mulDiv(a: usize, b: usize, d: usize) usize {
    // `a * b / d` for a nonzero `d`. Widened so a block count that fits still
    // splits: `nblocks * nthreads` does not fit `usize` near the top of the
    // range, and a wrapping product would hand two workers the same blocks.
    return @intCast((@as(u128, a) * b) / d);
}

/// The worker count a request resolves to: one per CPU when the request is
/// zero, then capped at four times the CPU count and at the block count.
///
/// The CPU multiple is the port's guard, not upstream's rule: upstream's tool
/// clamps its thread count to 128 because OpenMP defaults that way, and a
/// caller who mistypes `--threads` would otherwise spawn that many OS threads
/// for no throughput. The cap cannot change the bytes, which are per block.
fn workerCount(requested: usize, nblocks: usize, cpu_count: usize) usize {
    const base = if (requested == 0) cpu_count else requested;
    const ceiling = @max(cpu_count, 1) * 4;
    return @max(@min(base, @min(ceiling, nblocks)), 1);
}

/// The threaded form of `compressBlocks`. `thread_count` of 0 means one
/// worker per CPU; blocks are pure, so the bytes match the single-threaded
/// result.
pub fn compressBlocksThreaded(
    allocator: std.mem.Allocator,
    blocks: []u8,
    pixels: []const [4]u8,
    params: *const Params,
    thread_count: usize,
) !void {
    try validate(blocks, pixels);
    init();

    const nblocks = blocks.len / 16;
    if (nblocks == 0) return;

    const cpu_count = std.Thread.getCpuCount() catch 1;
    const nthreads = workerCount(thread_count, nblocks, cpu_count);
    if (nthreads <= 1) {
        try compressBlocks(blocks, pixels, params);
        return;
    }

    const ctx = Work{ .blocks = blocks, .pixels = pixels, .params = params };
    const threads = try allocator.alloc(std.Thread, nthreads - 1);
    defer allocator.free(threads);

    var spawned: usize = 0;
    errdefer {
        for (threads[0..spawned]) |t| t.join();
    }

    var t: usize = 0;
    while (t + 1 < nthreads) : (t += 1) {
        const start = mulDiv(nblocks, t, nthreads);
        const end = mulDiv(nblocks, t + 1, nthreads);
        threads[t] = try std.Thread.spawn(.{}, worker, .{ &ctx, start, end });
        spawned += 1;
    }

    const start = mulDiv(nblocks, nthreads - 1, nthreads);
    worker(&ctx, start, nblocks);

    for (threads[0..spawned]) |th| th.join();
}

const testing = std.testing;

const test_width = 128;
const test_height = 64;
const test_blocks_x = test_width / 4;
const test_blocks_y = test_height / 4;
const test_block_count = test_blocks_x * test_blocks_y;

/// The committed 128x64 RGBA image, in block-major order.
fn mixedPixels() [test_block_count * 16][4]u8 {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    var pixels: [test_block_count * 16][4]u8 = undefined;
    for (0..test_blocks_y) |by| {
        for (0..test_blocks_x) |bx| {
            for (0..4) |y| {
                for (0..4) |x| {
                    const dst = (by * test_blocks_x + bx) * 16 + y * 4 + x;
                    const src = (by * 4 + y) * test_width + bx * 4 + x;
                    pixels[dst] = .{ raw[src * 4], raw[src * 4 + 1], raw[src * 4 + 2], raw[src * 4 + 3] };
                }
            }
        }
    }
    return pixels;
}

/// How the probe transformed the image before encoding.
const Transform = enum { unchanged, alpha_forced, alpha_clamped };

const Case = struct {
    name: []const u8 = "",
    expected: []const u8 = "",
    transform: Transform = .unchanged,
    perceptual: bool = false,
    mode_mask: u32 = std.math.maxInt(u32),
    max_partitions: u32 = MAX_PARTITIONS,
    uber_level: u32 = 0,
    filterbank: ?bool = null,
    try_least_squares: bool = true,
    force_alpha: bool = false,
    force_selectors: bool = false,
    bias_mode1_pbits: bool = false,
    quant_mode6_endpoints: ?bool = null,
    /// Set to use `reducedEntropyParams` with this `has_alpha`.
    reduced_has_alpha: ?bool = null,
    /// The five error weights and the RGBA weights, when a fixture pins them.
    mode1_error_weight: ?f32 = null,
    mode5_error_weight: ?f32 = null,
    mode6_error_weight: ?f32 = null,
    mode7_error_weight: ?f32 = null,
    pbit1_weight: ?f32 = null,
    low_frequency_partition_weight: ?f32 = null,
    weights: ?[4]u32 = null,
    /// Forced selector values, when a case needs a pattern other than the
    /// default one the loop builds.
    selectors: ?[16]u8 = null,
};

fn caseParams(c: Case) Params {
    const metric: Metric = if (c.perceptual) .perceptual else .linear;
    var p = if (c.reduced_has_alpha) |has_alpha|
        reducedEntropyParams(metric, has_alpha)
    else switch (metric) {
        .linear => Params.initLinear(),
        .perceptual => Params.initPerceptual(),
    };
    p.mode_mask = c.mode_mask;
    p.max_partitions = c.max_partitions;
    p.uber_level = c.uber_level;
    p.try_least_squares = c.try_least_squares;
    p.force_alpha = c.force_alpha;
    p.force_selectors = c.force_selectors;
    p.bias_mode1_pbits = c.bias_mode1_pbits;
    if (c.quant_mode6_endpoints) |quant| p.quant_mode6_endpoints = quant;
    if (c.filterbank) |filterbank| p.mode17_partition_estimation_filterbank = filterbank;
    if (c.mode1_error_weight) |v| p.mode1_error_weight = v;
    if (c.mode5_error_weight) |v| p.mode5_error_weight = v;
    if (c.mode6_error_weight) |v| p.mode6_error_weight = v;
    if (c.mode7_error_weight) |v| p.mode7_error_weight = v;
    if (c.pbit1_weight) |v| p.pbit1_weight = v;
    if (c.low_frequency_partition_weight) |v| p.low_frequency_partition_weight = v;
    if (c.weights) |v| p.weights = v;
    return p;
}

fn mixedBlockCase(comptime name: []const u8, c: Case) Case {
    var result = c;
    result.name = name;
    result.expected = @embedFile("bc7enc/fixtures/mixed_128x64_" ++ name ++ ".bc7");
    return result;
}

test "every scalar BC7 configuration matches the upstream encoder byte for byte" {
    const base = mixedPixels();

    const cases = [_]Case{
        mixedBlockCase("linear", .{}),
        mixedBlockCase("perceptual", .{ .perceptual = true }),
        mixedBlockCase("partitions0", .{ .max_partitions = 0 }),
        mixedBlockCase("partitions64", .{ .max_partitions = 64 }),
        mixedBlockCase("uber0", .{ .uber_level = 0 }),
        mixedBlockCase("uber1", .{ .uber_level = 1 }),
        mixedBlockCase("uber2", .{ .uber_level = 2 }),
        mixedBlockCase("uber3", .{ .uber_level = 3 }),
        mixedBlockCase("uber4", .{ .uber_level = 4 }),
        mixedBlockCase("uber0p", .{ .perceptual = true, .uber_level = 0 }),
        mixedBlockCase("uber1p", .{ .perceptual = true, .uber_level = 1 }),
        mixedBlockCase("uber2p", .{ .perceptual = true, .uber_level = 2 }),
        mixedBlockCase("uber3p", .{ .perceptual = true, .uber_level = 3 }),
        mixedBlockCase("uber4p", .{ .perceptual = true, .uber_level = 4 }),
        mixedBlockCase("modes1_opaque", .{ .transform = .alpha_forced, .mode_mask = 1 << 1 }),
        mixedBlockCase("modes1_6_opaque", .{ .transform = .alpha_forced, .mode_mask = (1 << 1) | (1 << 6) }),
        mixedBlockCase("modes6", .{ .mode_mask = 1 << 6 }),
        mixedBlockCase("modes5_alpha", .{ .transform = .alpha_clamped, .mode_mask = 1 << 5 }),
        mixedBlockCase("modes7_alpha", .{ .transform = .alpha_clamped, .mode_mask = 1 << 7 }),
        mixedBlockCase("modes5_7_alpha", .{ .transform = .alpha_clamped, .mode_mask = (1 << 5) | (1 << 7) }),
        mixedBlockCase("modes6_7", .{ .mode_mask = (1 << 6) | (1 << 7) }),
        mixedBlockCase("modes5_6_7", .{ .mode_mask = (1 << 5) | (1 << 6) | (1 << 7) }),
        mixedBlockCase("modes1_uber1_opaque", .{ .transform = .alpha_forced, .mode_mask = 1 << 1, .uber_level = 1 }),
        mixedBlockCase("modes1_uber2_opaque", .{ .transform = .alpha_forced, .mode_mask = 1 << 1, .uber_level = 2 }),
        mixedBlockCase("modes1_uber4_opaque", .{ .transform = .alpha_forced, .mode_mask = 1 << 1, .uber_level = 4 }),
        mixedBlockCase("modes5_uber1_alpha", .{ .transform = .alpha_clamped, .mode_mask = 1 << 5, .uber_level = 1 }),
        mixedBlockCase("modes7_uber1_alpha", .{ .transform = .alpha_clamped, .mode_mask = 1 << 7, .uber_level = 1 }),
        mixedBlockCase("modes7_uber2_alpha", .{ .transform = .alpha_clamped, .mode_mask = 1 << 7, .uber_level = 2 }),
        mixedBlockCase("modes7_uber4_alpha", .{ .transform = .alpha_clamped, .mode_mask = 1 << 7, .uber_level = 4 }),
        mixedBlockCase("reduced-opaque_opaque", .{ .transform = .alpha_forced, .reduced_has_alpha = false, .uber_level = 4 }),
        mixedBlockCase("reduced-alpha", .{ .reduced_has_alpha = true, .uber_level = 4 }),
        mixedBlockCase("reduced-perceptual", .{ .perceptual = true, .reduced_has_alpha = true, .uber_level = 4 }),
        mixedBlockCase("force-alpha_opaque", .{ .transform = .alpha_forced, .force_alpha = true }),
        mixedBlockCase("force-selectors6_opaque", .{ .transform = .alpha_forced, .mode_mask = 1 << 6, .force_selectors = true }),
        mixedBlockCase("bias-pbits_opaque", .{ .transform = .alpha_forced, .mode_mask = 1 << 1, .bias_mode1_pbits = true }),
        mixedBlockCase("quant6", .{ .mode_mask = 1 << 6, .quant_mode6_endpoints = true }),
        mixedBlockCase("nols", .{ .try_least_squares = false }),
        mixedBlockCase("nofilterbank", .{ .filterbank = false }),
        mixedBlockCase("weight-mode1_opaque", .{ .transform = .alpha_forced, .mode_mask = 1 << 1, .mode1_error_weight = 2.0 }),
        mixedBlockCase("weight-mode5_alpha", .{ .transform = .alpha_clamped, .mode_mask = 1 << 5, .mode5_error_weight = 0.5 }),
        mixedBlockCase("weight-mode6", .{ .mode6_error_weight = 0.5 }),
        mixedBlockCase("weight-mode7_alpha", .{ .transform = .alpha_clamped, .mode_mask = 1 << 7, .mode7_error_weight = 0.5 }),
        mixedBlockCase("pbit1-weight", .{ .pbit1_weight = 0.8 }),
        mixedBlockCase("lowfreq-weight", .{ .low_frequency_partition_weight = 0.5 }),
        mixedBlockCase("weights-rgba", .{ .perceptual = true, .weights = .{ 1, 2, 3, 4 } }),
        // Combinations of the above, where two settings reach the same code
        // path and either one alone would not show the interaction.
        mixedBlockCase("reduced-uber2", .{ .reduced_has_alpha = false, .uber_level = 2 }),
        mixedBlockCase("reduced-filterbank-on", .{ .reduced_has_alpha = false, .uber_level = 4, .filterbank = true }),
        mixedBlockCase("force-selectors5_alpha", .{
            .transform = .alpha_clamped,
            .mode_mask = 1 << 5,
            .force_selectors = true,
            .selectors = .{ 0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3, 0, 1, 2, 3 },
        }),
        mixedBlockCase("bias-pbits-uber2_opaque", .{ .transform = .alpha_forced, .mode_mask = 1 << 1, .uber_level = 2, .bias_mode1_pbits = true }),
        mixedBlockCase("quant6-weight-mode6", .{ .mode_mask = 1 << 6, .quant_mode6_endpoints = true, .mode6_error_weight = 0.5 }),
        mixedBlockCase("modes1_6_nols_opaque", .{ .transform = .alpha_forced, .mode_mask = (1 << 1) | (1 << 6), .try_least_squares = false }),
        mixedBlockCase("force-alpha-modes7_alpha", .{ .transform = .alpha_clamped, .mode_mask = 1 << 7, .force_alpha = true }),
    };

    var blocks: [test_block_count * 16]u8 = undefined;
    for (cases) |c| {
        var pixels = base;
        switch (c.transform) {
            .unchanged => {},
            .alpha_forced => {
                for (0..pixels.len) |i| pixels[i][3] = 255;
            },
            .alpha_clamped => {
                for (0..pixels.len) |i| {
                    if (pixels[i][3] == 255) pixels[i][3] = 254;
                }
            },
        }

        var params = caseParams(c);
        if (c.force_selectors) {
            if (c.selectors) |forced| {
                params.selectors = forced;
            } else {
                for (0..16) |i| params.selectors[i] = @intCast((i * 7) & 15);
            }
        }

        try compressBlocks(&blocks, &pixels, &params);
        if (!std.mem.eql(u8, c.expected, &blocks)) {
            std.debug.print("scalar BC7 mismatch in case {s}\n", .{c.name});
            std.debug.print("expected {x}\nencoded  {x}\n", .{ c.expected[0..16], blocks[0..16] });
            try testing.expectEqualSlices(u8, c.expected, &blocks);
        }
    }
}

test "params defaults and reduced entropy match the upstream values" {
    const p = Params.init();
    try testing.expectEqual(std.math.maxInt(u32), p.mode_mask);
    try testing.expectEqual(MAX_PARTITIONS, p.max_partitions);
    try testing.expectEqual(@as(u32, 0), p.uber_level);
    try testing.expect(p.perceptual);
    try testing.expect(p.try_least_squares);
    try testing.expect(p.mode17_partition_estimation_filterbank);
    try testing.expect(!p.force_alpha);
    try testing.expect(!p.force_selectors);
    try testing.expect(!p.quant_mode6_endpoints);
    try testing.expect(!p.bias_mode1_pbits);
    try testing.expectEqualSlices(u32, &[_]u32{ 128, 64, 16, 32 }, &p.weights);
    try testing.expectEqual(@as(f32, 1.0), p.pbit1_weight);
    try testing.expectEqual(@as(f32, 1.0), p.low_frequency_partition_weight);

    const l = Params.initLinear();
    try testing.expect(!l.perceptual);
    try testing.expectEqualSlices(u32, &[_]u32{ 1, 1, 1, 1 }, &l.weights);

    const opaque_params = reducedEntropyParams(.linear, false);
    try testing.expect(!opaque_params.mode17_partition_estimation_filterbank);
    try testing.expectEqual(@as(f32, 1.0), opaque_params.mode5_error_weight);
    try testing.expectEqual(@as(f32, 0.4), opaque_params.mode6_error_weight);
    try testing.expectEqual(@as(f32, 0.9999), opaque_params.low_frequency_partition_weight);
    try testing.expect(opaque_params.quant_mode6_endpoints);
    try testing.expectEqual(@as(f32, 1.3), opaque_params.pbit1_weight);

    const alpha_params = reducedEntropyParams(.perceptual, true);
    try testing.expect(alpha_params.perceptual);
    try testing.expectEqual(@as(f32, 0.7), alpha_params.mode5_error_weight);
    try testing.expectEqual(@as(f32, 0.6), alpha_params.mode6_error_weight);
}

test "each reduced-entropy toggle alone reverts only its own weight" {
    // Upstream's -zw, -zp, -zq and -zo sit inside the `-e` branch and each
    // skips one assignment, so turning one off leaves the rest of the set and
    // the filterbank as `-e` had them.
    const plain = Params.initLinear();

    const no_weights = reducedEntropyParamsPolicy(.linear, .{ .weight_modes = false });
    try testing.expectEqual(plain.mode5_error_weight, no_weights.mode5_error_weight);
    try testing.expectEqual(plain.mode6_error_weight, no_weights.mode6_error_weight);
    try testing.expectEqual(@as(f32, 0.9999), no_weights.low_frequency_partition_weight);
    try testing.expect(no_weights.quant_mode6_endpoints);
    try testing.expectEqual(@as(f32, 1.3), no_weights.pbit1_weight);
    try testing.expect(!no_weights.mode17_partition_estimation_filterbank);

    const no_low_freq = reducedEntropyParamsPolicy(.linear, .{ .low_frequency_partitions = false });
    try testing.expectEqual(plain.low_frequency_partition_weight, no_low_freq.low_frequency_partition_weight);
    try testing.expectEqual(@as(f32, 0.4), no_low_freq.mode6_error_weight);
    try testing.expect(no_low_freq.quant_mode6_endpoints);

    const no_quant = reducedEntropyParamsPolicy(.linear, .{ .quant_mode6_endpoints = false });
    try testing.expect(!no_quant.quant_mode6_endpoints);
    try testing.expectEqual(@as(f32, 1.3), no_quant.pbit1_weight);

    const no_pbit = reducedEntropyParamsPolicy(.linear, .{ .pbit1_weighting = false });
    try testing.expectEqual(plain.pbit1_weight, no_pbit.pbit1_weight);
    try testing.expect(no_pbit.quant_mode6_endpoints);

    // Every toggle off is the metric default with the filterbank clear, which
    // is what upstream's branch leaves behind when all four are disabled.
    const none = reducedEntropyParamsPolicy(.linear, .{
        .weight_modes = false,
        .low_frequency_partitions = false,
        .quant_mode6_endpoints = false,
        .pbit1_weighting = false,
    });
    try testing.expectEqual(plain.mode6_error_weight, none.mode6_error_weight);
    try testing.expectEqual(plain.low_frequency_partition_weight, none.low_frequency_partition_weight);
    try testing.expectEqual(plain.pbit1_weight, none.pbit1_weight);
    try testing.expect(!none.quant_mode6_endpoints);
    try testing.expect(!none.mode17_partition_estimation_filterbank);

    // The alpha pair is reachable only through the policy's has_alpha, and it
    // is what the shorthand sets.
    const alpha = reducedEntropyParamsPolicy(.linear, .{ .has_alpha = true });
    const shorthand = reducedEntropyParams(.linear, true);
    try testing.expectEqual(shorthand.mode5_error_weight, alpha.mode5_error_weight);
    try testing.expectEqual(shorthand.mode6_error_weight, alpha.mode6_error_weight);
}

test "compressBlock reports alpha the way upstream does" {
    const opaque_pixels: [16][4]u8 = @splat(.{ 17, 34, 51, 255 });
    var params = Params.initLinear();
    // The same buffer would keep the previous encode if a later call returned
    // the flag and did not write. Each call starts from a sentinel.
    var opaque_block: [16]u8 = @splat(0xA5);
    try testing.expect(!compressBlock(&opaque_block, &opaque_pixels, &params));
    try testing.expect(!std.mem.allEqual(u8, &opaque_block, 0xA5));
    var decoded: [16][4]u8 = undefined;
    try @import("decode.zig").decodeBlock(&opaque_block, &decoded);
    for (decoded) |pixel| try testing.expectEqual([4]u8{ 17, 34, 51, 255 }, pixel);

    var alpha_pixels = opaque_pixels;
    alpha_pixels[3][3] = 254;
    var alpha_block: [16]u8 = @splat(0xA5);
    try testing.expect(compressBlock(&alpha_block, &alpha_pixels, &params));
    try @import("decode.zig").decodeBlock(&alpha_block, &decoded);
    var saw_alpha = false;
    for (decoded) |pixel| {
        if (pixel[3] != 255) saw_alpha = true;
    }
    try testing.expect(saw_alpha);

    params.force_alpha = true;
    var forced: [16]u8 = @splat(0xA5);
    try testing.expect(compressBlock(&forced, &opaque_pixels, &params));
    // Forcing the alpha path has to change the block. Returning true and
    // leaving the opaque encode in place still satisfies the flag alone.
    try testing.expect(!std.mem.eql(u8, &forced, &opaque_block));
    try @import("decode.zig").decodeBlock(&forced, &decoded);
    for (decoded) |pixel| try testing.expectEqual(@as(u8, 255), pixel[3]);
}

test "a mask that enables no needed mode falls back to mode 6" {
    // Upstream asserts (bc7enc.cpp) when the mask has neither a needed opaque
    // mode nor a needed alpha mode. The port adds mode 6 instead, so the
    // result must equal the mode-6-only encoding for both paths.
    var only6 = Params.initLinear();
    only6.mode_mask = 1 << 6;
    var none = Params.initLinear();
    none.mode_mask = 0;

    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    var opaque_pixels: [16][4]u8 = undefined;
    var alpha_pixels: [16][4]u8 = undefined;
    var have_opaque = false;
    var have_alpha = false;
    for (0..raw.len / 64) |b| {
        const block = raw[b * 64 ..][0..64];
        var all_opaque = true;
        for (0..16) |i| {
            if (block[i * 4 + 3] != 255) all_opaque = false;
        }
        if (all_opaque and !have_opaque) {
            @memcpy(std.mem.sliceAsBytes(&opaque_pixels), block);
            have_opaque = true;
        }
        if (!all_opaque and !have_alpha) {
            @memcpy(std.mem.sliceAsBytes(&alpha_pixels), block);
            have_alpha = true;
        }
    }
    try testing.expect(have_opaque and have_alpha);

    for ([_]*const [16][4]u8{ &opaque_pixels, &alpha_pixels }) |pixels| {
        var fallback: [16]u8 = undefined;
        var explicit: [16]u8 = undefined;
        _ = compressBlock(&fallback, pixels, &none);
        _ = compressBlock(&explicit, pixels, &only6);
        try testing.expectEqualSlices(u8, &explicit, &fallback);
    }
}

test "a mode the parameter set switches off twice still falls back to mode 6" {
    // Mode 1 needs both its mask bit and a non-zero partition scan. A mask that
    // asks for mode 1 while `max_partitions` is zero runs no opaque mode, so the
    // fallback must fire; otherwise the default `opt_results` (mode 0, all
    // zeros) would be written and the block would decode to black.
    var mode1_only = Params.initLinear();
    mode1_only.mode_mask = 1 << 1;
    mode1_only.max_partitions = 0;

    var only6 = Params.initLinear();
    only6.mode_mask = 1 << 6;

    const opaque_pixels: [16][4]u8 = @splat(.{ 30, 60, 120, 255 });
    var mixed: [16][4]u8 = opaque_pixels;
    mixed[5] = .{ 200, 10, 40, 255 };

    var fallback: [16]u8 = undefined;
    var explicit: [16]u8 = undefined;
    _ = compressBlock(&fallback, &mixed, &mode1_only);
    _ = compressBlock(&explicit, &mixed, &only6);
    try testing.expectEqualSlices(u8, &explicit, &fallback);
    // A zeroed mode 0 block has bit 0 set and every other bit clear; a real
    // encode of this block is not that.
    try testing.expect(!std.mem.eql(u8, &fallback, &[_]u8{ 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }));

    // With a partition scan available, mode 1 runs as asked and needs no
    // fallback.
    var mode1_ok = Params.initLinear();
    mode1_ok.mode_mask = 1 << 1;
    var mode1_block: [16]u8 = undefined;
    _ = compressBlock(&mode1_block, &mixed, &mode1_ok);
    try testing.expectEqual(@as(u5, 1), @ctz(mode1_block[0]));
}

/// The default search result is mode 0 with every other byte clear. Its first
/// byte is nonzero, and it decodes to black, so a mode-bit check accepts it.
fn expectBc7NotVacant(block: *const [16]u8) !void {
    const vacant = [_]u8{ 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    try testing.expect(!std.mem.eql(u8, block, &vacant));
    var pixels: [16][4]u8 = undefined;
    try @import("decode.zig").decodeBlock(block, &pixels);
    var coloured = false;
    for (pixels) |px| {
        if (px[0] != 0 or px[1] != 0 or px[2] != 0) coloured = true;
    }
    try testing.expect(coloured);
}

test "large perceptual weights saturate instead of trapping" {
    var pixels: [16][4]u8 = undefined;
    for (0..16) |i| {
        const v: u8 = @intCast((i * 17 + 3) & 0xFF);
        pixels[i] = .{ v, @intCast(255 - v), 128, 255 };
    }

    // The default weight set, one that lands exactly on 2^32 after scaling, and
    // one at the u32 limit: all are in range for the API and must complete.
    const weight_sets = [_][4]u32{
        .{ 128, 64, 16, 32 },
        .{ 1 << 30, 1 << 30, 1 << 30, 1 << 30 },
        .{ std.math.maxInt(u32), std.math.maxInt(u32), std.math.maxInt(u32), std.math.maxInt(u32) },
    };
    for (weight_sets) |weights| {
        var params = Params.initPerceptual();
        params.weights = weights;
        var block: [16]u8 = undefined;
        _ = compressBlock(&block, &pixels, &params);
        try expectBc7NotVacant(&block);
    }

    // An uber level past the documented maximum must not trap in the selector
    // window's cast, nor scan without bound.
    var uber_params = Params.initPerceptual();
    uber_params.uber_level = std.math.maxInt(u32);
    var block: [16]u8 = undefined;
    _ = compressBlock(&block, &pixels, &uber_params);
    try expectBc7NotVacant(&block);
}

test "mode-error weights cannot trap the error scaling" {
    var opaque_pixels: [16][4]u8 = undefined;
    for (0..16) |i| {
        opaque_pixels[i] = .{ @intCast((17 * i) % 256), @intCast((73 * i) % 256), @intCast((31 * i) % 256), 255 };
    }
    var alpha_pixels = opaque_pixels;
    alpha_pixels[5][3] = 128;

    // Large finite weights, the non-finite values, and the defined edge of
    // zero all reach the same conversion; none may trap. The partition weight
    // is varied with them because its scaling has its own conversion.
    const weights = [_]f32{ 1.0, 1.0e30, 1.0e38, std.math.inf(f32), std.math.nan(f32), -2.0, 0.0 };
    for (weights) |w| {
        var params = Params.initLinear();
        params.mode1_error_weight = w;
        params.mode5_error_weight = w;
        params.mode6_error_weight = w;
        params.mode7_error_weight = w;
        params.pbit1_weight = w;
        params.low_frequency_partition_weight = w;

        var block: [16]u8 = undefined;
        // Modes 1 and 6 are the opaque paths.
        _ = compressBlock(&block, &opaque_pixels, &params);
        try expectBc7NotVacant(&block);
        // Modes 5, 6 and 7 are the alpha paths.
        _ = compressBlock(&block, &alpha_pixels, &params);
        try expectBc7NotVacant(&block);
    }
}

test "a worker band on a wide block count does not overflow" {
    const nblocks: usize = 1 << 60;
    const nthreads: usize = 32;
    try testing.expectEqual(@as(usize, 0), mulDiv(nblocks, 0, nthreads));
    try testing.expectEqual(nblocks / nthreads, mulDiv(nblocks, 1, nthreads));
    try testing.expect(mulDiv(nblocks, nthreads - 1, nthreads) < nblocks);
    try testing.expectEqual(nblocks, mulDiv(nblocks, nthreads, nthreads));
}

test "the threaded scalar encoder matches the single-threaded one" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    var pixels: [32 * 16][4]u8 = undefined;
    @memcpy(std.mem.sliceAsBytes(&pixels), raw[0 .. 32 * 16 * 4]);

    const params = Params.initLinear();
    var one: [32 * 16]u8 = undefined;
    var many: [32 * 16]u8 = undefined;
    try compressBlocks(&one, &pixels, &params);
    try compressBlocksThreaded(std.testing.allocator, &many, &pixels, &params, 4);
    try testing.expectEqualSlices(u8, &one, &many);

    // A mistyped thread count is capped, not spawned.
    var wild: [32 * 16]u8 = undefined;
    try compressBlocksThreaded(std.testing.allocator, &wild, &pixels, &params, 1_000_000);
    try testing.expectEqualSlices(u8, &one, &wild);
}

test "a short last band matches one thread when the destination starts as noise" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    const params = Params.initLinear();
    const cpu = std.Thread.getCpuCount() catch 1;
    const cases = [_]struct { nblocks: usize, threads: usize }{
        .{ .nblocks = 17, .threads = 4 },
        .{ .nblocks = 7, .threads = 4 },
        .{ .nblocks = 3, .threads = 8 },
        .{ .nblocks = 1, .threads = 4 },
    };
    for (cases) |case| {
        var pixels: [17 * 16][4]u8 = undefined;
        @memcpy(std.mem.sliceAsBytes(pixels[0 .. case.nblocks * 16]), raw[0 .. case.nblocks * 16 * 4]);
        var one: [17 * 16]u8 = @splat(0xA5);
        var many: [17 * 16]u8 = @splat(0xA5);
        try compressBlocks(one[0 .. case.nblocks * 16], pixels[0 .. case.nblocks * 16], &params);
        try testing.expect(!std.mem.allEqual(u8, one[0 .. case.nblocks * 16], 0xA5));
        try testing.expectEqual(workerCount(case.threads, case.nblocks, cpu) > 1, case.nblocks > 1);
        try compressBlocksThreaded(testing.allocator, many[0 .. case.nblocks * 16], pixels[0 .. case.nblocks * 16], &params, case.threads);
        try testing.expectEqualSlices(u8, one[0 .. case.nblocks * 16], many[0 .. case.nblocks * 16]);
    }
}

test "scalar BC7 worker bands match one thread without falling back" {
    const raw = @embedFile("bc7e/fixtures/mixed_128x64.rgba");
    var pixels: [17 * 16][4]u8 = undefined;
    const bytes = std.mem.sliceAsBytes(&pixels);
    @memcpy(bytes, raw[0..bytes.len]);
    const params = Params.initLinear();

    for ([_]usize{ 17, 3 }) |count| {
        const len = count * 16;
        var one: [17 * 16]u8 = @splat(0x5A);
        var many: [17 * 16]u8 = @splat(0xA5);
        const texels = pixels[0..len];
        try compressBlocks(one[0..len], texels, &params);

        // The single-thread fallback allocates nothing. Requiring the worker
        // allocation proves this request reaches the banded path.
        try testing.expectError(error.OutOfMemory, compressBlocksThreaded(std.mem.Allocator.failing, many[0..len], texels, &params, 8));
        try compressBlocksThreaded(testing.allocator, many[0..len], texels, &params, 8);
        try testing.expectEqualSlices(u8, one[0..len], many[0..len]);
    }
}

test "the worker count caps at four times the CPU count and at the block count" {
    try testing.expectEqual(@as(usize, 4), workerCount(0, 100, 4));
    try testing.expectEqual(@as(usize, 3), workerCount(3, 100, 8));
    try testing.expectEqual(@as(usize, 32), workerCount(1_000_000, 1_000_000, 8));
    try testing.expectEqual(@as(usize, 10), workerCount(1_000_000, 10, 8));
    try testing.expectEqual(@as(usize, 1), workerCount(0, 1, 64));
    // A CPU count that comes back zero is floored to one worker.
    try testing.expectEqual(@as(usize, 1), workerCount(0, 100, 0));
    try testing.expectEqual(@as(usize, 2), workerCount(2, 100, 0));
}

test "bias_mode1_pbits matches the upstream encoder on a bright block set" {
    const raw = @embedFile("bc7enc/fixtures/bright_16x16.rgba");
    var pixels: [16 * 16][4]u8 = undefined;
    for (0..4) |by| {
        for (0..4) |bx| {
            for (0..4) |y| {
                for (0..4) |x| {
                    const dst = (by * 4 + bx) * 16 + y * 4 + x;
                    const src = (by * 4 + y) * 16 + bx * 4 + x;
                    pixels[dst] = .{ raw[src * 4], raw[src * 4 + 1], raw[src * 4 + 2], raw[src * 4 + 3] };
                }
            }
        }
    }

    var plain = Params.initLinear();
    plain.mode_mask = 1 << 1;

    var biased = plain;
    biased.bias_mode1_pbits = true;

    var blocks: [4 * 4 * 16]u8 = undefined;
    try compressBlocks(&blocks, &pixels, &plain);
    try testing.expectEqualSlices(u8, @embedFile("bc7enc/fixtures/bright_16x16_modes1.bc7"), &blocks);

    try compressBlocks(&blocks, &pixels, &biased);
    try testing.expectEqualSlices(u8, @embedFile("bc7enc/fixtures/bright_16x16_bias-pbits.bc7"), &blocks);
}

test "scalar length mismatches are rejected" {
    const params = Params.initLinear();
    const texels: [16][4]u8 = @splat(.{ 0, 0, 0, 255 });
    var block: [16]u8 = undefined;
    var short: [1]u8 = undefined;
    try testing.expectError(error.LengthMismatch, compressBlocks(&block, texels[0..8], &params));
    try testing.expectError(error.LengthMismatch, compressBlocks(&short, &texels, &params));
}

/// Modes 5 and 6 only: the alpha and opaque paths, without the partition
/// scan. The block must decode, a second call must match, and `compressBlock`'s
/// return is whether any texel has alpha below 255. An opaque block stays
/// opaque after decoding.
fn expectScalarEncoded(pixels: *const [16][4]u8) !void {
    const decode = @import("decode.zig");
    var params = Params.initLinear();
    params.mode_mask = (1 << 5) | (1 << 6);
    params.max_partitions = 0;
    params.uber_level = 0;

    var block: [16]u8 = undefined;
    const has_alpha = compressBlock(&block, pixels, &params);
    var again: [16]u8 = undefined;
    try std.testing.expectEqual(has_alpha, compressBlock(&again, pixels, &params));
    try std.testing.expectEqualSlices(u8, &block, &again);

    var want_alpha = false;
    for (pixels) |px| {
        if (px[3] < 255) {
            want_alpha = true;
            break;
        }
    }
    try std.testing.expectEqual(want_alpha, has_alpha);
    try std.testing.expect(block[0] != 0);

    var out: [16]decode.Rgba = undefined;
    try decode.decodeBlock(&block, &out);
    if (!want_alpha) {
        for (out) |px| try std.testing.expectEqual(@as(u8, 255), px[3]);
    }
}

/// One fuzz input: 64 bytes, sixteen RGBA8 texels. A shorter input is a block
/// whose trailing texels are black.
fn fuzzScalarEncode(_: void, smith: *std.testing.Smith) !void {
    var raw: [64]u8 = @splat(0);
    if (smith.in) |in| {
        const n = @min(in.len, raw.len);
        @memcpy(raw[0..n], in[0..n]);
    } else {
        smith.bytes(&raw);
    }
    const pixels: *const [16][4]u8 = @ptrCast(&raw);
    try expectScalarEncoded(pixels);
}

fn repeatScalarTexel(texel: [4]u8) [64]u8 {
    var raw: [64]u8 = undefined;
    for (0..16) |i| @memcpy(raw[i * 4 ..][0..4], &texel);
    return raw;
}

test "fuzz: an arbitrary block encodes through the scalar BC7 encoder and decodes" {
    const solid = repeatScalarTexel(.{ 17, 34, 51, 255 });
    const solid_alpha = repeatScalarTexel(.{ 200, 10, 30, 40 });
    const white = repeatScalarTexel(.{ 255, 255, 255, 255 });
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
    try std.testing.fuzz({}, fuzzScalarEncode, .{
        .corpus = &.{
            &solid,
            &solid_alpha,
            &white,
            &gradient,
            &alpha_mix,
            "\x11\x22\x33\xff",
        },
    });
}
