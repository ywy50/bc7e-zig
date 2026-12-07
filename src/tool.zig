//! The command-line tool: PNG in, DDS or KTX2 out.
//!
//! The tool's formats and policy are in
//! docs/decisions/0004-tool-inputs-containers.md. BC7 uses bc7e by default and
//! can use the scalar bc7enc encoder; BC1-BC5 use the rgbcx encoders.
//!
//! New code, MIT: see LICENSE.

const std = @import("std");
const builtin = @import("builtin");
const bc7e = @import("bc7e.zig");
const bc7enc = @import("bc7enc.zig");
const texture = @import("compressed_texture.zig");
const dds = @import("dds.zig");
const variants = @import("decode.zig");
const ert = @import("ert.zig");
const image = @import("image.zig");
const ktx2 = @import("ktx2.zig");
const png = @import("png.zig");
const report = @import("report.zig");
const rgbcx = @import("rgbcx.zig");

const max_png_input_bytes: usize = 1 << 30;
const max_sweep_listing_bytes: usize = 1 << 24;

pub const help_text =
    \\bc7enc: BC1-BC7 texture block encoder
    \\
    \\USAGE
    \\  bc7enc [options] INPUT.png
    \\
    \\OPTIONS
    \\  -o FILE            output file (default: INPUT.dds, or INPUT.ktx2
    \\                     when --format is ktx2)
    \\  --unpack FILE.png  also write the decoded top level as an RGBA PNG
    \\                     (default: no unpacked file)
    \\  --alpha-from FILE.png
    \\                     take the source's alpha from FILE's green channel,
    \\                     top-left aligned over the shared area (upstream's -a;
    \\                     default: the input's own alpha)
    \\  --unpack-level N   write mip level N (0..30) instead of the top level;
    \\                     needs --unpack and, above 0, --mips (default: 0)
    \\  --preset NAME      bc7e preset: ultrafast|veryfast|fast|basic|slow|
    \\                     veryslow|slowest (default: slowest); the scalar
    \\                     encoder ignores it and uses --scalar-uber
    \\  -u N               bc7e preset by number, 0..6
    \\  --perceptual       BC7 only: use the perceptual metric (default: linear);
    \\                     RDO forces linear, as upstream's pass does
    \\  --linear           use the linear metric (default)
    \\  --srgb             the input is sRGB; mips average in linear light, and
    \\                     a format with an sRGB variant declares it
    \\  --flip-y           reverse the source's row order before encoding, for
    \\                     bottom-up images
    \\  --mips             generate a full mip chain down to 1x1
    \\  --threads N        BC7 and BC1-BC5 worker threads, 0 = one per CPU
    \\                     (default: 0), capped at four times the CPU count and
    \\                     at the block count; the RDO pass takes the same count
    \\                     but caps at 128, upstream's own cap, because its chunk
    \\                     count decides the bytes
    \\  --format FORMAT    container: dds (default) or ktx2; inferred from a
    \\                     .ktx2 output name, in any case
    \\  --pixel-format F   bc7 (default), bc1, bc3, bc4 or bc5
    \\  --bc7-encoder E    bc7e (default) or scalar; --pixel-format bc7 only
    \\  --reduced-entropy  scalar BC7 only: bias the encoder for a smaller
    \\                     deflate/zstd size; needs --bc7-encoder scalar
    \\  --scalar-uber N    scalar BC7 effort, 0..4 (default: 4, the upstream
    \\                     default); upstream derives it from -u as min(4, -u),
    \\                     so `-C -u0` is this tool's `--bc7-encoder scalar
    \\                     --scalar-uber 0`
    \\  --scalar-max-partitions N
    \\                     scalar BC7 mode 1 partition scan, 0..64 (default: 64)
    \\  --scalar-filterbank on|off
    \\                     scalar BC7 mode 1/7 partition filterbank (default:
    \\                     on; off under --reduced-entropy unless set)
    \\  --scalar-mode6-only
    \\                     scalar BC7: use mode 6 only (upstream's -6)
    \\  --reduced-weight-modes on|off
    \\                     reduced entropy: bias the mode 5/6 error weights
    \\                     (upstream's -zw; default: on)
    \\  --reduced-low-freq-partitions on|off
    \\                     reduced entropy: prefer lower-frequency partitions
    \\                     (upstream's -zp; default: on)
    \\  --reduced-quant-mode6 on|off
    \\                     reduced entropy: quantise mode 6 endpoints
    \\                     (upstream's -zq; default: on)
    \\  --reduced-pbit1-weighting on|off
    \\                     reduced entropy: disfavour p-bit 1 (upstream's -zo;
    \\                     default: on)
    \\  --bc1-level N      BC1/BC3 quality level, 0..18; 19 is upstream's hidden
    \\                     exhaustive BC1 mode (default: 18)
    \\  --bc1-3color       BC1 only: allow three-colour blocks
    \\  --bc1-transparent-black
    \\                     BC1 only: use transparent black for very dark texels
    \\  --bc1-approx NAME  BC1 decode approximation: ideal|ideal_round4|nvidia|amd
    \\                     (default: ideal); the encoder tables and the RDO
    \\                     scoring decode both use it
    \\  --bc4-channel N    BC4 only: source channel 0..3 (default: 0)
    \\  --bc5-channels A,B BC5 only: source channels, each 0..3 (default: 0,1)
    \\  --bc45-hq on|off   BC3 alpha, BC4 and BC5: HQ endpoint search or the
    \\                     fast one-order encoder (default: on)
    \\  --bc45-modes M     BC3 alpha, BC4 and BC5: endpoint orders to try,
    \\                     all|6|8 (default: all)
    \\  --bc45-radius N    BC3 alpha, BC4 and BC5: endpoint search radius,
    \\                     0..32 (default: 5)
    \\  --rdo-lambda X     run the ERT post-processor with distortion*scale +
    \\                     rate*X, 0..500; 0 disables it (default: 0)
    \\  --rdo-lookback N   bytes ERT may look back for matches, 8..131072
    \\                     (default: 128)
    \\  --rdo-smooth-scale F
    \\                     override the automatic smooth-block MSE weight,
    \\                     1..500 (default: per format, raised with the lambda)
    \\  --rdo-max-smooth-stddev F
    \\                     std dev below which a block is smooth,
    \\                     0.000125..256 (default: 18)
    \\  --rdo-rms-ratio F  allowed RMS increase, 1.0 = none, above 0
    \\                     (default: 10)
    \\  --rdo-two-matches on|off
    \\                     try a second match per block (default: on)
    \\  --rdo-relative on|off
    \\                     allow matches at a relative offset (default: off)
    \\  --rdo-skip-zero on|off
    \\                     leave zero-MSE blocks alone (default: off)
    \\  --rdo-ultrasmooth on|off
    \\                     pass the ultrasmooth MSE scales (default: on)
    \\  --rdo-debug        print ERT's modification counts
    \\  --rdo-sequential   run the RDO pass on one thread, so the output is the
    \\                     sequential pass's bytes (upstream's -zt); without it
    \\                     the pass splits at 4096 blocks like upstream's
    \\  --report FILE      write a quality and size report: per-channel error,
    \\                     PSNR, the deflate size and the BC7 mode histogram;
    \\                     FILE may be - for stdout; status then goes to
    \\                     stderr (default: no report)
    \\  --sweep LIST       encode every picture in LIST at the fifteen lambdas
    \\                     upstream's benchmark sweeps, writing its CSV shape;
    \\                     LIST holds one PNG path per line. The CSV goes to
    \\                     --report FILE or stdout; no container is written.
    \\                     Refuses -o, --unpack, --mips, --csv and a PNG path
    \\  --csv FILE         append one "lambda,rate,psnr" row per run to FILE,
    \\                     upstream's -v; FILE may be - for stdout, and
    \\                     status then goes to stderr (default: no row)
    \\  --version          print the version and stop
    \\  --help             print this text and stop
    \\
    \\EXAMPLES
    \\  bc7enc a.png                                         encode to a.dds
    \\  bc7enc --preset fast a.png                           faster, but worse
    \\  bc7enc --mips --srgb a.png                           full chain, sRGB
    \\  bc7enc --pixel-format bc3 a.png                      BC3 (or bc1/bc4/bc5)
    \\  bc7enc --pixel-format bc1 -o a.ktx2 a.png            BC1, KTX2 by the name
    \\  bc7enc --rdo-lambda 1.0 a.png                        smaller under zstd
    \\  bc7enc --rdo-lambda 1.0 --rdo-debug a.png            with modification counts
    \\  bc7enc --rdo-sequential --rdo-lambda 1 a.png         upstream's -zt bytes
    \\  bc7enc --report - a.png                              metrics on stdout
    \\  bc7enc --bc7-encoder scalar a.png                    scalar, not bc7e
    \\  bc7enc --bc7-encoder scalar --reduced-entropy a.png  reduced entropy too
    \\  bc7enc --unpack u.png a.png                          also write a decode
    \\  bc7enc --alpha-from mask.png a.png                   alpha from mask green
    \\  bc7enc --flip-y --mips a.png                         bottom-up, with mips
    \\  bc7enc --threads 1 a.png                             one worker, for timing
    \\
;

const OutputFormat = enum { dds, ktx2 };

/// BC1/BC3 encoder settings, shared by the level encoder and the tests.
pub const Bc1Options = struct {
    level: u8 = 18,
    allow_3color: bool = false,
    transparent_black: bool = false,
    /// The BC1 decode variant for RDO scoring and output measurements.
    /// The CLI also passes it to `rgbcx.init` to select the encoding tables.
    approx: rgbcx.Bc1Approx = .ideal,
};

/// The ERT decoder variant for a BC1 approximation. The encoder and the RDO
/// unpacker name the same four modes in their own enums.
fn ertApprox(approx: rgbcx.Bc1Approx) variants.Bc1Variant {
    return switch (approx) {
        .ideal => .ideal,
        .ideal_round4 => .ideal_round4,
        .nvidia => .nvidia,
        .amd => .amd,
    };
}

/// Which BC7 encoder the tool drives.
pub const Bc7Encoder = enum { bc7e, scalar };

/// BC7 encoder settings. `params` is always the bc7e set; `scalar` is present
/// when `encoder` is `.scalar`.
pub const Bc7Options = struct {
    encoder: Bc7Encoder = .bc7e,
    params: *const bc7e.Params,
    scalar: ?*const bc7enc.Params = null,
};

/// Which source channels the BC4 and BC5 encoders read, upstream's `-X`/`-Y`.
/// BC4 and BC5 are separate so that one format's option cannot move the other.
pub const Bc45Options = struct {
    bc4_channel: usize = 0,
    bc5_chan0: usize = 0,
    bc5_chan1: usize = 1,
    /// Upstream's `-hl` inverse: the HQ search, or the fast one-mode encoder.
    hq: bool = true,
    /// Which BC4 endpoint orders the HQ search tries: both, or one.
    mode_flags: u32 = rgbcx.BC4_USE_ALL_MODES,
    /// Endpoint search radius for BC4/BC5 alpha and BC3's alpha; 5 is the
    /// upstream tool's default.
    search_radius: u32 = 5,
};

const Options = struct {
    input: []const u8 = "",
    output: []const u8 = "",
    /// A PNG whose green channel becomes the source's alpha, upstream's `-a`.
    alpha_from: ?[]const u8 = null,
    unpack: ?[]const u8 = null,
    unpack_level: usize = 0,
    unpack_level_set: bool = false,
    preset: u8 = 6,
    metric: bc7e.Metric = .linear,
    srgb: bool = false,
    flip_y: bool = false,
    mips: bool = false,
    threads: usize = 0,
    format: ?OutputFormat = null,
    pixel_format: texture.Format = .bc7,
    bc1: Bc1Options = .{},
    bc45: Bc45Options = .{},
    bc7_encoder: Bc7Encoder = .bc7e,
    reduced_entropy: bool = false,
    scalar_uber: u32 = 4,
    scalar_max_partitions: u32 = bc7enc.MAX_PARTITIONS,
    scalar_filterbank: bool = true,
    /// Whether `--scalar-filterbank` was given. Reduced entropy starts with the
    /// filterbank off, as upstream's `-e` does; an explicit option overrides it.
    scalar_filterbank_set: bool = false,
    scalar_mode6_only: bool = false,
    /// The four weights of the `-e` set upstream lets a caller turn off one at
    /// a time (`-zw`, `-zp`, `-zq`, `-zo`). Every field defaults on, which is
    /// plain `-e`; none of them is meaningful without `--reduced-entropy`.
    reduced_policy: bc7enc.ReducedEntropyPolicy = .{},
    reduced_toggle_set: bool = false,
    /// The listing file of a lambda sweep; see `runSweep`.
    sweep: ?[]const u8 = null,
    /// A CSV that gains one `lambda,rate,psnr` row per run, upstream's `-v`.
    csv: ?[]const u8 = null,
    /// The report file, `-` for stdout; see docs/contracts/report.md.
    report: ?[]const u8 = null,
    rdo: ert.Settings = .{},
};

/// The scalar encoder's parameters after the command-line options are applied.
/// Reduced entropy starts from upstream's `-e` set, whose filterbank is off;
/// only an explicit `--scalar-filterbank` changes that, and each `--reduced-*`
/// toggle turns one weight of the set off.
fn scalarEncoderParams(options: *const Options, metric: bc7e.Metric) bc7enc.Params {
    var params = if (options.reduced_entropy)
        bc7enc.reducedEntropyParamsPolicy(metric, options.reduced_policy)
    else switch (metric) {
        .linear => bc7enc.Params.initLinear(),
        .perceptual => bc7enc.Params.initPerceptual(),
    };
    params.uber_level = options.scalar_uber;
    params.max_partitions = options.scalar_max_partitions;
    if (options.scalar_filterbank_set) params.mode17_partition_estimation_filterbank = options.scalar_filterbank;
    if (options.scalar_mode6_only) params.mode_mask = 1 << 6;
    return params;
}

/// The exit codes, one per kind of failure. They are part of the command-line
/// contract (docs/contracts/cli.md): a caller may branch on them, so a code
/// keeps its meaning and a new kind of failure gets a new number.
pub const Exit = enum(u8) {
    /// The run finished: a container or a sweep CSV was written, or help or
    /// version text was printed. `--help` and `--version` take this code too.
    ok = 0,
    /// A failure with no code of its own: out of memory, an internal error.
    failed = 1,
    /// The arguments were wrong. The usage text goes to stdout and the
    /// reason to stderr, including when the clash is found after parsing.
    usage = 2,
    /// An input file could not be opened or read.
    cannot_read = 3,
    /// An input was read but cannot be used: not a PNG this reader accepts,
    /// or a listing with no picture in it.
    cannot_decode = 4,
    /// An output file could not be created or written.
    cannot_write = 5,
};

var work_dir: ?std.Io.Dir = null;

/// The directory relative paths are resolved against.
///
/// On Windows this is the current directory opened again by its absolute path,
/// once, rather than the handle the process inherited: under Wine 10 a
/// relative open through the inherited handle fails with
/// OBJECT_PATH_SYNTAX_BAD, which a ten-line program reproduces, and a tool
/// that cannot open `texture.png` is no use there. If the directory cannot be
/// reopened the inherited handle is used after all. Only the tool's main
/// thread opens files, so the cache needs no lock.
fn workDir(io: std.Io) std.Io.Dir {
    if (@import("builtin").os.tag != .windows) return std.Io.Dir.cwd();
    if (work_dir) |dir| return dir;
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir = blk: {
        const len = std.process.currentPath(io, &buffer) catch break :blk std.Io.Dir.cwd();
        break :blk std.Io.Dir.openDirAbsolute(io, buffer[0..len], .{}) catch std.Io.Dir.cwd();
    };
    work_dir = dir;
    return dir;
}

fn exit(code: Exit) noreturn {
    std.process.exit(@backingInt(code));
}

/// Which exit a failure keeps. Out of memory is exit 1 wherever it happens:
/// the contract names that separately from a missing file, a rejected PNG or
/// a write that did not land, and those three keep their own codes.
fn exitFor(err: anyerror, kind: Exit) Exit {
    return if (err == error.OutOfMemory) .failed else kind;
}

/// Print the version on stdout: the version and a newline, nothing else, so a
/// caller can read it without parsing.
pub fn printVersion(io: std.Io) !void {
    try writeText(io, .stdout(), @import("build_options").version ++ "\n");
}

fn writeText(io: std.Io, file: std.Io.File, text: []const u8) !void {
    var buffer: [512]u8 = undefined;
    var writer: std.Io.File.Writer = .initStreaming(file, io, &buffer);
    try writer.interface.writeAll(text);
    try writer.interface.flush();
}

/// True when stdout is a report or a CSV row. Status lines then go to stderr,
/// so a pipe reads one document.
fn stdoutCarriesData(options: *const Options) bool {
    if (options.report) |path| if (std.mem.eql(u8, path, "-")) return true;
    if (options.csv) |path| if (std.mem.eql(u8, path, "-")) return true;
    return false;
}

/// The `wrote` line and the alpha status line. They are the stdout of a run
/// whose stdout is not already a report or a CSV row. A closed stderr must
/// not turn a finished encode into exit 1 once that document is on stdout.
fn statusLine(io: std.Io, text: []const u8, data_on_stdout: bool) !void {
    if (data_on_stdout) {
        writeText(io, .stderr(), text) catch {};
        return;
    }
    try writeText(io, .stdout(), text);
}

fn percent(part: u64, whole: u64) f64 {
    if (whole == 0) return 0.0;
    return 100.0 * @as(f64, @floatFromInt(part)) / @as(f64, @floatFromInt(whole));
}

/// The ERT settings the tool runs with: the parsed RDO options, with the
/// worker count taken from `--threads`. The pass then caps that count at 128.
/// The base encoders cap the same request at four times the CPU count.
/// Upstream feeds one OpenMP count into both and clamps only the RDO side.
fn rdoSettings(options: *const Options) ert.Settings {
    var settings = options.rdo;
    settings.threads = options.threads;
    return settings;
}

fn rdoPassesPerBlock(format: dds.Format) u64 {
    return switch (format) {
        .bc3, .bc5 => 2,
        else => 1,
    };
}

/// The lambda sweep's fixed list, upstream's `s_lambdas` in `graph_mode`.
const sweep_lambdas = [_]f32{ 0.01, 0.1, 0.25, 0.4, 0.5, 0.6, 0.75, 0.9, 1.0, 1.5, 2.0, 3.0, 4.0, 5.0, 6.0 };

/// Split a listing file into image paths: one per line, leading and trailing
/// spaces or carriage returns trimmed, blank lines skipped. Upstream's
/// `load_listing_file` does the same and has no comment syntax.
///
/// A leading BOM is the file's encoding, not part of the first name. UTF-8
/// drops the mark. UTF-16 (Notepad's "Unicode") is decoded to WTF-8, which is
/// what the path APIs take, including a lone surrogate. Bytes without a BOM
/// stay bytes: a Linux path is not required to be Unicode, and NFC and NFD
/// spellings stay distinct because they are distinct files there.
fn listingPaths(arena: std.mem.Allocator, text: []const u8) ![][]const u8 {
    const decoded = try listingText(arena, text);
    var paths = std.array_list.Managed([]const u8).init(arena);
    var lines = std.mem.splitScalar(u8, decoded, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len != 0) try paths.append(trimmed);
    }
    return paths.toOwnedSlice();
}

fn listingText(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    if (std.mem.startsWith(u8, text, "\xef\xbb\xbf")) return text[3..];
    // The mark is two bytes, so an odd length cannot be UTF-16. Leave it as
    // raw path bytes rather than failing a listing that merely starts with them.
    if (text.len < 2 or text.len % 2 != 0) return text;
    const endian: std.builtin.Endian = if (std.mem.startsWith(u8, text, "\xff\xfe"))
        .little
    else if (std.mem.startsWith(u8, text, "\xfe\xff"))
        .big
    else
        return text;
    const payload = text[2..];
    if (payload.len == 0) return payload;
    // `wtf16LeToWtf8` reads the slice as little-endian bytes, on any host.
    const units = try arena.alloc(u16, payload.len / 2);
    const dest = std.mem.sliceAsBytes(units);
    if (endian == .little) {
        @memcpy(dest, payload);
    } else {
        var i: usize = 0;
        while (i < payload.len) : (i += 2) {
            dest[i] = payload[i + 1];
            dest[i + 1] = payload[i];
        }
    }
    return std.unicode.wtf16LeToWtf8Alloc(arena, units);
}

fn checkWindowsSweepPath(path: []const u8) std.Io.Dir.PathNameError!void {
    // A listing can exceed the fixed UTF-16 buffer that Windows directory
    // I/O uses. Each WTF-8 byte contributes at most one UTF-16 code unit.
    const max_units = std.os.windows.PATH_MAX_WIDE;
    if (path.len <= max_units) return;
    const units = std.unicode.calcWtf16LeLen(path) catch return error.BadPathName;
    if (units > max_units) return error.NameTooLong;
}

/// The lambda sweep: encode each image once, run ERT at each of
/// `sweep_lambdas`, and write upstream's `graph5.csv` shape — one row per
/// lambda with the mean rate and PSNR, then each picture's own figures.
///
/// The numbers are this tool's: the rate is the zlib size of the payload and
/// the distortion is the pooled figure `--report` quotes — the colour channels
/// when the format carries them, and only the channels it carries otherwise,
/// using the source channels selected for those slots. A sweep is comparable
/// with this tool's reports and with another sweep, not byte-for-byte with the
/// original's miniz figure.
fn runSweep(init: std.process.Init, arena: std.mem.Allocator, options: *const Options) !void {
    // The listing is read through a handle so its identity is known: the sweep's
    // own output must not replace it, nor any picture it names.
    refuseReservedDevice(init.io, options.sweep.?, true);
    const list_file = workDir(init.io).openFile(init.io, options.sweep.?, .{}) catch |err| {
        failRead(init.io, options.sweep.?, err);
    };
    defer list_file.close(init.io);
    const list_identity = openFileIdentity(init.io, list_file) catch |err| {
        failRead(init.io, options.sweep.?, err);
    };
    const list_bytes = readBoundedInput(init.io, arena, list_file, max_sweep_listing_bytes) catch |err| {
        failRead(init.io, options.sweep.?, err);
    };
    const paths = try listingPaths(arena, list_bytes);
    if (paths.len == 0) {
        // Naming the file matters: an empty listing is usually a wrong path or
        // a file with only blank lines, and the bare error name would not say
        // which one the sweep read.
        printStderr(init.io, "bc7enc: --sweep {f}: no pictures in the listing\n", .{displayPath(options.sweep.?)});
        exit(.cannot_decode);
    }

    var roles = std.array_list.Managed(FileRole).init(arena);
    try roles.append(.{ .label = "Listing", .path = options.sweep.?, .identity = list_identity });

    if (options.alpha_from != null) warnAlphaInert(init.io, options);

    const files = paths.len;
    const lambdas = sweep_lambdas.len;
    const rates = try arena.alloc(f64, files * lambdas);
    const psnrs = try arena.alloc(f64, files * lambdas);

    // The process arena lives until the sweep returns, so picture bytes go in
    // scratch arenas: one image at a time, and within it only the lambda row
    // currently being scored. A listing otherwise retains every picture and
    // all fifteen of its payloads.
    var image_scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer image_scratch.deinit();
    var lambda_scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer lambda_scratch.deinit();
    var mask_image: ?image.Image = null;

    for (paths, 0..) |path, file_index| {
        _ = image_scratch.reset(.retain_capacity);
        const image_alloc = image_scratch.allocator();

        if (builtin.os.tag == .windows) {
            checkWindowsSweepPath(path) catch |err| failRead(init.io, path, err);
        }
        refuseReservedDevice(init.io, path, true);
        const file = workDir(init.io).openFile(init.io, path, .{}) catch |err| {
            failRead(init.io, path, err);
        };
        defer file.close(init.io);
        const image_identity = openFileIdentity(init.io, file) catch |err| {
            failRead(init.io, path, err);
        };
        try roles.append(.{ .label = "Image", .path = path, .identity = image_identity });
        const decoded = readOpenPng(init, image_alloc, path, file) catch |err| {
            failDecode(init.io, path, err);
        };
        const source = image.Image.init(decoded.width, decoded.height, decoded.pixels);
        if (options.alpha_from) |mask_path| {
            if (mask_image == null) {
                refuseReservedDevice(init.io, mask_path, true);
                const mask_file = workDir(init.io).openFile(init.io, mask_path, .{}) catch |err| {
                    failRead(init.io, mask_path, err);
                };
                defer mask_file.close(init.io);
                const mask_identity = openFileIdentity(init.io, mask_file) catch |err| {
                    failRead(init.io, mask_path, err);
                };
                try roles.append(.{ .label = "Mask", .path = mask_path, .identity = mask_identity });
                const mask = readOpenPng(init, arena, mask_path, mask_file) catch |err| {
                    failDecode(init.io, mask_path, err);
                };
                mask_image = image.Image.init(mask.width, mask.height, mask.pixels);
            }
            _ = image.applyAlphaFrom(source, mask_image.?) catch |err| {
                printStderr(init.io, "bc7enc: --alpha-from {f}: {s}\n", .{ displayPath(mask_path), @errorName(err) });
                exit(.failed);
            };
        }
        if (options.flip_y) try image.flipVertically(source.pixels, source.width, source.height);
        const reference = try measurementSource(image_alloc, source.pixels, options.pixel_format, options.bc45);

        // Every sweep lambda is positive, so BC7 uses the linear metric for
        // every row, matching one run at that lambda, and BC1–BC5 ignore it.
        // The base blocks are therefore identical across the fifteen rows.
        // RDO overwrites its buffer, so each lambda copies this base. A lambda
        // that needed the other metric encodes again.
        var base_blocks: []u8 = &.{};
        var base_linear: ?bool = null;
        var block_texels: ?[]image.Rgba8 = null;

        for (sweep_lambdas, 0..) |lambda, lambda_index| {
            // A positive lambda forces the BC7 base encoders to the linear
            // metric, exactly as a single encode's `run` does and as upstream's
            // `init_encoder_params` does: its RDO scores in linear RGB and does
            // not support the perceptual metric. Building the parameters inside
            // the loop keeps a sweep row equal to a single run at that lambda.
            const use_linear = options.pixel_format == .bc7 and lambda > 0.0;
            if (base_linear == null or base_linear.? != use_linear) {
                const metric: bc7e.Metric = if (use_linear) .linear else options.metric;
                const chosen = presetParams(options.preset, metric);
                var scalar_params: bc7enc.Params = undefined;
                const bc7_options: Bc7Options = if (options.bc7_encoder == .scalar) blk: {
                    scalar_params = scalarEncoderParams(options, metric);
                    break :blk .{ .encoder = .scalar, .params = &chosen, .scalar = &scalar_params };
                } else .{ .encoder = .bc7e, .params = &chosen };
                base_blocks = try encodeLevel(image_alloc, source, options.pixel_format, bc7_options, options.threads, options.bc1, options.bc45);
                base_linear = use_linear;
            }

            _ = lambda_scratch.reset(.retain_capacity);
            const lambda_alloc = lambda_scratch.allocator();
            const blocks = try lambda_alloc.dupe(u8, base_blocks);
            if (lambda > 0.0) {
                var settings = options.rdo;
                settings.lambda = lambda;
                settings.threads = options.threads;
                if (block_texels == null) block_texels = try buildBlockTexels(image_alloc, source);
                const modified = ert.applyLevel(
                    lambda_alloc,
                    blocks,
                    block_texels.?,
                    @intCast((source.width + 3) / 4),
                    @intCast((source.height + 3) / 4),
                    ertFormat(options.pixel_format),
                    settings,
                    .{ .allow_3color = options.bc1.allow_3color, .transparent_black = options.bc1.transparent_black, .approx = ertApprox(options.bc1.approx) },
                ) catch |err| {
                    printStderr(init.io, "bc7enc: --sweep {f}: {s}\n", .{ displayPath(path), @errorName(err) });
                    exit(.failed);
                };
                if (settings.debug_output) {
                    const passes_per_block = rdoPassesPerBlock(options.pixel_format);
                    const passes = @as(u64, blocks.len / dds.blockBytes(options.pixel_format)) * passes_per_block;
                    const line = try std.fmt.allocPrint(lambda_alloc, "rdo: sweep {f}, lambda {d:.6}: modified {d}/{d} {s} ({d:.2}%)\n", .{
                        displayPath(path),
                        lambda,
                        modified,
                        passes,
                        if (passes_per_block == 2) "block components" else "blocks",
                        percent(modified, passes),
                    });
                    try writeText(init.io, .stderr(), line);
                }
            }
            const pixels = try decodeTopLevel(lambda_alloc, source, options.pixel_format, blocks, options.bc1);
            const m = report.metrics(reference, pixels);
            const deflate_bytes = try report.deflateSize(lambda_alloc, blocks);
            const texels_count = paddedTexels(source);
            rates[file_index * lambdas + lambda_index] = if (texels_count == 0)
                0.0
            else
                @as(f64, @floatFromInt(@as(u128, deflate_bytes) * 8)) / @as(f64, @floatFromInt(texels_count));
            psnrs[file_index * lambdas + lambda_index] =
                report.pooledColourPsnr(m, report.carriedChannels(options.pixel_format));
        }
    }

    var buffer: [4096]u8 = undefined;
    if (options.report) |path| {
        if (std.mem.eql(u8, path, "-")) {
            var stdout_writer: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &buffer);
            writeSweepCsv(&stdout_writer.interface, paths, rates, psnrs) catch |err| failWrite(init.io, "stdout", err);
            stdout_writer.interface.flush() catch |err| failWrite(init.io, "stdout", err);
        } else {
            // Created without truncating, checked against every file the sweep
            // read, and only then emptied: a sweep output that names the listing
            // or one of its pictures would destroy the input it just measured.
            refuseReservedDevice(init.io, path, false);
            const file = openOutputFile(init.io, path) catch |err| {
                failWrite(init.io, path, err);
            };
            defer file.close(init.io);
            const identity = openFileIdentity(init.io, file) catch |err| {
                failWrite(init.io, path, err);
            };
            refuseRoleCollision(arena, init.io, "Sweep", path, identity, roles.items);
            const regular = isRegularFile(init.io, file) catch |err| failWrite(init.io, path, err);
            rewriteOutput(init.io, file, path, regular, writeSweepCsv, .{ paths, rates, psnrs }) catch |err| {
                failWrite(init.io, path, err);
            };
            const line = try std.fmt.allocPrint(arena, "wrote {f}: {d} picture(s), {d} lambda(s)\n", .{
                displayPath(path),
                files,
                sweep_lambdas.len,
            });
            try writeText(init.io, .stdout(), line);
        }
    } else {
        var stdout_writer: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &buffer);
        writeSweepCsv(&stdout_writer.interface, paths, rates, psnrs) catch |err| failWrite(init.io, "stdout", err);
        stdout_writer.interface.flush() catch |err| failWrite(init.io, "stdout", err);
    }
}

/// The CSV, in upstream's `graph5.csv` shape and precision.
fn writeSweepCsv(writer: *std.Io.Writer, paths: []const []const u8, rates: []const f64, psnrs: []const f64) !void {
    try writer.print("lambda, avg_rate, avg_psnr", .{});
    for (paths) |path| {
        const name = std.fs.path.basename(path);
        // A basename is a field. `café,shot.png` would otherwise add a column
        // and shift every rate onto the wrong header. Plain names stay
        // unquoted, which is the shape the contract shows.
        try writer.writeByte(',');
        try writeCsvField(writer, name, "", " Rate");
        try writer.writeByte(',');
        try writeCsvField(writer, name, " ", " PSNR");
    }
    try writer.writeByte('\n');

    const files = paths.len;
    const lambdas = sweep_lambdas.len;
    for (sweep_lambdas, 0..) |lambda, lambda_index| {
        try writer.print("{d:.6}", .{lambda});
        var total_rate: f64 = 0.0;
        var total_psnr: f64 = 0.0;
        for (0..files) |file_index| {
            total_rate += rates[file_index * lambdas + lambda_index];
            total_psnr += psnrs[file_index * lambdas + lambda_index];
        }
        try writer.print(",{d:.6},{d:.6}", .{ total_rate / @as(f64, @floatFromInt(files)), total_psnr / @as(f64, @floatFromInt(files)) });
        for (0..files) |file_index| {
            try writer.print(",{d:.6},{d:.6}", .{ rates[file_index * lambdas + lambda_index], psnrs[file_index * lambdas + lambda_index] });
        }
        try writer.writeByte('\n');
    }
}

/// One CSV field, `prefix ++ name ++ suffix`. A name with a comma, quote, or
/// line break is quoted and its quotes doubled, so the field stays one column.
/// The quote is the first byte of the field: a space before it would be data,
/// and the comma inside would split the column anyway.
fn writeCsvField(writer: *std.Io.Writer, name: []const u8, prefix: []const u8, suffix: []const u8) !void {
    if (std.mem.indexOfAny(u8, name, ",\"\r\n") == null) {
        try writer.writeAll(prefix);
        try writeDisplayPath(name, writer);
        try writer.writeAll(suffix);
        return;
    }
    try writer.writeByte('"');
    try writer.writeAll(prefix);
    var rest = name;
    while (std.mem.indexOfScalar(u8, rest, '"')) |at| {
        try writeDisplayPath(rest[0..at], writer);
        try writer.writeAll("\"\"");
        rest = rest[at + 1 ..];
    }
    try writeDisplayPath(rest, writer);
    try writer.writeAll(suffix);
    try writer.writeByte('"');
}

fn ertFormat(format: texture.Format) ert.Format {
    return switch (format) {
        .bc1, .bc1_rgba => .bc1,
        .bc3 => .bc3,
        .bc4 => .bc4,
        .bc5 => .bc5,
        .bc7 => .bc7,
    };
}

fn presetParams(preset: u8, metric: bc7e.Metric) bc7e.Params {
    return switch (preset) {
        0 => bc7e.Params.ultrafast(metric),
        1 => bc7e.Params.veryfast(metric),
        2 => bc7e.Params.fast(metric),
        3 => bc7e.Params.basic(metric),
        4 => bc7e.Params.slow(metric),
        5 => bc7e.Params.veryslow(metric),
        else => bc7e.Params.slowest(metric),
    };
}

fn presetFromName(name: []const u8) ?u8 {
    const names = [_][]const u8{ "ultrafast", "veryfast", "fast", "basic", "slow", "veryslow", "slowest" };
    for (names, 0..) |candidate, i| {
        if (std.mem.eql(u8, name, candidate)) return @intCast(i);
    }
    return null;
}

fn displayPath(path: []const u8) std.fmt.Alt([]const u8, writeDisplayPath) {
    return .{ .data = path };
}

fn writeDisplayPath(path: []const u8, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    var start: usize = 0;
    for (path, 0..) |byte, index| {
        if (!std.ascii.isControl(byte)) continue;
        try writer.writeAll(path[start..index]);
        try writer.print("{f}", .{std.ascii.hexEscape(path[index..][0..1], .lower)});
        start = index + 1;
    }
    try writer.writeAll(path[start..]);
}

fn printStderr(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    var buffer: [512]u8 = undefined;
    var file: std.Io.File.Writer = .initStreaming(.stderr(), io, &buffer);
    file.interface.print(fmt, args) catch {};
    file.interface.flush() catch {};
}

/// Exit 2. The usage text is part of that code: a caller branches on the code,
/// and a closed stdout must not turn a bad argument into exit 1.
fn failUsage(io: std.Io, comptime fmt: []const u8, args: anytype) noreturn {
    writeText(io, .stdout(), help_text) catch {};
    printStderr(io, fmt, args);
    exit(.usage);
}

/// Report a failed output write with the path, then exit 5
/// (`Exit.cannot_write`). A bare error name leaves the user guessing which
/// file the tool could not write.
fn failWrite(io: std.Io, path: []const u8, err: anyerror) noreturn {
    printStderr(io, "bc7enc: cannot write {f}: {s}\n", .{ displayPath(path), @errorName(err) });
    exit(exitFor(err, .cannot_write));
}

fn bufferedWriteError(writer: *const std.Io.File.Writer) anyerror {
    if (writer.err) |err| return err;
    if (writer.seek_err) |err| return err;
    return error.WriteFailed;
}

fn ambiguousWindowsOutputName(path: []const u8) bool {
    // Ordinary absolute paths can lose trailing dots and spaces during open.
    // Atomic publication looks up the basename relative to the parent and
    // can keep those characters, pointing the two operations at different files.
    const name = std.fs.path.basenameWindows(path);
    if (std.mem.trimEnd(u8, name, ". ").len == name.len) return false;
    return !std.mem.startsWith(u8, path, "\\\\?\\") and !std.os.windows.hasCommonNtPrefix(u8, path);
}

fn openOutputFile(io: std.Io, path: []const u8) std.Io.File.OpenError!std.Io.File {
    if (builtin.os.tag == .windows and ambiguousWindowsOutputName(path)) return error.BadPathName;
    // Windows needs read access to query file identity and kind on this handle.
    return workDir(io).createFile(io, path, .{ .read = builtin.os.tag == .windows, .truncate = false });
}

/// Put a regular file back to `length` after a write that stopped early.
/// `writeAll` and `writePositionalAll` can return once some of the bytes are
/// already on disk, and the next reader treats that tail as the finished
/// file: a CSV row torn mid-line, or a container whose header names a payload
/// that is not there. A pipe has nothing to restore. A restore that itself
/// fails is named before the write error, because the tail is then still there.
fn undoShortWrite(io: std.Io, file: std.Io.File, path: []const u8, length: u64) void {
    const regular = isRegularFile(io, file) catch |err| {
        printStderr(io, "bc7enc: {f} may be short: cannot stat it to undo the write: {s}\n", .{ displayPath(path), @errorName(err) });
        return;
    };
    if (!regular) return;
    file.setLength(io, length) catch |err| {
        printStderr(io, "bc7enc: {f} may be short: cannot restore its length: {s}\n", .{ displayPath(path), @errorName(err) });
    };
}

/// The bytes a reader will see: the header parser accepts them, the declared
/// format and dimensions are the ones encoded, and each level's payload is
/// those blocks and nothing after them.
fn checkContainer(
    bytes: []const u8,
    container: OutputFormat,
    format: texture.Format,
    srgb: bool,
    levels: []const texture.Level,
) !void {
    if (levels.len == 0) return error.NoLevels;
    switch (container) {
        .dds => {
            const header = try dds.parseHeader(bytes);
            if (header.dxgi_format != dds.dxgiFormat(format, srgb)) return error.BadHeader;
            if (header.width != levels[0].width or header.height != levels[0].height) return error.LengthMismatch;
            if (header.mip_count != levels.len) return error.BadMipCount;
            var offset: usize = dds.data_offset;
            for (levels) |level| {
                if (offset > bytes.len or level.blocks.len > bytes.len - offset) return error.Truncated;
                if (!std.mem.eql(u8, bytes[offset..][0..level.blocks.len], level.blocks)) return error.LengthMismatch;
                offset += level.blocks.len;
            }
            if (offset != bytes.len) return error.LengthMismatch;
        },
        .ktx2 => {
            const header = try ktx2.parseHeader(bytes);
            if (header.vk_format != ktx2.vkFormat(format, srgb)) return error.BadHeader;
            if (header.width != levels[0].width or header.height != levels[0].height) return error.LengthMismatch;
            if (header.level_count != levels.len) return error.BadMipCount;
            const align_to = @max(@as(usize, 4), texture.blockBytes(format));
            // Index order is the reverse of payload order. Walk back from EOF.
            var level_end = bytes.len;
            for (levels, 0..) |level, index| {
                const entry = ktx2.header_size + index * ktx2.level_index_size;
                if (entry > bytes.len or ktx2.level_index_size > bytes.len - entry) return error.Truncated;
                const offset: usize = std.math.cast(usize, std.mem.readInt(u64, bytes[entry..][0..8], .little)) orelse return error.BadHeader;
                const length: usize = std.math.cast(usize, std.mem.readInt(u64, bytes[entry + 8 ..][0..8], .little)) orelse return error.BadHeader;
                const stored: usize = std.math.cast(usize, std.mem.readInt(u64, bytes[entry + 16 ..][0..8], .little)) orelse return error.BadHeader;
                if (length != level.blocks.len or stored != length) return error.LengthMismatch;
                if (offset < header.base_data or offset % align_to != 0) return error.BadHeader;
                if (offset > bytes.len or length > bytes.len - offset) return error.Truncated;
                if (offset + length != level_end) return error.LengthMismatch;
                if (!std.mem.eql(u8, bytes[offset..][0..length], level.blocks)) return error.LengthMismatch;
                level_end = offset;
            }
            if (level_end - header.base_data >= align_to) return error.LengthMismatch;
        },
    }
}

/// Write `bytes` beside `dest`, verify the staged file byte for byte and
/// check the verified container with `checkContainer`. Sync the staged file
/// and recheck `expected`, the destination's identity from the alias check,
/// before renaming over `dest`.
fn publishRegularFile(
    io: std.Io,
    dir: std.Io.Dir,
    dest: []const u8,
    bytes: []const u8,
    expected: FileIdentity,
    dest_permissions: std.Io.File.Permissions,
    container: OutputFormat,
    format: texture.Format,
    srgb: bool,
    levels: []const texture.Level,
) !void {
    const Permissions = std.Io.File.Permissions;
    // The staged file is visible before the rename and keeps its mode after
    // publication. Creating it with the default mode can expose an output
    // whose existing POSIX permissions were more restrictive.
    const permissions: Permissions = if (comptime @hasDecl(Permissions, "toMode"))
        .fromMode(dest_permissions.toMode() & Permissions.default_file.toMode())
    else
        .default_file;
    var atomic = try dir.createFileAtomic(io, dest, .{ .replace = true, .permissions = permissions });
    defer atomic.deinit(io);
    if (!atomic.file_exists) return error.LengthMismatch;
    const tmp_name = std.fmt.hex(atomic.file_basename_hex);
    var read_file: ?std.Io.File = null;
    defer if (read_file) |file| file.close(io);
    if (comptime @hasDecl(Permissions, "toMode")) {
        const mode = (try atomic.file.stat(io)).permissions.toMode();
        if (mode & 0o400 == 0) {
            // Acquire the readback handle while the staging file is empty.
            // Restore the mode, including the umask, before writing any data.
            try atomic.file.setPermissions(io, .fromMode(mode | 0o400));
            read_file = try atomic.dir.openFile(io, &tmp_name, .{});
            try atomic.file.setPermissions(io, .fromMode(mode));
        }
    }
    try atomic.file.writePositionalAll(io, bytes, 0);
    if (read_file == null) read_file = try atomic.dir.openFile(io, &tmp_name, .{});
    const staged = read_file.?;
    // On Windows the write-only atomic handle cannot query file attributes.
    if ((try staged.stat(io)).size != bytes.len) return error.LengthMismatch;
    var readback: [64 * 1024]u8 = undefined;
    var offset: usize = 0;
    while (offset < bytes.len) {
        const chunk = readback[0..@min(readback.len, bytes.len - offset)];
        const got = try staged.readPositionalAll(io, chunk, offset);
        if (got != chunk.len or !std.mem.eql(u8, chunk, bytes[offset..][0..chunk.len])) return error.LengthMismatch;
        offset += chunk.len;
    }
    // The file matched every byte, so parse the verified bytes in memory.
    try checkContainer(bytes, container, format, srgb, levels);
    // Drop this handle before the rename. Windows refuses to replace a file
    // another handle still has open.
    staged.close(io);
    read_file = null;
    try atomic.file.sync(io);

    // Use the same directory handle as the rename even if the parent path
    // now resolves to a different directory.
    if (regularOutputIdentity(io, atomic.dir, atomic.dest_sub_path)) |now| {
        if (!FileIdentity.unchanged(expected, now)) return error.OutputChanged;
    } else |err| switch (err) {
        error.FileNotFound => return atomic.link(io) catch |link_err| switch (link_err) {
            error.PathAlreadyExists => error.OutputChanged,
            else => |e| e,
        },
        else => |e| return e,
    }
    try atomic.replace(io);
}

fn failRead(io: std.Io, path: []const u8, err: anyerror) noreturn {
    printStderr(io, "bc7enc: cannot read {f}: {s}\n", .{ displayPath(path), @errorName(err) });
    exit(exitFor(err, .cannot_read));
}

/// Whether `--alpha-from` can change the bytes this run writes. BC3 and BC7
/// store alpha. BC1 stores punch-through only when one of its flags is set.
/// BC4 and BC5 have no alpha channel, but they encode the source channel the
/// user named, so a mask pasted into alpha still changes the block when that
/// channel is alpha. `warnAlphaInert` reports the other case before encoding:
/// the mask has already been pasted, and the warning is that the encoder will
/// not read it.
fn alphaCarried(options: *const Options) bool {
    return switch (options.pixel_format) {
        .bc4 => options.bc45.bc4_channel == 3,
        .bc5 => options.bc45.bc5_chan0 == 3 or options.bc45.bc5_chan1 == 3,
        .bc1 => options.bc1.allow_3color or options.bc1.transparent_black,
        .bc1_rgba, .bc3, .bc7 => true,
    };
}

fn warnAlphaInert(io: std.Io, options: *const Options) void {
    if (alphaCarried(options)) return;
    const name = switch (options.pixel_format) {
        .bc4 => "bc4",
        .bc5 => "bc5",
        .bc1 => "bc1 without --bc1-3color or --bc1-transparent-black",
        .bc1_rgba, .bc3, .bc7 => unreachable,
    };
    printStderr(io, "bc7enc: warning: --alpha-from has no effect on {s}, which stores no alpha\n", .{name});
}

/// A file that was read but is not a PNG this reader accepts. The name alone
/// would leave a batch run without the file that failed, so the path is named
/// here the way `failRead` names it.
fn failDecode(io: std.Io, path: []const u8, err: anyerror) noreturn {
    printStderr(io, "bc7enc: cannot decode {f}: {s}\n", .{ displayPath(path), @errorName(err) });
    exit(exitFor(err, .cannot_decode));
}

fn lockOutput(io: std.Io, file: std.Io.File, path: []const u8) !bool {
    file.lock(io, .exclusive) catch |err| switch (err) {
        error.FileLocksUnsupported => {
            printStderr(io, "bc7enc: warning: cannot lock {f}: FileLocksUnsupported; concurrent runs sharing it may lose data\n", .{displayPath(path)});
            return false;
        },
        else => return err,
    };
    return true;
}

/// Keep the truncate, write and any rollback under the same lock. A second
/// writer can otherwise truncate between writes or leave a tail from a longer
/// output. Devices and pipes have no regular file contents to replace.
fn rewriteOutput(io: std.Io, file: std.Io.File, path: []const u8, regular: bool, comptime write: anytype, args: anytype) !void {
    const locked = if (regular) try lockOutput(io, file, path) else false;
    defer if (locked) file.unlock(io);
    if (regular) try file.setLength(io, 0);
    errdefer if (regular) undoShortWrite(io, file, path, 0);

    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);
    @call(.auto, write, .{&writer.interface} ++ args) catch |err| {
        if (err == error.WriteFailed) return bufferedWriteError(&writer);
        return err;
    };
    writer.interface.flush() catch return bufferedWriteError(&writer);
}

/// Append at the current file size under the same lock as in-place rewrites.
/// Two runs that both observe the same size would write at the same offset.
fn appendCsvRow(io: std.Io, file: std.Io.File, path: []const u8, row: []const u8) void {
    const locked = lockOutput(io, file, path) catch |err| failWrite(io, path, err);
    defer if (locked) file.unlock(io);

    const size = (file.stat(io) catch |err| failWrite(io, path, err)).size;
    // `writePositionalAll` advances as it goes and returns on the first failed
    // chunk, so a short write leaves a torn row. The next run stats that
    // length and appends after it. Put the end back before reporting.
    file.writePositionalAll(io, row, size) catch |err| {
        undoShortWrite(io, file, path, size);
        failWrite(io, path, err);
    };
}

fn readBoundedInput(io: std.Io, allocator: std.mem.Allocator, file: std.Io.File, max_bytes: usize) ![]u8 {
    if (file.stat(io) catch null) |stat| {
        if (stat.kind == .file and stat.size > max_bytes) return error.StreamTooLong;
    }
    // Streams may have no reported size, and regular files can grow after stat.
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    return reader.interface.allocRemaining(allocator, .limited(max_bytes)) catch |err| {
        if (err == error.ReadFailed) {
            if (reader.err) |cause| return cause;
            if (reader.seek_err) |cause| return cause;
        }
        return err;
    };
}

/// Read and decode an already-open PNG. A read failure reports the path and
/// exits; a decode failure is returned so the caller's error name says which
/// part of the file was wrong. The caller owns the handle, so its identity
/// stays comparable with the files the run will write.
fn readOpenPng(init: std.process.Init, arena: std.mem.Allocator, path: []const u8, file: std.Io.File) !png.DecodedImage {
    // The file bytes die with this arena. The process arena would keep them:
    // it only reclaims its latest allocation, and the decoded pixels are
    // allocated after the file.
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const bytes = readBoundedInput(init.io, scratch.allocator(), file, max_png_input_bytes) catch |err| {
        failRead(init.io, path, err);
    };
    return png.decode(arena, bytes);
}

fn parseOnOff(value: []const u8) ?bool {
    if (std.mem.eql(u8, value, "on")) return true;
    if (std.mem.eql(u8, value, "off")) return false;
    return null;
}

fn parseFinite(value: []const u8) ?f32 {
    const parsed = std.fmt.parseFloat(f32, value) catch return null;
    if (!std.math.isFinite(parsed)) return null;
    return parsed;
}

/// A file's filesystem identity. Two paths that name one file must be refused,
/// whether they are the same spelling, a symbolic link, a hard link, or an
/// aliased parent directory.
const FileIdentity = struct {
    device: u64,
    inode: u64,

    fn eql(a: FileIdentity, b: FileIdentity) bool {
        // Zero is not an inode. FAT and exFAT set every file's
        // FILE_INTERNAL_INFORMATION.IndexNumber to 0, and off Linux this
        // process records device 0, so 0 == 0 would refuse every output on
        // those volumes as the input. `sameFile` compares resolved paths
        // in that case. A non-zero inode shared across filesystems can
        // only cause a refusal, never a missed alias on one filesystem.
        if (a.inode == 0 or b.inode == 0) return false;
        return a.device == b.device and a.inode == b.inode;
    }

    /// Whether `now` is still the file `expected` identified, checked before
    /// the rename that publishes a container. Different non-zero inodes mean
    /// the path was replaced, so the previous file is left in place. An inode
    /// of 0 is not an identity: FAT and exFAT report 0 for every file, and
    /// `eql` therefore never matches it. Two zeros on one device stay
    /// unchanged, so a write on that volume still finishes. A zero beside a
    /// real inode, or two zeros on different devices, is a replacement.
    fn unchanged(expected: FileIdentity, now: FileIdentity) bool {
        if (expected.inode == 0 or now.inode == 0) {
            return expected.inode == now.inode and expected.device == now.device;
        }
        return expected.eql(now);
    }

    /// Whether `now` is still the file `expected` was read from.
    /// `eql` is the alias check: inode 0 must not match a different path.
    /// Reopening the destination is the other question. FAT and exFAT report
    /// 0 for that same file, and treating the pair as a change refuses the
    /// rename (`OutputChanged`) after a successful encode.
    fn identityStill(now: FileIdentity, expected: FileIdentity) bool {
        // Both reads failed to name a file. The path was opened and then
        // opened again, so this is that file; `eql` would call it a change
        // and `publishRegularFile` would refuse to rename the container.
        // A different device, or one real inode, is a replacement.
        if (now.inode == 0 and expected.inode == 0) return now.device == expected.device;
        return eql(now, expected);
    }
};

/// Whether `a` and `b` are one path after resolving `.` and `..`.
/// Windows compares without regard to case: FAT, exFAT and NTFS treat
/// `Texture.PNG` and `texture.png` as one file, and an inode of 0 cannot
/// say so. Other systems keep the bytes, so two names that differ only by
/// case stay two files on a case-sensitive volume.
fn pathsNameOneFile(allocator: std.mem.Allocator, a: []const u8, b: []const u8) !bool {
    const left = try std.fs.path.resolveAlloc(allocator, &.{a});
    defer allocator.free(left);
    const right = try std.fs.path.resolveAlloc(allocator, &.{b});
    defer allocator.free(right);
    if (builtin.os.tag == .windows) return std.os.windows.eqlIgnoreCaseWtf8(left, right);
    return std.mem.eql(u8, left, right);
}

fn pathsMatchBeforeOpen(allocator: std.mem.Allocator, a: []const u8, b: []const u8) !bool {
    if (std.mem.eql(u8, a, b)) return true;
    if (builtin.os.tag != .windows) {
        // On POSIX, a component before ".." can be a symlink. Only the
        // filesystem can resolve that pair, so defer to the handle checks.
        for ([_][]const u8{ a, b }) |path| {
            var components = std.mem.tokenizeScalar(u8, path, '/');
            while (components.next()) |component| {
                if (std.mem.eql(u8, component, "..")) return false;
            }
        }
    }
    return pathsNameOneFile(allocator, a, b);
}

/// Whether two opened files are one file. Matching non-zero inodes are
/// enough. An inode of 0 cannot identify a file, so the resolved paths
/// decide; that is what keeps a FAT or exFAT encode from truncating the
/// picture it just read when the output is that path under another spelling.
fn sameFile(allocator: std.mem.Allocator, a_id: FileIdentity, a_path: []const u8, b_id: FileIdentity, b_path: []const u8) !bool {
    if (FileIdentity.eql(a_id, b_id)) return true;
    if (a_id.inode != 0 and b_id.inode != 0) return false;
    return pathsNameOneFile(allocator, a_path, b_path);
}

/// Identity of an already-open file. Linux pairs the device with the inode;
/// elsewhere only the inode is available, so a cross-filesystem inode collision
/// can only cause a refusal, never a missed alias on the same filesystem.
/// An inode of 0 is left as 0 and `FileIdentity.eql` does not treat it as a match.
fn openFileIdentity(io: std.Io, file: std.Io.File) !FileIdentity {
    if (builtin.os.tag == .linux) {
        var statx: std.os.linux.Statx = undefined;
        if (std.os.linux.statx(file.handle, "", std.os.linux.AT.EMPTY_PATH, .{ .INO = true }, &statx) == 0) {
            return .{
                .device = (@as(u64, statx.dev_major) << 32) | statx.dev_minor,
                .inode = statx.ino,
            };
        }
        // An old kernel or a sandbox can refuse statx; the inode alone still
        // catches an alias on one filesystem, as the non-Linux path does.
    }
    const stat = try file.stat(io);
    return .{ .device = 0, .inode = @bitCast(stat.inode) };
}

/// Inspect the final directory entry without following a substituted symlink
/// or waiting for a writer on a substituted FIFO.
fn regularOutputIdentity(io: std.Io, dir: std.Io.Dir, path: []const u8) !FileIdentity {
    if (builtin.os.tag == .linux) {
        const file = try dir.openFile(io, path, .{ .path_only = true, .follow_symlinks = false });
        defer file.close(io);
        if ((try file.stat(io)).kind != .file) return error.OutputChanged;
        return openFileIdentity(io, file);
    }
    const stat = try dir.statFile(io, path, .{ .follow_symlinks = false });
    if (stat.kind != .file) return error.OutputChanged;
    return .{ .device = 0, .inode = @bitCast(stat.inode) };
}

/// Whether an open file is a regular file, the only kind whose length can be
/// set. Measurement outputs are truncated after the alias checks so a rewrite
/// cannot leave a tail from a previous longer run. The container is not: a
/// regular one is staged and renamed after `checkContainer` accepts it. A
/// character device, FIFO or socket has no length to set, and writing to
/// `-o /dev/null` must still work. A failed stat is returned: treating it as
/// "not a regular file" would skip that truncation and leave a tail.
fn isRegularFile(io: std.Io, file: std.Io.File) !bool {
    const stat = try file.stat(io);
    return stat.kind == .file;
}

/// Whether `path`'s final component is a Windows reserved device name.
/// `NUL.dds`, `aux.png`, `COM1` and `CON:` all are; `console.png` and `COM10`
/// are not. The check uses Windows path rules so a test on another host still
/// sees `dir\aux.png`. Callers apply it only on Windows: those names are
/// ordinary files everywhere else.
fn isReservedDeviceName(path: []const u8) bool {
    const base = std.fs.path.basenameWindows(path);
    var end = base.len;
    while (end > 0 and (base[end - 1] == '.' or base[end - 1] == ' ')) end -= 1;
    const trimmed = base[0..end];
    // The device is the text before the first dot or colon: `NUL.txt` and
    // `CON:` open the device, not a file of that name.
    const cut = std.mem.indexOfAny(u8, trimmed, ".:") orelse trimmed.len;
    const stem = trimmed[0..cut];
    if (stem.len == 0) return false;
    const names = [_][]const u8{
        "con",  "prn",  "aux",  "nul",
        "com1", "com2", "com3", "com4",
        "com5", "com6", "com7", "com8",
        "com9", "lpt1", "lpt2", "lpt3",
        "lpt4", "lpt5", "lpt6", "lpt7",
        "lpt8", "lpt9",
    };
    for (names) |name| {
        if (std.ascii.eqlIgnoreCase(stem, name)) return true;
    }
    return false;
}

/// On Windows, refuse a path whose name is a reserved device before opening
/// it. `CreateFile` would open the device: a read of `CON.png` waits on the
/// console, and the default output of `aux.png` (`aux.dds`) would receive the
/// container. Other systems keep the name as a file.
fn refuseReservedDevice(io: std.Io, path: []const u8, reading: bool) void {
    if (builtin.os.tag != .windows or !isReservedDeviceName(path)) return;
    if (reading) failRead(io, path, error.ReservedName);
    failWrite(io, path, error.ReservedName);
}

/// A file the run has opened, with the role its error message names.
const FileRole = struct {
    label: []const u8,
    path: []const u8,
    identity: FileIdentity,
};

/// Refuse a writer whose identity is any file the run already opened. The
/// message names the writer's role first, so `--report mask.png` against an
/// alpha mask reads `ReportIsAlpha`, and the caller knows which option
/// collided with what.
fn refuseRoleCollision(allocator: std.mem.Allocator, io: std.Io, writer: []const u8, writer_path: []const u8, identity: FileIdentity, roles: []const FileRole) void {
    for (roles) |role| {
        const same = sameFile(allocator, role.identity, role.path, identity, writer_path) catch |err| {
            failWrite(io, writer_path, err);
        };
        if (same) {
            failUsage(io, "bc7enc: {s}Is{s}: {f} and {f} are the same file\n", .{ writer, role.label, displayPath(writer_path), displayPath(role.path) });
        }
    }
}

fn refuseIfSame(allocator: std.mem.Allocator, io: std.Io, name: []const u8, a_id: FileIdentity, a_path: []const u8, b_id: FileIdentity, b_path: []const u8) void {
    const same = sameFile(allocator, a_id, a_path, b_id, b_path) catch |err| {
        failWrite(io, b_path, err);
    };
    if (same) refuseAlias(io, name, a_path, b_path);
}

fn refuseAlias(io: std.Io, name: []const u8, a: []const u8, b: []const u8) noreturn {
    failUsage(io, "bc7enc: {s}: {f} and {f} are the same file\n", .{ name, displayPath(a), displayPath(b) });
}

/// What the command line asked for: a run, or one of the two flags that stop
/// before any work. Returning the choice rather than exiting keeps the parser
/// testable; `run` performs the exit.
const ParsedArgs = union(enum) {
    help,
    version,
    options: Options,
};

fn parseArgs(arena: std.mem.Allocator, args: []const []const u8) !ParsedArgs {
    var options: Options = .{};
    var i: usize = 1;
    var have_output = false;

    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-o")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.output = args[i];
            have_output = true;
        } else if (std.mem.eql(u8, arg, "--unpack")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.unpack = args[i];
        } else if (std.mem.eql(u8, arg, "--alpha-from")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.alpha_from = args[i];
        } else if (std.mem.eql(u8, arg, "--unpack-level")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.unpack_level = std.fmt.parseInt(usize, args[i], 10) catch return error.BadUnpackLevel;
            if (options.unpack_level > 30) return error.BadUnpackLevel;
            options.unpack_level_set = true;
        } else if (std.mem.eql(u8, arg, "--preset")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.preset = presetFromName(args[i]) orelse return error.BadPreset;
        } else if (std.mem.eql(u8, arg, "-u")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.preset = std.fmt.parseInt(u8, args[i], 10) catch return error.BadPreset;
            if (options.preset > 6) return error.BadPreset;
        } else if (std.mem.eql(u8, arg, "--perceptual")) {
            options.metric = .perceptual;
        } else if (std.mem.eql(u8, arg, "--linear")) {
            options.metric = .linear;
        } else if (std.mem.eql(u8, arg, "--srgb")) {
            options.srgb = true;
        } else if (std.mem.eql(u8, arg, "--flip-y")) {
            options.flip_y = true;
        } else if (std.mem.eql(u8, arg, "--mips")) {
            options.mips = true;
        } else if (std.mem.eql(u8, arg, "--threads")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.threads = std.fmt.parseInt(usize, args[i], 10) catch return error.BadThreads;
        } else if (std.mem.eql(u8, arg, "--pixel-format")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.pixel_format = if (std.mem.eql(u8, args[i], "bc7"))
                .bc7
            else if (std.mem.eql(u8, args[i], "bc5"))
                .bc5
            else if (std.mem.eql(u8, args[i], "bc4"))
                .bc4
            else if (std.mem.eql(u8, args[i], "bc3"))
                .bc3
            else if (std.mem.eql(u8, args[i], "bc1"))
                .bc1
            else
                return error.BadPixelFormat;
        } else if (std.mem.eql(u8, arg, "--bc7-encoder")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.bc7_encoder = if (std.mem.eql(u8, args[i], "bc7e"))
                .bc7e
            else if (std.mem.eql(u8, args[i], "scalar"))
                .scalar
            else
                return error.BadBc7Encoder;
        } else if (std.mem.eql(u8, arg, "--reduced-entropy")) {
            options.reduced_entropy = true;
        } else if (std.mem.eql(u8, arg, "--scalar-uber")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.scalar_uber = std.fmt.parseInt(u32, args[i], 10) catch return error.BadScalarUber;
            if (options.scalar_uber > bc7enc.MAX_UBER_LEVEL) return error.BadScalarUber;
        } else if (std.mem.eql(u8, arg, "--scalar-max-partitions")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.scalar_max_partitions = std.fmt.parseInt(u32, args[i], 10) catch return error.BadScalarPartitions;
            if (options.scalar_max_partitions > bc7enc.MAX_PARTITIONS) return error.BadScalarPartitions;
        } else if (std.mem.eql(u8, arg, "--scalar-filterbank")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.scalar_filterbank = parseOnOff(args[i]) orelse return error.BadScalarFilterbank;
            options.scalar_filterbank_set = true;
        } else if (std.mem.eql(u8, arg, "--scalar-mode6-only")) {
            options.scalar_mode6_only = true;
        } else if (std.mem.eql(u8, arg, "--reduced-weight-modes")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.reduced_policy.weight_modes = parseOnOff(args[i]) orelse return error.BadReducedToggle;
            options.reduced_toggle_set = true;
        } else if (std.mem.eql(u8, arg, "--reduced-low-freq-partitions")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.reduced_policy.low_frequency_partitions = parseOnOff(args[i]) orelse return error.BadReducedToggle;
            options.reduced_toggle_set = true;
        } else if (std.mem.eql(u8, arg, "--reduced-quant-mode6")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.reduced_policy.quant_mode6_endpoints = parseOnOff(args[i]) orelse return error.BadReducedToggle;
            options.reduced_toggle_set = true;
        } else if (std.mem.eql(u8, arg, "--reduced-pbit1-weighting")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.reduced_policy.pbit1_weighting = parseOnOff(args[i]) orelse return error.BadReducedToggle;
            options.reduced_toggle_set = true;
        } else if (std.mem.eql(u8, arg, "--format")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.format = if (std.mem.eql(u8, args[i], "dds"))
                .dds
            else if (std.mem.eql(u8, args[i], "ktx2"))
                .ktx2
            else
                return error.BadFormat;
        } else if (std.mem.eql(u8, arg, "--bc1-level")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.bc1.level = std.fmt.parseInt(u8, args[i], 10) catch return error.BadBc1Level;
            // Upstream's tool takes MIN_LEVEL..MAX_LEVEL + 1: 19 is the hidden
            // exhaustive mode.
            if (options.bc1.level > rgbcx.MAX_LEVEL + 1) return error.BadBc1Level;
        } else if (std.mem.eql(u8, arg, "--bc1-3color")) {
            options.bc1.allow_3color = true;
        } else if (std.mem.eql(u8, arg, "--bc1-transparent-black")) {
            options.bc1.transparent_black = true;
        } else if (std.mem.eql(u8, arg, "--bc4-channel")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.bc45.bc4_channel = std.fmt.parseInt(usize, args[i], 10) catch return error.BadBc45Channel;
            if (options.bc45.bc4_channel > 3) return error.BadBc45Channel;
        } else if (std.mem.eql(u8, arg, "--bc5-channels")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            const pair = args[i];
            const comma = std.mem.indexOfScalar(u8, pair, ',') orelse return error.BadBc45Channel;
            options.bc45.bc5_chan0 = std.fmt.parseInt(usize, pair[0..comma], 10) catch return error.BadBc45Channel;
            options.bc45.bc5_chan1 = std.fmt.parseInt(usize, pair[comma + 1 ..], 10) catch return error.BadBc45Channel;
            if (options.bc45.bc5_chan0 > 3 or options.bc45.bc5_chan1 > 3) return error.BadBc45Channel;
        } else if (std.mem.eql(u8, arg, "--bc45-hq")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.bc45.hq = parseOnOff(args[i]) orelse return error.BadBc45Hq;
        } else if (std.mem.eql(u8, arg, "--bc45-modes")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            if (std.mem.eql(u8, args[i], "all")) {
                options.bc45.mode_flags = rgbcx.BC4_USE_ALL_MODES;
            } else if (std.mem.eql(u8, args[i], "6")) {
                options.bc45.mode_flags = rgbcx.BC4_USE_MODE6_FLAG;
            } else if (std.mem.eql(u8, args[i], "8")) {
                options.bc45.mode_flags = rgbcx.BC4_USE_MODE8_FLAG;
            } else {
                return error.BadBc45Modes;
            }
        } else if (std.mem.eql(u8, arg, "--bc45-radius")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            const radius = std.fmt.parseInt(u32, args[i], 10) catch return error.BadBc45Radius;
            // Upstream's tool clamps to 0..32; a larger search adds candidates
            // only past the point where every endpoint has been tried.
            if (radius > 32) return error.BadBc45Radius;
            options.bc45.search_radius = radius;
        } else if (std.mem.eql(u8, arg, "--bc1-approx")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.bc1.approx = std.meta.stringToEnum(rgbcx.Bc1Approx, args[i]) orelse return error.BadBc1Approx;
        } else if (std.mem.eql(u8, arg, "--rdo-lambda")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.rdo.lambda = std.fmt.parseFloat(f32, args[i]) catch return error.BadRdoLambda;
            // Upstream's tool clamps the lambda to 0..500; a value outside it
            // asks for output no upstream run produces, so refuse it.
            if (!std.math.isFinite(options.rdo.lambda) or options.rdo.lambda < 0 or options.rdo.lambda > 500) return error.BadRdoLambda;
        } else if (std.mem.eql(u8, arg, "--rdo-lookback")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.rdo.lookback_window_size = std.fmt.parseInt(u32, args[i], 10) catch return error.BadRdoLookback;
            // Upstream clamps -zc to 8..131072; the library allows wider, the
            // tool keeps to the range its reference tool can express.
            if (options.rdo.lookback_window_size < 8 or options.rdo.lookback_window_size > 131072) return error.BadRdoLookback;
        } else if (std.mem.eql(u8, arg, "--rdo-smooth-scale")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.rdo.smooth_scale = parseFinite(args[i]) orelse return error.BadRdoSmoothScale;
            if (options.rdo.smooth_scale < 1 or options.rdo.smooth_scale > 500) return error.BadRdoSmoothScale;
            options.rdo.custom_smooth_scale = true;
        } else if (std.mem.eql(u8, arg, "--rdo-max-smooth-stddev")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.rdo.max_smooth_block_std_dev = parseFinite(args[i]) orelse return error.BadRdoMaxStdDev;
            if (options.rdo.max_smooth_block_std_dev < 0.000125 or options.rdo.max_smooth_block_std_dev > 256) return error.BadRdoMaxStdDev;
        } else if (std.mem.eql(u8, arg, "--rdo-rms-ratio")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.rdo.max_allowed_rms_increase_ratio = parseFinite(args[i]) orelse return error.BadRdoRmsRatio;
            // A ratio of zero or less is rejected by ERT itself; refuse it at
            // the option so the message names the argument.
            if (options.rdo.max_allowed_rms_increase_ratio <= 0) return error.BadRdoRmsRatio;
        } else if (std.mem.eql(u8, arg, "--rdo-two-matches")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.rdo.try_two_matches = parseOnOff(args[i]) orelse return error.BadRdoToggle;
        } else if (std.mem.eql(u8, arg, "--rdo-relative")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.rdo.allow_relative_movement = parseOnOff(args[i]) orelse return error.BadRdoToggle;
        } else if (std.mem.eql(u8, arg, "--rdo-skip-zero")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.rdo.skip_zero_mse_blocks = parseOnOff(args[i]) orelse return error.BadRdoToggle;
        } else if (std.mem.eql(u8, arg, "--rdo-ultrasmooth")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.rdo.ultrasmooth = parseOnOff(args[i]) orelse return error.BadRdoToggle;
        } else if (std.mem.eql(u8, arg, "--rdo-debug")) {
            options.rdo.debug_output = true;
        } else if (std.mem.eql(u8, arg, "--rdo-sequential")) {
            // Upstream's -zt: one pass, so the bytes are the sequential ones.
            options.rdo.multithreading = false;
        } else if (std.mem.eql(u8, arg, "--report")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.report = args[i];
        } else if (std.mem.eql(u8, arg, "--sweep")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.sweep = args[i];
        } else if (std.mem.eql(u8, arg, "--csv")) {
            i += 1;
            if (i >= args.len) return error.MissingValue;
            options.csv = args[i];
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "help")) {
            // The help and version flags are honoured wherever they appear,
            // not only as the first argument: listing them as options and then
            // rejecting `bc7enc a.png --help` as an unknown option is a lie.
            // They are matched here rather than by scanning argv, so a value
            // such as `-o --help` is still a filename.
            return .help;
        } else if (std.mem.eql(u8, arg, "--version") or std.mem.eql(u8, arg, "version")) {
            return .version;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return error.UnknownOption;
        } else if (options.input.len == 0) {
            options.input = arg;
        } else {
            return error.TooManyInputs;
        }
    }

    // A sweep reads its pictures from the listing, so it needs no positional
    // input and writes no container: its only output is the CSV, which goes to
    // `--report`. Options that belong to a single-image run are refused rather
    // than silently ignored: a user who passes `-o` or `--mips` expects a
    // container, and a `--csv` would compete with the sweep's own rows.
    // Encoder and unpack constraints are not about the container, so a sweep
    // is held to them too. Checked before the sweep return: otherwise
    // `--reduced-entropy` without the scalar BC7 encoder, or `--unpack-level`
    // without `--unpack`, is an error on a single run and a silent no-op on a
    // sweep.
    if (options.reduced_entropy) {
        if (options.bc7_encoder != .scalar) return error.ReducedEntropyNeedsScalar;
        if (options.pixel_format != .bc7) return error.ReducedEntropyNeedsBc7;
    } else if (options.reduced_toggle_set) {
        // Upstream's -zw/-zp/-zq/-zo sit inside its `-e` branch, so without
        // reduced entropy they would change nothing. Refusing them says so.
        return error.ReducedToggleNeedsReducedEntropy;
    }
    if (options.unpack_level_set and options.unpack == null) return error.UnpackLevelNeedsUnpack;
    if (options.unpack_level > 0 and !options.mips) return error.UnpackLevelNeedsMips;
    if (options.sweep != null) {
        if (options.input.len != 0) return error.SweepTakesNoInput;
        if (options.unpack != null) return error.SweepWritesNoContainer;
        if (have_output) return error.SweepWritesNoContainer;
        if (options.mips) return error.SweepTakesNoMips;
        if (options.csv != null) return error.SweepTakesNoCsv;
        return .{ .options = options };
    }
    if (options.input.len == 0) return error.MissingInput;
    if (!have_output) {
        const extension = if (options.format == .ktx2) ".ktx2" else ".dds";
        options.output = try defaultOutput(arena, options.input, extension);
    }
    // Writing the container over the source would destroy a file the tool has
    // already read, and the user would have no PNG left. Compare resolved
    // paths too: `texture.png` and `./texture.png` are one file, and on
    // Windows so are `texture.png` and `Texture.PNG`. The alpha mask is a
    // file the run reads, so an output over it is refused the same way;
    // the *input* may be its own mask, which just copies its green channel into
    // its alpha.
    if (try pathsMatchBeforeOpen(arena, options.input, options.output)) return error.InputIsOutput;
    if (options.alpha_from) |alpha| {
        if (try pathsMatchBeforeOpen(arena, alpha, options.output)) return error.AlphaIsOutput;
        if (options.unpack) |unpack| {
            if (try pathsMatchBeforeOpen(arena, alpha, unpack)) return error.AlphaIsUnpack;
        }
    }
    if (options.unpack) |unpack| {
        // The unpacked PNG must not overwrite the source or the container it
        // was decoded from.
        if (try pathsMatchBeforeOpen(arena, unpack, options.input)) return error.InputIsOutput;
        if (try pathsMatchBeforeOpen(arena, unpack, options.output)) return error.UnpackIsOutput;
    }
    return .{ .options = options };
}

fn inferFormat(path: []const u8) OutputFormat {
    // `.ktx` means KTX1 to a reader, and this writer has no KTX1. An explicit
    // `--format ktx2` is honoured whatever the name, as any explicit option is.
    // The suffix is compared without regard to case: Windows and macOS treat
    // `out.ktx2` and `out.KTX2` as one file, and a case-sensitive check would
    // write a DDS payload under that name.
    const suffix = ".ktx2";
    if (path.len >= suffix.len and std.ascii.eqlIgnoreCase(path[path.len - suffix.len ..], suffix)) return .ktx2;
    return .dds;
}

fn defaultOutput(allocator: std.mem.Allocator, input: []const u8, extension: []const u8) ![]u8 {
    const stem = std.mem.cutSuffix(u8, input, std.fs.path.extension(input)) orelse input;
    return std.fmt.allocPrint(allocator, "{s}{s}", .{ stem, extension });
}

const extractBlock = image.extractBlock;
const buildBlockTexels = image.blockTexels;

/// Encode one image level in the requested block format, in block-major order.
const BlockJob = struct {
    img: image.Image,
    format: texture.Format,
    bc1: Bc1Options,
    bc45: Bc45Options,
    blocks: []u8,
    blocks_x: usize,
    block_bytes: usize,
};

fn encodeBlockAt(job: *const BlockJob, index: usize) void {
    const bx = index % job.blocks_x;
    const by = index / job.blocks_x;
    const block = extractBlock(job.img, bx, by);
    const at = index * job.block_bytes;
    switch (job.format) {
        .bc4 => {
            var red: [16]u8 = undefined;
            for (block, 0..) |pixel, i| red[i] = pixel[job.bc45.bc4_channel];
            const encoded = if (job.bc45.hq)
                rgbcx.encodeBc4Hq(&red, job.bc45.search_radius, job.bc45.mode_flags, null).block
            else
                rgbcx.encodeBc4Basic(&red);
            @memcpy(job.blocks[at..][0..8], &encoded);
        },
        .bc5 => {
            const encoded = if (job.bc45.hq)
                rgbcx.encodeBc5Hq(&block, job.bc45.bc5_chan0, job.bc45.bc5_chan1, job.bc45.search_radius, job.bc45.mode_flags)
            else
                rgbcx.encodeBc5Basic(&block, job.bc45.bc5_chan0, job.bc45.bc5_chan1);
            @memcpy(job.blocks[at..][0..16], &encoded);
        },
        .bc1, .bc1_rgba => {
            const encoded = rgbcx.encodeBc1(job.bc1.level, &block, job.bc1.allow_3color, job.bc1.transparent_black);
            @memcpy(job.blocks[at..][0..8], &encoded);
        },
        .bc3 => {
            const encoded = if (job.bc45.hq)
                rgbcx.encodeBc3(job.bc1.level, &block, job.bc45.search_radius, job.bc45.mode_flags)
            else
                rgbcx.encodeBc3Basic(job.bc1.level, &block);
            @memcpy(job.blocks[at..][0..16], &encoded);
        },
        .bc7 => unreachable,
    }
}

fn encodeBlockRange(job: *const BlockJob, start: usize, end: usize) void {
    var index = start;
    while (index < end) : (index += 1) encodeBlockAt(job, index);
}

fn mulDiv(a: usize, b: usize, d: usize) usize {
    // `a * b / d` for a nonzero `d`. Widened so a level whose block count fits
    // still splits across workers: `count * nthreads` does not fit `usize` once
    // the count is past `2^64 / nthreads`, and a wrapping product would encode
    // one band twice and leave another untouched.
    return @intCast((@as(u128, a) * b) / d);
}

/// The worker count a request resolves to: one per CPU when the request is
/// zero, then capped at four times the CPU count and at the block count. The
/// base encoders apply the same rule; it is the guard against a mistyped
/// `--threads`, and their bytes do not depend on it. The RDO pass caps
/// differently — its own cap is upstream's 128, and its split does change the
/// bytes (see `ert.Settings`).
fn workerCount(requested: usize, count: usize, cpu_count: usize) usize {
    const base = if (requested == 0) cpu_count else requested;
    const ceiling = @max(cpu_count, 1) * 4;
    return @max(@min(base, @min(ceiling, count)), 1);
}

/// Encode BC1/BC3/BC4/BC5 blocks over `threads` workers, splitting the block
/// index range. A spawn failure joins the workers already started and returns
/// the error; a block already written by a started worker stays written.
fn encodeBlocks(allocator: std.mem.Allocator, job: *const BlockJob, count: usize, threads: usize) !void {
    const cpu_count = std.Thread.getCpuCount() catch 1;
    const nthreads = workerCount(threads, count, cpu_count);
    if (nthreads <= 1) {
        encodeBlockRange(job, 0, count);
        return;
    }

    const workers = try allocator.alloc(std.Thread, nthreads - 1);
    defer allocator.free(workers);

    var spawned: usize = 0;
    errdefer for (workers[0..spawned]) |worker_thread| worker_thread.join();

    var t: usize = 0;
    while (t + 1 < nthreads) : (t += 1) {
        const start = mulDiv(count, t, nthreads);
        const end = mulDiv(count, t + 1, nthreads);
        workers[t] = try std.Thread.spawn(.{}, encodeBlockRange, .{ job, start, end });
        spawned += 1;
    }

    const start = mulDiv(count, nthreads - 1, nthreads);
    encodeBlockRange(job, start, count);
    for (workers[0..spawned]) |worker_thread| worker_thread.join();
}

/// Return a row-major block payload for `img`, repeating the edge texels in
/// partial blocks. The caller frees the result with `allocator`.
///
/// For BC1 or BC3, call `rgbcx.init(bc1.approx)` before encoding. The block
/// encoder reads the shared tables, so select the approximation before
/// starting concurrent encodes and keep it fixed while they run.
/// The BC7 path uses a temporary arena for its block-major texels and workers.
pub fn encodeLevel(
    allocator: std.mem.Allocator,
    img: image.Image,
    format: texture.Format,
    bc7: Bc7Options,
    threads: usize,
    bc1: Bc1Options,
    bc45: Bc45Options,
) ![]u8 {
    // The same bounds `image.blockTexels` enforces: a directly built image can
    // hold a dimension for which `width + 3` or the block count does not fit.
    if (img.pixels.len != std.math.mul(usize, img.width, img.height) catch return error.LengthMismatch) return error.LengthMismatch;
    // The CLI rejects these before it calls. A library caller does not, and
    // the encoders then index a texel or, with neither BC4 order bit set, skip
    // the search and return a zero block. A zero mask traps in a safe build.
    // Formats that do not read the field keep the CLI's rule: the option is
    // inert, not an error.
    switch (format) {
        .bc4 => {
            if (bc45.bc4_channel > 3) return error.BadBc45Channel;
            if (bc45.hq and (bc45.mode_flags & 3) == 0) return error.BadBc45Modes;
        },
        .bc5 => {
            if (bc45.bc5_chan0 > 3 or bc45.bc5_chan1 > 3) return error.BadBc45Channel;
            if (bc45.hq and (bc45.mode_flags & 3) == 0) return error.BadBc45Modes;
        },
        .bc3 => {
            if (bc45.hq and (bc45.mode_flags & 3) == 0) return error.BadBc45Modes;
        },
        else => {},
    }
    const blocks_x = (std.math.add(usize, img.width, 3) catch return error.LengthMismatch) / 4;
    const blocks_y = (std.math.add(usize, img.height, 3) catch return error.LengthMismatch) / 4;
    const block_bytes = texture.blockBytes(format);
    const block_count = std.math.mul(usize, blocks_x, blocks_y) catch return error.LengthMismatch;
    const blocks = try allocator.alloc(u8, std.math.mul(usize, block_count, block_bytes) catch return error.LengthMismatch);
    errdefer allocator.free(blocks);

    switch (format) {
        .bc7 => {
            // The block-major copy is the size of the picture and is dead
            // once the blocks are written. On the caller's arena that node
            // would stay for the rest of the run.
            var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer scratch.deinit();
            const scratch_alloc = scratch.allocator();
            // `blockTexels` writes each block into this buffer. Copying
            // `extractBlock`'s return value would move the same sixteen
            // texels twice.
            const texels = try buildBlockTexels(scratch_alloc, img);
            switch (bc7.encoder) {
                .bc7e => try bc7e.compressBlocksThreaded(scratch_alloc, blocks, texels, bc7.params, threads),
                .scalar => try bc7enc.compressBlocksThreaded(scratch_alloc, blocks, texels, bc7.scalar orelse return error.MissingScalarParams, threads),
            }
        },
        .bc4, .bc5, .bc1, .bc1_rgba, .bc3 => {
            // These blocks are independent, so the split is a pure speed
            // change: the bytes do not depend on the thread count.
            const job = BlockJob{
                .img = img,
                .format = format,
                .bc1 = bc1,
                .bc45 = bc45,
                .blocks = blocks,
                .blocks_x = blocks_x,
                .block_bytes = block_bytes,
            };
            try encodeBlocks(allocator, &job, block_count, threads);
        },
    }

    return blocks;
}

/// The decoded picture's metrics against the level the encoder was given, and
/// the deflate size of its block payload.
const Level0Measurement = struct {
    metrics: report.Metrics,
    deflate_bytes: usize,
};

/// The texel count the rate divides by: every block counts 16 texels, so a
/// picture whose edge blocks are partial counts its padding too. The original
/// divides by its padded total for the same reason.
fn paddedTexels(level: image.Image) usize {
    return ((level.width + 3) / 4) * ((level.height + 3) / 4) * 16;
}

/// Place the selected source channels in the slots used by the decoders
/// and the report's channel labels: R for BC4, and R and G for BC5.
fn measurementSource(
    allocator: std.mem.Allocator,
    pixels: []const image.Rgba8,
    format: texture.Format,
    bc45: Bc45Options,
) ![]const image.Rgba8 {
    const channels: [2]usize = switch (format) {
        .bc4 => .{ bc45.bc4_channel, 1 },
        .bc5 => .{ bc45.bc5_chan0, bc45.bc5_chan1 },
        else => return pixels,
    };
    if (channels[0] == 0 and channels[1] == 1) return pixels;

    const reference = try allocator.alloc(image.Rgba8, pixels.len);
    for (pixels, reference) |pixel, *out| {
        out.* = .{ pixel[channels[0]], pixel[channels[1]], pixel[2], pixel[3] };
    }
    return reference;
}

fn measureLevel0(
    level: image.Image,
    blocks: []const u8,
    format: texture.Format,
    bc1: Bc1Options,
    bc45: Bc45Options,
    unpacked: ?[]const image.Rgba8,
) !Level0Measurement {
    // Keep the measurement's temporary buffers off the process arena.
    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer scratch.deinit();
    const temp = scratch.allocator();
    const pixels = unpacked orelse try decodeTopLevel(temp, level, format, blocks, bc1);
    const reference = try measurementSource(temp, level.pixels, format, bc45);
    return .{
        .metrics = report.metrics(reference, pixels),
        .deflate_bytes = try report.deflateSize(temp, blocks),
    };
}

/// Decode the encoded top level back to texels, for `--unpack`. The blocks
/// come from the encoder, so an invalid block is an error rather than a hole.
fn decodeTopLevel(
    allocator: std.mem.Allocator,
    level: image.Image,
    format: texture.Format,
    blocks: []const u8,
    bc1: Bc1Options,
) ![]image.Rgba8 {
    const blocks_x = (level.width + 3) / 4;
    const blocks_y = (level.height + 3) / 4;
    const block_bytes = texture.blockBytes(format);
    if (blocks.len != blocks_x * blocks_y * block_bytes) return error.LengthMismatch;

    const pixels = try allocator.alloc(image.Rgba8, level.width * level.height);
    errdefer allocator.free(pixels);

    const variant = ertApprox(bc1.approx);
    var by: usize = 0;
    while (by < blocks_y) : (by += 1) {
        var bx: usize = 0;
        while (bx < blocks_x) : (bx += 1) {
            const at = (by * blocks_x + bx) * block_bytes;
            var block: [16]image.Rgba8 = undefined;
            switch (format) {
                .bc1, .bc1_rgba => _ = variants.decodeBc1(blocks[at..][0..8], &block, variant),
                .bc3 => _ = variants.decodeBc3(blocks[at..][0..16], &block, variant),
                .bc4 => variants.decodeBc4(blocks[at..][0..8], &block),
                .bc5 => variants.decodeBc5(blocks[at..][0..16], &block),
                .bc7 => try variants.decodeBlock(blocks[at..][0..16], &block),
            }
            for (0..4) |y| {
                for (0..4) |x| {
                    const px = bx * 4 + x;
                    const py = by * 4 + y;
                    if (px < level.width and py < level.height) pixels[py * level.width + px] = block[y * 4 + x];
                }
            }
        }
    }
    return pixels;
}

pub fn run(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const parsed = parseArgs(arena, args) catch |err| {
        var message: [256]u8 = undefined;
        const line = std.fmt.bufPrint(&message, "bc7enc: {s}\n", .{@errorName(err)}) catch "bc7enc: bad arguments\n";
        failUsage(init.io, "{s}", .{line});
    };
    const options = switch (parsed) {
        .help => {
            try writeText(init.io, .stdout(), help_text);
            exit(.ok);
        },
        .version => {
            try printVersion(init.io);
            exit(.ok);
        },
        .options => |chosen| chosen,
    };

    // Select the BC1 approximation before either the single-image run or the
    // sweep starts workers. Basic BC5 also enters rgbcx's initialization path.
    const needs_rgbcx_init = switch (options.pixel_format) {
        .bc1, .bc1_rgba, .bc3 => true,
        .bc5 => !options.bc45.hq,
        .bc4, .bc7 => false,
    };
    if (needs_rgbcx_init) rgbcx.init(options.bc1.approx);

    if (options.sweep != null) return runSweep(init, arena, &options);

    // Keep the input open from the read through the identity checks: the bytes
    // decoded and the file compared with each output are then one file even if
    // another process renames over the path.
    refuseReservedDevice(init.io, options.input, true);
    const input_file = workDir(init.io).openFile(init.io, options.input, .{}) catch |err| {
        failRead(init.io, options.input, err);
    };
    defer input_file.close(init.io);
    const input_identity = openFileIdentity(init.io, input_file) catch |err| {
        failRead(init.io, options.input, err);
    };
    const decoded = readOpenPng(init, arena, options.input, input_file) catch |err| {
        failDecode(init.io, options.input, err);
    };
    const source_image = image.Image.init(decoded.width, decoded.height, decoded.pixels);

    // The alpha mask is read the same way and its handle is kept open so no
    // output can be checked against a reused inode instead of the file read.
    var alpha_file: ?std.Io.File = null;
    defer if (alpha_file) |file| file.close(init.io);
    var alpha_identity: ?FileIdentity = null;
    if (options.alpha_from) |path| {
        refuseReservedDevice(init.io, path, true);
        const file = workDir(init.io).openFile(init.io, path, .{}) catch |err| {
            failRead(init.io, path, err);
        };
        alpha_file = file;
        alpha_identity = openFileIdentity(init.io, file) catch |err| {
            failRead(init.io, path, err);
        };
        const mask_allocator = std.heap.page_allocator;
        const mask = readOpenPng(init, mask_allocator, path, file) catch |err| {
            failDecode(init.io, path, err);
        };
        defer mask.deinit(mask_allocator);

        // Upstream applies its `-a` before the y-flip, so the mask is pasted
        // into the source unflipped and the two are flipped together.
        const covered = image.applyAlphaFrom(source_image, image.Image.init(mask.width, mask.height, mask.pixels)) catch |err| {
            printStderr(init.io, "bc7enc: --alpha-from {f}: {s}\n", .{ displayPath(path), @errorName(err) });
            exit(.failed);
        };
        const line = try std.fmt.allocPrint(arena, "alpha: {f} {d}x{d}, covered {d}x{d}\n", .{
            displayPath(path),
            mask.width,
            mask.height,
            covered.width,
            covered.height,
        });
        try statusLine(init.io, line, stdoutCarriesData(&options));
        warnAlphaInert(init.io, &options);
    }

    if (options.flip_y) try image.flipVertically(decoded.pixels, decoded.width, decoded.height);

    // Known before mip generation: a DDS header stores the top level's byte
    // size in 32 bits, and KTX2 does not. Refuse here so the run names the
    // output and leaves no file, instead of encoding and then returning an
    // error with no path.
    const output_format = options.format orelse inferFormat(options.output);
    const container_format: texture.Format = if (options.pixel_format == .bc1 and (options.bc1.allow_3color or options.bc1.transparent_black))
        .bc1_rgba
    else
        options.pixel_format;
    if (output_format == .dds and !dds.linearSizeFits(container_format, decoded.width, decoded.height)) {
        failWrite(init.io, options.output, error.LevelTooLarge);
    }

    const space: image.ColorSpace = if (options.srgb) .srgb else .linear;
    var mip_chain: ?image.MipChain = null;
    defer if (mip_chain) |chain| chain.deinit();

    var single: [1]image.Image = undefined;
    const levels: []const image.Image = if (options.mips) blk: {
        mip_chain = try image.generateMipsThreaded(arena, source_image, space, options.threads);
        break :blk mip_chain.?.levels;
    } else blk: {
        single[0] = source_image;
        break :blk &single;
    };
    if (options.unpack_level >= levels.len) {
        failUsage(init.io, "bc7enc: LevelOutOfRange: --unpack-level {d} but the chain has {d} level(s)\n", .{ options.unpack_level, levels.len });
    }

    // Upstream's rdo_bc_encoder.init_encoder_params slams perceptual off for
    // BC7 whenever the RDO lambda is above zero, before either encoder's
    // parameters are built: its pass scores in linear RGB and does not support
    // the perceptual metric. The base encode follows, so `--perceptual` only
    // applies without RDO.
    const base_metric: bc7e.Metric = if (options.pixel_format == .bc7 and options.rdo.lambda > 0.0)
        .linear
    else
        options.metric;

    const chosen = presetParams(options.preset, base_metric);

    // The scalar encoder's reduced-entropy weights depend on a has-alpha flag,
    // and upstream's `rdo_bc_encoder` never assigns its `m_has_alpha` member:
    // `init_source_image` computes a local and drops it, so the encoder always
    // takes the opaque branch, even for an image with alpha. Matching its bytes
    // means passing false here; the library keeps the parameter so a caller can
    // choose the alpha weights.
    var scalar_params: bc7enc.Params = undefined;
    const bc7_options: Bc7Options = if (options.bc7_encoder == .scalar) blk: {
        scalar_params = scalarEncoderParams(&options, base_metric);
        break :blk .{ .encoder = .scalar, .params = &chosen, .scalar = &scalar_params };
    } else .{ .encoder = .bc7e, .params = &chosen };

    const start = std.Io.Clock.awake.now(init.io);

    const block_list = try arena.alloc([]u8, levels.len);
    const dds_levels = try arena.alloc(texture.Level, levels.len);
    for (levels, 0..) |level, index| {
        block_list[index] = try encodeLevel(arena, level, options.pixel_format, bc7_options, options.threads, options.bc1, options.bc45);
        dds_levels[index] = .{ .width = level.width, .height = level.height, .blocks = block_list[index] };
    }

    if (options.rdo.lambda > 0.0) {
        // The pass scores BC4 on red and BC5 on red and green whatever channel
        // the base encoder stored, which is upstream's split. On a channel the
        // pass does not score, its match history optimises towards other data
        // and the stored channel loses quality: on the committed fixture,
        // `--bc4-channel 2` alone stores blue exactly and with a lambda of 1
        // measures 15.6 dB against that channel. The bytes stay upstream's, so
        // this says what is happening rather than changing it.
        const scored_elsewhere = switch (options.pixel_format) {
            .bc4 => options.bc45.bc4_channel != 0,
            .bc5 => options.bc45.bc5_chan0 != 0 or options.bc45.bc5_chan1 != 1,
            else => false,
        };
        if (scored_elsewhere) {
            printStderr(init.io, "bc7enc: warning: RDO scores BC4 on red and BC5 on red and green, so it optimises a channel this block does not store\n", .{});
        }
        const passes_per_block = rdoPassesPerBlock(options.pixel_format);
        const count_unit = if (passes_per_block == 2) "block components" else "blocks";
        var total_modified: u64 = 0;
        var total_passes: u64 = 0;
        // Block texels and the pass's channel buffers are one level at a time.
        // The process arena would keep every level's copy until the run ends.
        var rdo_scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer rdo_scratch.deinit();
        for (levels, 0..) |level, index| {
            _ = rdo_scratch.reset(.retain_capacity);
            const rdo_alloc = rdo_scratch.allocator();
            const blocks_x = (level.width + 3) / 4;
            const blocks_y = (level.height + 3) / 4;
            const texels = try buildBlockTexels(rdo_alloc, level);
            const modified = try ert.applyLevel(
                rdo_alloc,
                block_list[index],
                texels,
                @intCast(blocks_x),
                @intCast(blocks_y),
                ertFormat(options.pixel_format),
                rdoSettings(&options),
                .{ .allow_3color = options.bc1.allow_3color, .transparent_black = options.bc1.transparent_black, .approx = ertApprox(options.bc1.approx) },
            );
            const passes = @as(u64, blocks_x) * blocks_y * passes_per_block;
            total_modified += modified;
            total_passes += passes;
            if (options.rdo.debug_output) {
                var rdo_buffer: [256]u8 = undefined;
                const rdo_line = try std.fmt.bufPrint(&rdo_buffer, "rdo: level {d}: modified {d}/{d} {s} ({d:.2}%)\n", .{
                    index,
                    modified,
                    passes,
                    count_unit,
                    percent(modified, passes),
                });
                try writeText(init.io, .stderr(), rdo_line);
            }
        }
        if (options.rdo.debug_output and levels.len > 1) {
            var rdo_buffer: [256]u8 = undefined;
            const rdo_line = try std.fmt.bufPrint(&rdo_buffer, "rdo: total: modified {d}/{d} {s} ({d:.2}%)\n", .{
                total_modified,
                total_passes,
                count_unit,
                percent(total_modified, total_passes),
            });
            try writeText(init.io, .stderr(), rdo_line);
        }
    }

    try texture.validateChain(container_format, dds_levels);
    // Fail before the output file is created: a DDS header cannot describe a
    // level past 32 bits, and KTX2 has no such limit.
    if (output_format == .dds and !dds.linearSizeFits(container_format, decoded.width, decoded.height))
        failWrite(init.io, options.output, error.LevelTooLarge);

    // Filesystem identity is checked on the very handles that will be written,
    // before any truncation: path-string comparison misses symlinks, hard
    // links and aliased parent directories. The input's identity comes from the
    // handle the picture was read through. `roles` collects every file the run
    // has opened, so the measurement writers below are checked against all of
    // them rather than against a hand-picked subset.
    var roles: [6]FileRole = undefined;
    var role_count: usize = 0;
    roles[role_count] = .{ .label = "Input", .path = options.input, .identity = input_identity };
    role_count += 1;
    if (alpha_identity) |identity| {
        roles[role_count] = .{ .label = "Alpha", .path = options.alpha_from.?, .identity = identity };
        role_count += 1;
    }

    refuseReservedDevice(init.io, options.output, false);
    var out_file = openOutputFile(init.io, options.output) catch |err| {
        failWrite(init.io, options.output, err);
    };
    var out_open = true;
    defer if (out_open) out_file.close(init.io);
    const out_identity = openFileIdentity(init.io, out_file) catch |err| {
        failWrite(init.io, options.output, err);
    };
    refuseIfSame(arena, init.io, "InputIsOutput", input_identity, options.input, out_identity, options.output);
    if (alpha_identity) |identity| {
        refuseIfSame(arena, init.io, "AlphaIsOutput", identity, options.alpha_from.?, out_identity, options.output);
    }
    roles[role_count] = .{ .label = "Output", .path = options.output, .identity = out_identity };
    role_count += 1;

    var unpack_file: ?std.Io.File = null;
    if (options.unpack) |unpack| {
        refuseReservedDevice(init.io, unpack, false);
        const file = openOutputFile(init.io, unpack) catch |err| {
            failWrite(init.io, unpack, err);
        };
        unpack_file = file;
        const identity = openFileIdentity(init.io, file) catch |err| {
            failWrite(init.io, unpack, err);
        };
        refuseIfSame(arena, init.io, "InputIsOutput", input_identity, options.input, identity, unpack);
        refuseIfSame(arena, init.io, "UnpackIsOutput", out_identity, options.output, identity, unpack);
        if (alpha_identity) |alpha| {
            refuseIfSame(arena, init.io, "AlphaIsUnpack", alpha, options.alpha_from.?, identity, unpack);
        }
        roles[role_count] = .{ .label = "Unpack", .path = unpack, .identity = identity };
        role_count += 1;
    }
    defer if (unpack_file) |file| file.close(init.io);

    // The measurement writers are opened and checked here, before anything is
    // written: a run that names one of them at an existing file is refused with
    // nothing on disk changed, rather than after the container is finished.
    const csv_to_stdout = options.csv != null and std.mem.eql(u8, options.csv.?, "-");
    var csv_file: ?std.Io.File = null;
    if (options.csv) |csv_path| {
        if (!csv_to_stdout) {
            refuseReservedDevice(init.io, csv_path, false);
            const file = openOutputFile(init.io, csv_path) catch |err| {
                failWrite(init.io, csv_path, err);
            };
            csv_file = file;
            const identity = openFileIdentity(init.io, file) catch |err| {
                failWrite(init.io, csv_path, err);
            };
            refuseRoleCollision(arena, init.io, "Csv", csv_path, identity, roles[0..role_count]);
            roles[role_count] = .{ .label = "Csv", .path = csv_path, .identity = identity };
            role_count += 1;
        }
    }
    defer if (csv_file) |file| file.close(init.io);

    var report_file: ?std.Io.File = null;
    const report_to_stdout = options.report != null and std.mem.eql(u8, options.report.?, "-");
    if (options.report) |report_path| {
        if (!report_to_stdout) {
            refuseReservedDevice(init.io, report_path, false);
            const file = openOutputFile(init.io, report_path) catch |err| {
                failWrite(init.io, report_path, err);
            };
            report_file = file;
            const identity = openFileIdentity(init.io, file) catch |err| {
                failWrite(init.io, report_path, err);
            };
            refuseRoleCollision(arena, init.io, "Report", report_path, identity, roles[0..role_count]);
        }
    }
    defer if (report_file) |file| file.close(init.io);

    // Build the container away from the destination. A regular file that is
    // not a symlink is renamed into place only after the staged bytes pass
    // the header parser, so a rejected write leaves the previous file. A
    // symlink is written through the handle that was opened, which is its
    // target; renaming the link path would replace the link instead.
    const out_stat = out_file.stat(init.io) catch |err| failWrite(init.io, options.output, err);
    const out_regular = out_stat.kind == .file;
    const out_link = if (!out_regular) false else blk: {
        const listed = workDir(init.io).statFile(init.io, options.output, .{ .follow_symlinks = false }) catch |err| {
            failWrite(init.io, options.output, err);
        };
        break :blk listed.kind == .sym_link;
    };
    var staged_out = std.Io.Writer.Allocating.init(arena);
    defer staged_out.deinit();
    const staged_result = switch (output_format) {
        .dds => dds.write(&staged_out.writer, container_format, decoded.width, decoded.height, options.srgb, dds_levels),
        .ktx2 => ktx2.write(&staged_out.writer, container_format, decoded.width, decoded.height, options.srgb, dds_levels),
    };
    staged_result catch |err| {
        // The container is built in memory and only then written. Growing
        // that buffer fails as WriteFailed, which is the allocator, not the
        // output file.
        const reported: anyerror = if (err == error.WriteFailed) error.OutOfMemory else err;
        failWrite(init.io, options.output, reported);
    };
    if (out_regular and !out_link) {
        const identity = out_identity;
        out_file.close(init.io);
        out_open = false;
        publishRegularFile(init.io, workDir(init.io), options.output, staged_out.written(), identity, out_stat.permissions, output_format, container_format, options.srgb, dds_levels) catch |err| {
            failWrite(init.io, options.output, err);
        };
    } else {
        checkContainer(staged_out.written(), output_format, container_format, options.srgb, dds_levels) catch |err| {
            failWrite(init.io, options.output, err);
        };
        rewriteOutput(init.io, out_file, options.output, out_regular, std.Io.Writer.writeAll, .{staged_out.written()}) catch |err| {
            failWrite(init.io, options.output, err);
        };
    }

    // The milliseconds on the result line are the encode and the container
    // write. Unpack, the report and the CSV row are later: a report decodes
    // and deflates, and that work is not compressing.
    const end = std.Io.Clock.awake.now(init.io);
    // A failed clock_gettime is returned as timestamp 0. One failed read then
    // prints 0 ms, or the time since boot, and a benchmark records that as
    // the encode. Either zero read, or a clock that moved backwards, is not
    // a duration.
    if (start.nanoseconds == 0 or end.nanoseconds == 0 or end.nanoseconds < start.nanoseconds) {
        printStderr(init.io, "bc7enc: monotonic clock read failed; this time decides nothing\n", .{});
        exit(.failed);
    }
    const elapsed_ms: i64 = start.durationTo(end).toMilliseconds();

    var unpacked_level0: ?[]const image.Rgba8 = null;
    if (options.unpack) |unpack| {
        const level = levels[options.unpack_level];
        const pixels = try decodeTopLevel(arena, level, container_format, block_list[options.unpack_level], options.bc1);
        if (options.unpack_level == 0) unpacked_level0 = pixels;
        // Encode before truncating. A failure while compressing is the
        // allocator; emptying the previous unpack first would destroy it.
        var png_scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer png_scratch.deinit();
        var png_out = std.Io.Writer.Allocating.init(png_scratch.allocator());
        png.encode(png_scratch.allocator(), &png_out.writer, level.width, level.height, pixels) catch |err| {
            const reported: anyerror = if (err == error.WriteFailed) error.OutOfMemory else err;
            failWrite(init.io, unpack, reported);
        };
        const file = unpack_file.?;
        const regular = isRegularFile(init.io, file) catch |err| failWrite(init.io, unpack, err);
        rewriteOutput(init.io, file, unpack, regular, std.Io.Writer.writeAll, .{png_out.written()}) catch |err| {
            failWrite(init.io, unpack, err);
        };
        const unpack_line = try std.fmt.allocPrint(arena, "wrote {f}: {d}x{d} RGBA, level {d}\n", .{
            displayPath(unpack),
            level.width,
            level.height,
            options.unpack_level,
        });
        try statusLine(init.io, unpack_line, stdoutCarriesData(&options));
    }

    // Share the level 0 measurement between the report and CSV, using the
    // unpacked pixels when the PNG also came from level 0.
    var level0: ?Level0Measurement = null;
    if (options.report != null or options.csv != null) {
        level0 = try measureLevel0(levels[0], block_list[0], container_format, options.bc1, options.bc45, unpacked_level0);
    }

    const csv_row = if (options.csv != null) blk: {
        const m = level0.?.metrics;
        const texels = paddedTexels(levels[0]);
        const rate = if (texels == 0)
            0.0
        else
            @as(f64, @floatFromInt(@as(u128, level0.?.deflate_bytes) * 8)) / @as(f64, @floatFromInt(texels));
        // The same pooled figure a sweep row quotes: the colour channels when
        // the format carries them, its own channels otherwise, so a BC4 row is
        // not a measurement of decoded zeros.
        const psnr = report.pooledColourPsnr(m, report.carriedChannels(options.pixel_format));
        break :blk try std.fmt.allocPrint(arena, "{d:.6},{d:.6},{d:.6}\n", .{ options.rdo.lambda, rate, psnr });
    } else null;
    if (csv_to_stdout) {
        // When both measurements go to stdout, the CSV row goes first.
        var csv_buffer_out: [512]u8 = undefined;
        var csv_stdout: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &csv_buffer_out);
        csv_stdout.interface.writeAll(csv_row.?) catch |err| failWrite(init.io, "stdout", err);
        csv_stdout.interface.flush() catch |err| failWrite(init.io, "stdout", err);
    }

    if (options.report) |report_path| {
        const level = levels[0];
        const metrics = level0.?.metrics;
        const deflate_bytes = level0.?.deflate_bytes;
        const modes: ?[8]u32 = switch (options.pixel_format) {
            .bc7 => try report.modeHistogram(block_list[0]),
            else => null,
        };
        // `--threads 0` is reported as the CPU count. Any other value is
        // reported as given; the encoders may run fewer workers than that.
        const report_threads: usize = if (options.threads == 0)
            (std.Thread.getCpuCount() catch 1)
        else
            options.threads;
        const format_name = switch (options.pixel_format) {
            .bc1, .bc1_rgba => if (container_format == .bc1_rgba) "bc1_rgba" else "bc1",
            .bc3 => "bc3",
            .bc4 => "bc4",
            .bc5 => "bc5",
            .bc7 => "bc7",
        };
        const carried = report.carriedChannels(container_format);

        if (std.mem.eql(u8, report_path, "-")) {
            var report_buffer: [4096]u8 = undefined;
            var stdout_writer: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &report_buffer);
            report.write(&stdout_writer.interface, options.input, level.width, level.height, paddedTexels(level), format_name, carried, levels.len, report_threads, block_list[0].len, deflate_bytes, metrics, modes) catch |err| {
                failWrite(init.io, "stdout", err);
            };
            stdout_writer.interface.flush() catch |err| failWrite(init.io, "stdout", err);
        } else {
            const file = report_file.?;
            const regular = isRegularFile(init.io, file) catch |err| failWrite(init.io, report_path, err);
            rewriteOutput(init.io, file, report_path, regular, report.write, .{
                options.input,
                level.width,
                level.height,
                paddedTexels(level),
                format_name,
                carried,
                levels.len,
                report_threads,
                block_list[0].len,
                deflate_bytes,
                metrics,
                modes,
            }) catch |err| {
                failWrite(init.io, report_path, err);
            };
            const report_line = try std.fmt.allocPrint(arena, "wrote {f}: {d}x{d} report\n", .{
                displayPath(report_path),
                level.width,
                level.height,
            });
            try statusLine(init.io, report_line, stdoutCarriesData(&options));
        }
    }

    const line = try std.fmt.allocPrint(arena, "wrote {f}: {d}x{d}, {d} level(s), {d} ms\n", .{
        displayPath(options.output),
        decoded.width,
        decoded.height,
        levels.len,
        elapsed_ms,
    });
    try statusLine(init.io, line, stdoutCarriesData(&options));
    // A row in a batch log records a successful run. Add it after the other
    // outputs have finished, including a report sent to stdout.
    if (csv_file) |file| appendCsvRow(init.io, file, options.csv.?, csv_row.?);
}

const testing = std.testing;

test "diagnostic paths escape controls and preserve UTF-8" {
    try testing.expectFmt("caf\xc3\xa9\\x0a\\x0d\\x1b[0m.png", "{f}", .{displayPath("caf\xc3\xa9\n\r\x1b[0m.png")});
}

/// The options a parse produced, for tests that expect a run rather than the
/// help or version flag.
fn parsedOptions(arena: std.mem.Allocator, args: []const []const u8) !Options {
    return switch (try parseArgs(arena, args)) {
        .options => |options| options,
        else => error.NotARun,
    };
}

test "out of memory keeps exit 1 on a read, decode or write" {
    // A picture that does not fit is not a missing file, a bad PNG or a full
    // disk. Those three keep their codes; the allocation failure does not
    // borrow one.
    try testing.expectEqual(Exit.failed, exitFor(error.OutOfMemory, .cannot_read));
    try testing.expectEqual(Exit.failed, exitFor(error.OutOfMemory, .cannot_decode));
    try testing.expectEqual(Exit.failed, exitFor(error.OutOfMemory, .cannot_write));
    try testing.expectEqual(Exit.cannot_read, exitFor(error.FileNotFound, .cannot_read));
    try testing.expectEqual(Exit.cannot_decode, exitFor(error.BadCrc, .cannot_decode));
    try testing.expectEqual(Exit.cannot_write, exitFor(error.WriteFailed, .cannot_write));
}

test "a listing BOM is encoding, not part of the first path" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const utf8 = "\xef\xbb\xbfcaf\xc3\xa9.png\r\n\n  other.png\n";
    const paths = try listingPaths(arena, utf8);
    try testing.expectEqual(@as(usize, 2), paths.len);
    try testing.expectEqualStrings("caf\xc3\xa9.png", paths[0]);
    try testing.expectEqualStrings("other.png", paths[1]);

    // NFD "café" (e + combining acute) is a different path from the NFC one.
    const nfd = try listingPaths(arena, "cafe\xcc\x81.png\n");
    try testing.expectEqualStrings("cafe\xcc\x81.png", nfd[0]);

    // UTF-16 LE BOM, then U+1F600 as a surrogate pair, then ".png\n".
    const utf16le = "\xff\xfe\x3d\xd8\x00\xde\x2e\x00\x70\x00\x6e\x00\x67\x00\x0a\x00";
    const emoji = try listingPaths(arena, utf16le);
    try testing.expectEqualStrings("\xf0\x9f\x98\x80.png", emoji[0]);

    // UTF-16 BE of "café.png\n".
    const utf16be = "\xfe\xff\x00\x63\x00\x61\x00\x66\x00\xe9\x00\x2e\x00\x70\x00\x6e\x00\x67\x00\x0a";
    const be = try listingPaths(arena, utf16be);
    try testing.expectEqualStrings("caf\xc3\xa9.png", be[0]);

    // A lone surrogate is WTF-8, not a rejected listing.
    const lone = try listingPaths(arena, "\xff\xfe\x00\xd8\x61\x00\x0a\x00");
    try testing.expectEqualStrings("\xed\xa0\x80a", lone[0]);

    // An odd-length file cannot be UTF-16, even if it starts with those bytes.
    const odd = try listingPaths(arena, "\xff\xfeabc");
    try testing.expectEqualStrings("\xff\xfeabc", odd[0]);
}

test "Windows sweep paths use the UTF-16 path limit" {
    const max_units = std.os.windows.PATH_MAX_WIDE;
    const long_line: [max_units + 1]u8 = @splat('a');
    const paths = try listingPaths(testing.allocator, &long_line);
    defer testing.allocator.free(paths);
    try testing.expectError(error.NameTooLong, checkWindowsSweepPath(paths[0]));
    try checkWindowsSweepPath(paths[0][0..max_units]);

    const multibyte: [max_units / 2 + 1][2]u8 = @splat(.{ 0xc3, 0xa9 });
    try checkWindowsSweepPath(std.mem.sliceAsBytes(&multibyte));
}

/// One fuzz input: a sweep listing. A UTF-16 BOM decodes to the same WTF-8 a
/// byte-swapped read of its units produces; anything else is kept as bytes.
/// Each path is one non-blank line of that text, trimmed. A trap or a leak fails.
fn fuzzListing(_: void, smith: *std.testing.Smith) !void {
    const text = if (smith.in) |in| in else text: {
        var file: [512]u8 = undefined;
        const n = smith.slice(&file);
        break :text file[0..n];
    };
    try expectListing(text);
}

fn listingEndian(text: []const u8) ?std.builtin.Endian {
    if (text.len < 2 or text.len % 2 != 0) return null;
    if (std.mem.startsWith(u8, text, "\xff\xfe")) return .little;
    if (std.mem.startsWith(u8, text, "\xfe\xff")) return .big;
    return null;
}

fn expectListing(text: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const decoded = try listingText(arena, text);
    if (listingEndian(text)) |endian| {
        const payload = text[2..];
        const units = try arena.alloc(u16, payload.len / 2);
        const le = std.mem.sliceAsBytes(units);
        var i: usize = 0;
        while (i < payload.len) : (i += 2) {
            const unit = std.mem.readInt(u16, payload[i..][0..2], endian);
            std.mem.writeInt(u16, le[i..][0..2], unit, .little);
        }
        const expect = try std.unicode.wtf16LeToWtf8Alloc(arena, units);
        try testing.expectEqualSlices(u8, expect, decoded);
    } else if (std.mem.startsWith(u8, text, "\xef\xbb\xbf")) {
        try testing.expectEqualSlices(u8, text[3..], decoded);
    } else {
        try testing.expectEqualSlices(u8, text, decoded);
    }

    const paths = try listingPaths(arena, text);
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, decoded, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;
        try testing.expect(n < paths.len);
        try testing.expectEqualStrings(trimmed, paths[n]);
        n += 1;
    }
    try testing.expectEqual(n, paths.len);
}

test "fuzz: a sweep listing decodes to its paths or is left as bytes" {
    try std.testing.fuzz({}, fuzzListing, .{
        .corpus = &.{
            "\xef\xbb\xbfcaf\xc3\xa9.png\r\n\n  other.png\n",
            "cafe\xcc\x81.png\n",
            "\xff\xfe\x3d\xd8\x00\xde\x2e\x00\x70\x00\x6e\x00\x67\x00\x0a\x00",
            "\xfe\xff\x00\x63\x00\x61\x00\x66\x00\xe9\x00\x2e\x00\x70\x00\x6e\x00\x67\x00\x0a",
            "\xff\xfe\x00\xd8\x61\x00\x0a\x00",
            "\xff\xfeabc",
            "  a.png  \r\n\n\tb.png\t\n",
            "\xff\xfe",
            "\xfe\xff",
            "\xef\xbb\xbf",
            "a\x00b.png\nc.png\n",
        },
    });
}

test "a sweep header quotes a basename that would split a column" {
    // Two pictures, and only the first and last lambda carry a rate. Zeros
    // would still match if the rate and PSNR columns were swapped, or if the
    // average divided by the lambda count instead of the picture count.
    var rates: [30]f64 = @splat(0);
    var psnrs: [30]f64 = @splat(0);
    rates[0] = 1.5;
    psnrs[0] = 40.0;
    rates[14] = 3.25;
    psnrs[14] = 10.5;
    rates[15] = 2.5;
    psnrs[15] = 50.0;
    rates[29] = 4.75;
    psnrs[29] = 20.5;

    var plain_buf: [2048]u8 = undefined;
    var plain_writer: std.Io.Writer = .fixed(&plain_buf);
    const plain = [_][]const u8{ "dir/one.png", "dir/two.png" };
    try writeSweepCsv(&plain_writer, &plain, &rates, &psnrs);
    const plain_text = plain_writer.buffered();
    try testing.expect(std.mem.startsWith(u8, plain_text, "lambda, avg_rate, avg_psnr,one.png Rate, one.png PSNR,two.png Rate, two.png PSNR\n"));
    try testing.expectEqual(@as(usize, 16), std.mem.count(u8, plain_text, "\n"));
    try testing.expect(std.mem.indexOf(u8, plain_text, "0.010000,2.000000,45.000000,1.500000,40.000000,2.500000,50.000000\n") != null);
    try testing.expect(std.mem.indexOf(u8, plain_text, "6.000000,4.000000,15.500000,3.250000,10.500000,4.750000,20.500000\n") != null);

    const rates_one = [_]f64{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    const psnrs_one = [_]f64{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };

    var messy_buf: [2048]u8 = undefined;
    var messy_writer: std.Io.Writer = .fixed(&messy_buf);
    const messy = [_][]const u8{"caf\xc3\xa9,shot.png"};
    try writeSweepCsv(&messy_writer, &messy, &rates_one, &psnrs_one);
    try testing.expect(std.mem.startsWith(u8, messy_writer.buffered(), "lambda, avg_rate, avg_psnr,\"caf\xc3\xa9,shot.png Rate\",\" caf\xc3\xa9,shot.png PSNR\"\n"));

    var quote_buf: [2048]u8 = undefined;
    var quote_writer: std.Io.Writer = .fixed(&quote_buf);
    const quoted = [_][]const u8{"a\"b\x1b.png"};
    try writeSweepCsv(&quote_writer, &quoted, &rates_one, &psnrs_one);
    try testing.expect(std.mem.indexOf(u8, quote_writer.buffered(), "\"a\"\"b\\x1b.png Rate\"") != null);
}

test "the help and version flags are honoured in any position" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    for ([_][]const []const u8{
        &.{ "bc7enc", "--help" },
        &.{ "bc7enc", "texture.png", "--help" },
        &.{ "bc7enc", "--mips", "texture.png", "--help" },
        &.{ "bc7enc", "help" },
    }) |args| try testing.expectEqual(ParsedArgs.help, try parseArgs(arena, args));

    for ([_][]const []const u8{
        &.{ "bc7enc", "--version" },
        &.{ "bc7enc", "texture.png", "--version" },
        &.{ "bc7enc", "--mips", "--version" },
    }) |args| try testing.expectEqual(ParsedArgs.version, try parseArgs(arena, args));

    // A flag's value is a value: `-o --help` names a file, and the run proceeds.
    const output_named_help = [_][]const u8{ "bc7enc", "texture.png", "-o", "--help" };
    const options = try parsedOptions(arena, &output_named_help);
    try testing.expectEqualStrings("--help", options.output);
}

/// The flags in a help example have to arrive in the parsed options. A line
/// that only looks like a command, or a parser that accepts the flag and then
/// ignores it, still encodes the defaults.
fn expectExampleOptions(options: Options, argv: []const []const u8) !void {
    var saw_output = false;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--preset")) {
            i += 1;
            const names = [_][]const u8{ "ultrafast", "veryfast", "fast", "basic", "slow", "veryslow", "slowest" };
            var found = false;
            for (names, 0..) |name, k| {
                if (!std.mem.eql(u8, name, argv[i])) continue;
                try testing.expectEqual(@as(u8, @intCast(k)), options.preset);
                found = true;
            }
            try testing.expect(found);
        } else if (std.mem.eql(u8, arg, "--mips")) {
            try testing.expect(options.mips);
        } else if (std.mem.eql(u8, arg, "--srgb")) {
            try testing.expect(options.srgb);
        } else if (std.mem.eql(u8, arg, "--pixel-format")) {
            i += 1;
            const want: texture.Format = if (std.mem.eql(u8, argv[i], "bc1"))
                .bc1
            else if (std.mem.eql(u8, argv[i], "bc3"))
                .bc3
            else if (std.mem.eql(u8, argv[i], "bc4"))
                .bc4
            else if (std.mem.eql(u8, argv[i], "bc5"))
                .bc5
            else if (std.mem.eql(u8, argv[i], "bc7"))
                .bc7
            else
                return error.BadExample;
            try testing.expectEqual(want, options.pixel_format);
        } else if (std.mem.eql(u8, arg, "-o")) {
            i += 1;
            saw_output = true;
            try testing.expectEqualStrings(argv[i], options.output);
        } else if (std.mem.eql(u8, arg, "--rdo-lambda")) {
            i += 1;
            const want = std.fmt.parseFloat(f32, argv[i]) catch return error.BadExample;
            try testing.expectEqual(want, options.rdo.lambda);
        } else if (std.mem.eql(u8, arg, "--rdo-debug")) {
            try testing.expect(options.rdo.debug_output);
        } else if (std.mem.eql(u8, arg, "--rdo-sequential")) {
            try testing.expect(!options.rdo.multithreading);
        } else if (std.mem.eql(u8, arg, "--report")) {
            i += 1;
            try testing.expectEqualStrings(argv[i], options.report.?);
        } else if (std.mem.eql(u8, arg, "--bc7-encoder")) {
            i += 1;
            const want: Bc7Encoder = if (std.mem.eql(u8, argv[i], "scalar"))
                .scalar
            else if (std.mem.eql(u8, argv[i], "bc7e"))
                .bc7e
            else
                return error.BadExample;
            try testing.expectEqual(want, options.bc7_encoder);
        } else if (std.mem.eql(u8, arg, "--reduced-entropy")) {
            try testing.expect(options.reduced_entropy);
        } else if (std.mem.eql(u8, arg, "--unpack")) {
            i += 1;
            try testing.expectEqualStrings(argv[i], options.unpack.?);
        } else if (std.mem.eql(u8, arg, "--alpha-from")) {
            i += 1;
            try testing.expectEqualStrings(argv[i], options.alpha_from.?);
        } else if (std.mem.eql(u8, arg, "--flip-y")) {
            try testing.expect(options.flip_y);
        } else if (std.mem.eql(u8, arg, "--threads")) {
            i += 1;
            const want = try std.fmt.parseInt(usize, argv[i], 10);
            try testing.expectEqual(want, options.threads);
        } else if (!std.mem.startsWith(u8, arg, "-")) {
            // The picture path.
        } else return error.UncheckedExampleFlag;
    }
    if (!saw_output) try testing.expectEqualStrings("a.dds", options.output);
}

test "every help example is a runnable command with an annotation, inside 80 columns" {
    // The option list and the examples are terminal output, so a line that
    // runs past 80 columns wraps in a default terminal and the annotation
    // column stops reading as a column.
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var lines = std.mem.splitScalar(u8, help_text, '\n');
    var in_examples = false;
    var checked: usize = 0;
    while (lines.next()) |line| {
        try testing.expect(line.len <= 80);
        if (std.mem.eql(u8, line, "EXAMPLES")) {
            in_examples = true;
            continue;
        }
        if (!in_examples or line.len == 0) continue;
        try testing.expect(std.mem.startsWith(u8, line, "  bc7enc "));
        // The command holds only single spaces, so the first two-space run
        // after the program name is the gap before the annotation.
        const gap = std.mem.indexOf(u8, line[9..], "  ") orelse return error.MissingAnnotation;
        const note = std.mem.trimStart(u8, line[9 + gap ..], " ");
        try testing.expect(note.len > 0);
        try testing.expect(std.ascii.isAlphabetic(note[0]));

        var argv_buf: [12][]const u8 = undefined;
        var n: usize = 0;
        var parts = std.mem.tokenizeAny(u8, line[2 .. 9 + gap], " ");
        while (parts.next()) |part| {
            argv_buf[n] = part;
            n += 1;
        }
        const options = try parsedOptions(arena, argv_buf[0..n]);
        try expectExampleOptions(options, argv_buf[0..n]);
        checked += 1;
    }
    try testing.expect(checked >= 10);
}

test "a worker band on a wide level does not overflow" {
    // The last of 32 bands of a 2^60-block level. `count * 32` does not fit
    // in `usize`; the band must still end at the block count.
    const count: usize = 1 << 60;
    const nthreads: usize = 32;
    try std.testing.expectEqual(@as(usize, 0), mulDiv(count, 0, nthreads));
    try std.testing.expectEqual(count / nthreads, mulDiv(count, 1, nthreads));
    const start = mulDiv(count, nthreads - 1, nthreads);
    try std.testing.expect(start < count);
    try std.testing.expectEqual(count, mulDiv(count, nthreads, nthreads));
    // A short level keeps the same bands the truncating split always used.
    try std.testing.expectEqual(@as(usize, 1), mulDiv(9, 1, 8));
    try std.testing.expectEqual(@as(usize, 9), mulDiv(9, 8, 8));
}

test "encodeLevel rejects a descriptor whose dimensions overflow" {
    const empty: [0]image.Rgba8 = .{};
    const huge = image.Image{ .width = std.math.maxInt(usize), .height = 2, .pixels = &empty };
    const params = bc7e.Params.fast(.linear);
    try testing.expectError(error.LengthMismatch, encodeLevel(testing.allocator, huge, .bc4, .{ .params = &params }, 1, .{}, .{}));
    const wide_len = std.math.maxInt(usize) - 2;
    const wide_pixels = @as([*]image.Rgba8, @ptrFromInt(64))[0..wide_len];
    const wide = image.Image{ .width = wide_len, .height = 1, .pixels = wide_pixels };
    try testing.expectError(error.LengthMismatch, encodeLevel(testing.allocator, wide, .bc4, .{ .params = &params }, 1, .{}, .{}));
}

test "encodeLevel rejects a BC4 channel or mode mask it cannot apply" {
    var pixels = [_]image.Rgba8{.{ 1, 2, 3, 4 }};
    const img = image.Image.init(1, 1, &pixels);
    const params = bc7e.Params.fast(.linear);
    const bc7: Bc7Options = .{ .params = &params };
    try testing.expectError(error.BadBc45Channel, encodeLevel(testing.allocator, img, .bc4, bc7, 1, .{}, .{ .bc4_channel = 4 }));
    try testing.expectError(error.BadBc45Channel, encodeLevel(testing.allocator, img, .bc5, bc7, 1, .{}, .{ .bc5_chan1 = 4 }));
    try testing.expectError(error.BadBc45Modes, encodeLevel(testing.allocator, img, .bc4, bc7, 1, .{}, .{ .mode_flags = 0 }));
    try testing.expectError(error.BadBc45Modes, encodeLevel(testing.allocator, img, .bc3, bc7, 1, .{}, .{ .mode_flags = 4 }));
    // HQ off never reads the mask, and BC7 never reads the BC4 channel. A
    // successful return is not that: the HQ path turns a zero mask into a
    // zero block, and a BC7 path that applied channel 9 would still return.
    const fast = try encodeLevel(testing.allocator, img, .bc4, bc7, 1, .{}, .{ .hq = false, .mode_flags = 0 });
    defer testing.allocator.free(fast);
    const fast_plain = try encodeLevel(testing.allocator, img, .bc4, bc7, 1, .{}, .{ .hq = false });
    defer testing.allocator.free(fast_plain);
    try testing.expectEqualSlices(u8, fast_plain, fast);
    try testing.expect(!std.mem.allEqual(u8, fast, 0));

    const fast_bc3 = try encodeLevel(testing.allocator, img, .bc3, bc7, 1, .{}, .{ .hq = false, .mode_flags = 0 });
    defer testing.allocator.free(fast_bc3);
    const fast_bc3_plain = try encodeLevel(testing.allocator, img, .bc3, bc7, 1, .{}, .{ .hq = false });
    defer testing.allocator.free(fast_bc3_plain);
    try testing.expectEqualSlices(u8, fast_bc3_plain, fast_bc3);
    const blocks = try encodeLevel(testing.allocator, img, .bc7, bc7, 1, .{}, .{ .bc4_channel = 9, .mode_flags = 0 });
    defer testing.allocator.free(blocks);
    const blocks_plain = try encodeLevel(testing.allocator, img, .bc7, bc7, 1, .{}, .{});
    defer testing.allocator.free(blocks_plain);
    try testing.expectEqualSlices(u8, blocks_plain, blocks);
    const bc5 = try encodeLevel(testing.allocator, img, .bc5, bc7, 1, .{}, .{ .bc4_channel = 9 });
    defer testing.allocator.free(bc5);
    const bc5_plain = try encodeLevel(testing.allocator, img, .bc5, bc7, 1, .{}, .{});
    defer testing.allocator.free(bc5_plain);
    try testing.expectEqualSlices(u8, bc5_plain, bc5);
}

test "a short BC4 band matches one thread when the destination starts as noise" {
    // 9x1 is three blocks. Eight workers is more than the block count, so the
    // last band is a single block and two of the requested workers are not
    // started. The destination starts as noise, so a skipped block stays 0xA5.
    var pixels: [9]image.Rgba8 = undefined;
    for (&pixels, 0..) |*pixel, i| pixel.* = .{ @intCast(i * 20), 30, 40, 255 };
    const img = image.Image.init(9, 1, &pixels);
    const count: usize = 3;
    const cpu = std.Thread.getCpuCount() catch 1;
    try testing.expect(workerCount(8, count, cpu) > 1);

    var one: [24]u8 = @splat(0xA5);
    var many: [24]u8 = @splat(0xA5);
    const job_one = BlockJob{
        .img = img,
        .format = .bc4,
        .bc1 = .{},
        .bc45 = .{ .hq = false },
        .blocks = &one,
        .blocks_x = count,
        .block_bytes = 8,
    };
    encodeBlockRange(&job_one, 0, count);
    var job_many = job_one;
    job_many.blocks = &many;
    try encodeBlocks(testing.allocator, &job_many, count, 8);
    try testing.expect(!std.mem.allEqual(u8, &one, 0xA5));
    try testing.expectEqualSlices(u8, &one, &many);
}

test "BC4 worker bands cover uneven levels byte for byte" {
    const width = 9;
    const blocks_x = 3;
    const block_bytes = 8;
    var pixels: [width * 9]image.Rgba8 = undefined;
    for (&pixels, 0..) |*pixel, i| pixel.* = .{ @truncate(i * 17), 30, 40, 255 };

    const cases = [_]struct { height: usize, threads: usize }{
        .{ .height = 9, .threads = 4 }, // Nine blocks across four uneven bands.
        .{ .height = 1, .threads = 8 }, // Three blocks and eight requested workers.
    };
    for (cases) |case| {
        const count = blocks_x * ((case.height + 3) / 4);
        const len = count * block_bytes;
        var one: [9 * block_bytes]u8 = @splat(0x5A);
        var many: [9 * block_bytes]u8 = @splat(0xA5);
        var job: BlockJob = .{
            .img = image.Image.init(width, case.height, pixels[0 .. width * case.height]),
            .format = .bc4,
            .bc1 = .{},
            .bc45 = .{ .hq = false },
            .blocks = one[0..len],
            .blocks_x = blocks_x,
            .block_bytes = block_bytes,
        };
        try encodeBlocks(testing.allocator, &job, count, 1);
        job.blocks = many[0..len];

        // The single-thread branch bypasses the worker allocation.
        try testing.expectError(error.OutOfMemory, encodeBlocks(std.mem.Allocator.failing, &job, count, case.threads));
        try testing.expect(std.mem.allEqual(u8, job.blocks, 0xA5));
        try encodeBlocks(testing.allocator, &job, count, case.threads);
        try testing.expectEqualSlices(u8, one[0..len], many[0..len]);
    }
}

test "the threaded BC1-BC5 encoder matches the single-threaded one" {
    const allocator = testing.allocator;
    const decoded = try png.decode(allocator, @embedFile("png/fixtures/rgb8_filters_7x5.png"));
    defer decoded.deinit(allocator);
    const img = image.Image.init(decoded.width, decoded.height, decoded.pixels);
    const params = bc7e.Params.fast(.linear);

    for ([_]texture.Format{ .bc1, .bc3, .bc4, .bc5 }) |format| {
        const one = try encodeLevel(allocator, img, format, .{ .params = &params }, 1, .{}, .{});
        defer allocator.free(one);
        const many = try encodeLevel(allocator, img, format, .{ .params = &params }, 4, .{}, .{});
        defer allocator.free(many);
        try testing.expectEqualSlices(u8, one, many);
    }
}

test "BC1-BC5 worker bands cover uneven block ranges byte for byte" {
    var pixels: [9 * 9]image.Rgba8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x42414e44);
    prng.random().bytes(std.mem.sliceAsBytes(&pixels));

    for ([_]usize{ 9, 1 }) |height| {
        const img = image.Image.init(9, height, pixels[0 .. 9 * height]);
        const count = 3 * ((height + 3) / 4);
        const threads: usize = if (height == 9) 4 else 8;
        for ([_]texture.Format{ .bc1, .bc1_rgba, .bc3, .bc4, .bc5 }) |format| {
            const block_bytes = texture.blockBytes(format);
            const len = count * block_bytes;
            var one: [9 * 16]u8 = @splat(0x5A);
            var many: [9 * 16]u8 = @splat(0xA5);
            var job = BlockJob{
                .img = img,
                .format = format,
                .bc1 = .{ .allow_3color = format == .bc1_rgba, .transparent_black = format == .bc1_rgba },
                .bc45 = .{},
                .blocks = one[0..len],
                .blocks_x = 3,
                .block_bytes = block_bytes,
            };
            try encodeBlocks(std.mem.Allocator.failing, &job, count, 1);
            job.blocks = many[0..len];
            // Only the worker path allocates. A silent fallback would succeed.
            try testing.expectError(error.OutOfMemory, encodeBlocks(std.mem.Allocator.failing, &job, count, threads));
            try encodeBlocks(testing.allocator, &job, count, threads);
            try testing.expectEqualSlices(u8, one[0..len], many[0..len]);
        }
    }
}

test "PNG to BC7 to DDS, one level" {
    const allocator = testing.allocator;
    const decoded = try png.decode(allocator, @embedFile("png/fixtures/rgba8_5x4.png"));
    defer decoded.deinit(allocator);

    const img = image.Image.init(decoded.width, decoded.height, decoded.pixels);
    const params = bc7e.Params.fast(.linear);
    const blocks = try encodeLevel(allocator, img, .bc7, .{ .params = &params }, 1, .{}, .{});
    defer allocator.free(blocks);
    try testing.expectEqual(@as(usize, 32), blocks.len); // 2 blocks

    const level = [_]dds.Level{.{ .width = 5, .height = 4, .blocks = blocks }};
    var out = std.Io.Writer.Allocating.init(allocator);
    defer out.deinit();
    try dds.write(&out.writer, .bc7, 5, 4, false, &level);

    const bytes = out.written();
    try testing.expectEqual(@as(usize, dds.data_offset + 32), bytes.len);
    const header = try dds.parseHeader(bytes);
    try testing.expectEqual(@as(usize, 5), header.width);
    try testing.expectEqual(@as(usize, 4), header.height);
    try testing.expectEqual(@as(usize, 1), header.mip_count);
    try testing.expectEqual(@as(u32, 98), header.dxgi_format);
    // A different valid payload of the same length still parses. The file
    // must hold these blocks, and the blocks must be this image.
    try testing.expectEqualSlices(u8, blocks, bytes[dds.data_offset..]);
    try expectBc7Blocks(allocator, img, &params, blocks);
}

fn expectBc7Blocks(allocator: std.mem.Allocator, img: image.Image, params: *const bc7e.Params, blocks: []const u8) !void {
    const texels = try image.blockTexels(allocator, img);
    defer allocator.free(texels);
    const direct = try allocator.alloc(u8, blocks.len);
    defer allocator.free(direct);
    try bc7e.compressBlocks(direct, texels, params);
    try testing.expectEqualSlices(u8, direct, blocks);
}

test "the scalar BC7 encoder goes through the same block path" {
    const allocator = testing.allocator;
    const decoded = try png.decode(allocator, @embedFile("png/fixtures/rgba8_5x4.png"));
    defer decoded.deinit(allocator);
    const img = image.Image.init(decoded.width, decoded.height, decoded.pixels);

    var bc7e_params = bc7e.Params.fast(.linear);
    var scalar_params = bc7enc.Params.initLinear();
    var reduced_params = bc7enc.reducedEntropyParams(.linear, false);
    const texels = try image.blockTexels(allocator, img);
    defer allocator.free(texels);
    const configs = [_]*const bc7enc.Params{ &scalar_params, &reduced_params };
    for (configs) |scalar| {
        const blocks = try encodeLevel(allocator, img, .bc7, .{ .encoder = .scalar, .params = &bc7e_params, .scalar = scalar }, 1, .{}, .{});
        defer allocator.free(blocks);
        try testing.expectEqual(@as(usize, 32), blocks.len); // 2 blocks
        const direct = try allocator.alloc(u8, blocks.len);
        defer allocator.free(direct);
        // Decoding the blocks only proves they are some valid BC7. They have
        // to be this parameter set's encoding of the padded image.
        try bc7enc.compressBlocks(direct, texels, scalar);
        try testing.expectEqualSlices(u8, direct, blocks);
    }
}

test "the scalar mode-6 option parses and reaches the encoder" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const args = [_][]const u8{ "bc7enc", "--bc7-encoder", "scalar", "--scalar-mode6-only", "texture.png" };
    const options = try parsedOptions(arena, &args);
    try testing.expect(options.scalar_mode6_only);
    try testing.expectEqual(Bc7Encoder.scalar, options.bc7_encoder);
    try testing.expectEqualStrings("texture.dds", options.output);
}

test "a ktx2 suffix selects KTX2 regardless of case" {
    const cases = [_]struct { name: []const u8, format: OutputFormat }{
        .{ .name = "a.ktx2", .format = .ktx2 },
        .{ .name = "a.KTX2", .format = .ktx2 },
        .{ .name = "dir\\a.Ktx2", .format = .ktx2 },
        .{ .name = "texture.ktx2", .format = .ktx2 },
        .{ .name = "texture.KTX2", .format = .ktx2 },
        .{ .name = "dir\\texture.Ktx2", .format = .ktx2 },
        .{ .name = "a.ktx", .format = .dds },
        .{ .name = "a.KTX", .format = .dds },
        .{ .name = "a.dds", .format = .dds },
        .{ .name = "texture.ktx", .format = .dds },
        .{ .name = "texture.KTX", .format = .dds },
        .{ .name = "texture.dds", .format = .dds },
        .{ .name = "ktx2", .format = .dds },
        .{ .name = "notktx2", .format = .dds },
    };
    for (cases) |case| try testing.expectEqual(case.format, inferFormat(case.name));
}

test "an output whose resolved path is the input is refused" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const same = [_][]const u8{ "bc7enc", "texture.png", "-o", "./texture.png" };
    try testing.expectError(error.InputIsOutput, parseArgs(arena, &same));

    const other = [_][]const u8{ "bc7enc", "texture.png", "-o", "other.dds" };
    const options = try parsedOptions(arena, &other);
    try testing.expectEqualStrings("other.dds", options.output);

    // FAT and exFAT report no inode, and Windows opens either spelling as
    // the same file. A case-sensitive compare would encode and then truncate
    // the source. Linux keeps both names.
    const folded = [_][]const u8{ "bc7enc", "texture.png", "-o", "Texture.PNG" };
    if (builtin.os.tag == .windows) {
        try testing.expectError(error.InputIsOutput, parseArgs(arena, &folded));
    } else {
        const folded_options = try parsedOptions(arena, &folded);
        try testing.expectEqualStrings("Texture.PNG", folded_options.output);
    }
}

test "an inode of zero is not a file identity" {
    // FAT and exFAT report inode 0 for every file. Matching those would
    // refuse the output of every encode on that volume. The path is what
    // still refuses an output that is the picture just read.
    const unknown: FileIdentity = .{ .device = 0, .inode = 0 };
    try testing.expect(!unknown.eql(unknown));
    // The publish check reopens the path it just created. On a volume that
    // reports inode 0, both reads are 0 and the file was not replaced.
    // `eql` answers a different question, and using it here drops the encode.
    try testing.expect(FileIdentity.identityStill(unknown, unknown));
    try testing.expect(!FileIdentity.identityStill(unknown, .{ .device = 1, .inode = 0 }));
    try testing.expect(!FileIdentity.identityStill(.{ .device = 0, .inode = 4 }, unknown));
    const named: FileIdentity = .{ .device = 0, .inode = 5 };
    try testing.expect(FileIdentity.identityStill(named, named));
    try testing.expect(!FileIdentity.identityStill(named, .{ .device = 0, .inode = 6 }));
    try testing.expect(named.eql(named));
    try testing.expect(!named.eql(.{ .device = 1, .inode = 5 }));
    try testing.expect(!named.eql(unknown));
    // The publish check uses the same zero. Two zeros are one unknown file,
    // not a path that was replaced; a zero next to a real inode was.
    try testing.expect(FileIdentity.unchanged(unknown, unknown));
    try testing.expect(FileIdentity.unchanged(named, named));
    try testing.expect(!FileIdentity.unchanged(named, .{ .device = 0, .inode = 6 }));
    try testing.expect(!FileIdentity.unchanged(named, unknown));
    try testing.expect(!FileIdentity.unchanged(unknown, named));
    try testing.expect(!FileIdentity.unchanged(.{ .device = 1, .inode = 0 }, .{ .device = 2, .inode = 0 }));
    try testing.expect(!FileIdentity.unchanged(.{ .device = 1, .inode = 5 }, .{ .device = 2, .inode = 5 }));

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expect(try sameFile(arena, unknown, "a.png", unknown, "./a.png"));
    try testing.expect(!try sameFile(arena, unknown, "a.png", unknown, "b.png"));
    // Two real inodes that differ are two files, even when the spellings match.
    try testing.expect(!try sameFile(arena, .{ .device = 0, .inode = 1 }, "a.png", .{ .device = 0, .inode = 2 }, "a.png"));
    if (builtin.os.tag == .windows) {
        try testing.expect(try sameFile(arena, unknown, "dir/a.png", unknown, "dir\\A.PNG"));
    } else {
        try testing.expect(!try sameFile(arena, unknown, "a.png", unknown, "A.png"));
    }
}

test "windows reserved device names are recognised with an extension" {
    try testing.expect(isReservedDeviceName("aux.dds"));
    try testing.expect(isReservedDeviceName("dir\\AUX.png"));
    try testing.expect(isReservedDeviceName("dir/NUL.txt"));
    try testing.expect(isReservedDeviceName("CON:"));
    try testing.expect(isReservedDeviceName("com1."));
    try testing.expect(isReservedDeviceName("LPT9 "));
    try testing.expect(!isReservedDeviceName("console.png"));
    try testing.expect(!isReservedDeviceName("COM10"));
    try testing.expect(!isReservedDeviceName("photo.dds"));
    try testing.expect(!isReservedDeviceName("-"));
}

test "Windows output names with trailing dots or spaces are ambiguous outside the verbatim namespace" {
    try testing.expect(ambiguousWindowsOutputName("C:\\textures\\image.ktx2."));
    try testing.expect(ambiguousWindowsOutputName("textures/image.dds "));
    try testing.expect(!ambiguousWindowsOutputName("C:\\textures\\image.ktx2"));
    try testing.expect(!ambiguousWindowsOutputName("\\\\?\\C:\\textures\\image.ktx2."));
    try testing.expect(!ambiguousWindowsOutputName("\\??\\C:\\textures\\image.dds "));
}

test "the default output extension uses native path rules" {
    // The default is INPUT with its extension replaced. A dot that begins the
    // final component is the name, not an extension: `.photo` already becomes
    // `.photo.dds`, and the same name under a directory must not become
    // `dir/.dds`.
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const bare = [_][]const u8{ "bc7enc", ".photo" };
    const bare_options = try parsedOptions(arena, &bare);
    try testing.expectEqualStrings(".photo.dds", bare_options.output);

    const nested = [_][]const u8{ "bc7enc", "dir/.photo" };
    const nested_options = try parsedOptions(arena, &nested);
    try testing.expectEqualStrings("dir/.photo.dds", nested_options.output);

    const backslash = [_][]const u8{ "bc7enc", "dir\\.photo" };
    const backslash_options = try parsedOptions(arena, &backslash);
    if (builtin.os.tag == .windows) {
        try testing.expectEqualStrings("dir\\.photo.dds", backslash_options.output);

        const drive_relative = [_][]const u8{ "bc7enc", "C:.photo" };
        const drive_options = try parsedOptions(arena, &drive_relative);
        try testing.expectEqualStrings("C:.photo.dds", drive_options.output);
    } else {
        try testing.expectEqualStrings("dir\\.dds", backslash_options.output);
    }

    const ext = [_][]const u8{ "bc7enc", "dir/.photo.png", "--format", "ktx2" };
    const ext_options = try parsedOptions(arena, &ext);
    try testing.expectEqualStrings("dir/.photo.ktx2", ext_options.output);
}

test "a ktx2 output name is recognised in any case" {
    try testing.expectEqual(OutputFormat.ktx2, inferFormat("texture.ktx2"));
    try testing.expectEqual(OutputFormat.ktx2, inferFormat("texture.KTX2"));
    try testing.expectEqual(OutputFormat.ktx2, inferFormat("dir\\texture.Ktx2"));
    try testing.expectEqual(OutputFormat.dds, inferFormat("texture.ktx"));
    try testing.expectEqual(OutputFormat.dds, inferFormat("texture.KTX"));
    try testing.expectEqual(OutputFormat.dds, inferFormat("texture.dds"));
    try testing.expectEqual(OutputFormat.dds, inferFormat("notktx2"));
}

test "the scalar parameters keep reduced entropy's filterbank off" {
    var options: Options = .{ .bc7_encoder = .scalar, .reduced_entropy = true };
    const reduced = scalarEncoderParams(&options, .linear);
    try testing.expect(!reduced.mode17_partition_estimation_filterbank);
    try testing.expectEqual(@as(u32, 4), reduced.uber_level);
    try testing.expectEqual(bc7enc.MAX_PARTITIONS, reduced.max_partitions);
    try testing.expect(!reduced.perceptual);

    // Only an explicit option turns the filterbank back on.
    options.scalar_filterbank = true;
    options.scalar_filterbank_set = true;
    try testing.expect(scalarEncoderParams(&options, .linear).mode17_partition_estimation_filterbank);

    options = .{ .bc7_encoder = .scalar };
    try testing.expect(scalarEncoderParams(&options, .linear).mode17_partition_estimation_filterbank);
    try testing.expect(scalarEncoderParams(&options, .perceptual).perceptual);

    options.scalar_mode6_only = true;
    try testing.expectEqual(@as(u32, 1 << 6), scalarEncoderParams(&options, .linear).mode_mask);
}

test "the RDO option ranges reject values upstream clamps" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const Case = struct { flag: []const u8, value: []const u8, err: anyerror };
    const cases = [_]Case{
        .{ .flag = "--rdo-lambda", .value = "500.5", .err = error.BadRdoLambda },
        .{ .flag = "--rdo-lookback", .value = "7", .err = error.BadRdoLookback },
        .{ .flag = "--rdo-lookback", .value = "131073", .err = error.BadRdoLookback },
        .{ .flag = "--rdo-smooth-scale", .value = "0.5", .err = error.BadRdoSmoothScale },
        .{ .flag = "--rdo-smooth-scale", .value = "501", .err = error.BadRdoSmoothScale },
        .{ .flag = "--rdo-max-smooth-stddev", .value = "300", .err = error.BadRdoMaxStdDev },
        .{ .flag = "--rdo-rms-ratio", .value = "0", .err = error.BadRdoRmsRatio },
    };
    for (cases) |case| {
        const args = [_][]const u8{ "bc7enc", case.flag, case.value, "texture.png" };
        try testing.expectError(case.err, parseArgs(arena, &args));
    }

    // The boundary values parse, and reach the settings unchanged.
    const args = [_][]const u8{
        "bc7enc",          "--rdo-lambda",            "500",
        "--rdo-lookback",  "131072",                  "--rdo-smooth-scale",
        "500",             "--rdo-max-smooth-stddev", "0.000125",
        "--rdo-rms-ratio", "0.5",                     "texture.png",
    };
    const options = try parsedOptions(arena, &args);
    try testing.expectEqual(@as(f32, 500), options.rdo.lambda);
    try testing.expectEqual(@as(u32, 131072), options.rdo.lookback_window_size);
    try testing.expectEqual(@as(f32, 500), options.rdo.smooth_scale);
    try testing.expect(options.rdo.custom_smooth_scale);
    try testing.expectEqual(@as(f32, 0.000125), options.rdo.max_smooth_block_std_dev);
    try testing.expectEqual(@as(f32, 0.5), options.rdo.max_allowed_rms_increase_ratio);
}

test "encoder options keep the documented edge and the value they name" {
    // These flags decide the bytes. The help text names the edges: BC1 level
    // 19 is upstream's hidden mode and 20 is not, a BC4/BC5 radius is 0..32,
    // a channel index is 0..3, and reduced entropy is refused unless the
    // scalar BC7 encoder is selected.
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const Reject = struct { args: []const []const u8, err: anyerror };
    const rejected = [_]Reject{
        .{ .args = &.{ "bc7enc", "--bc1-level", "20", "a.png" }, .err = error.BadBc1Level },
        .{ .args = &.{ "bc7enc", "--bc1-level", "x", "a.png" }, .err = error.BadBc1Level },
        .{ .args = &.{ "bc7enc", "--bc45-radius", "33", "a.png" }, .err = error.BadBc45Radius },
        .{ .args = &.{ "bc7enc", "--bc4-channel", "4", "a.png" }, .err = error.BadBc45Channel },
        .{ .args = &.{ "bc7enc", "--bc5-channels", "4,0", "a.png" }, .err = error.BadBc45Channel },
        .{ .args = &.{ "bc7enc", "--bc5-channels", "1", "a.png" }, .err = error.BadBc45Channel },
        .{ .args = &.{ "bc7enc", "--bc45-hq", "maybe", "a.png" }, .err = error.BadBc45Hq },
        .{ .args = &.{ "bc7enc", "--bc45-modes", "7", "a.png" }, .err = error.BadBc45Modes },
        .{ .args = &.{ "bc7enc", "--bc1-approx", "intel", "a.png" }, .err = error.BadBc1Approx },
        .{ .args = &.{ "bc7enc", "--scalar-uber", "5", "a.png" }, .err = error.BadScalarUber },
        .{ .args = &.{ "bc7enc", "--scalar-max-partitions", "65", "a.png" }, .err = error.BadScalarPartitions },
        .{ .args = &.{ "bc7enc", "--preset", "slower", "a.png" }, .err = error.BadPreset },
        .{ .args = &.{ "bc7enc", "-u", "7", "a.png" }, .err = error.BadPreset },
        .{ .args = &.{ "bc7enc", "--pixel-format", "bc2", "a.png" }, .err = error.BadPixelFormat },
        .{ .args = &.{ "bc7enc", "--format", "ktx", "a.png" }, .err = error.BadFormat },
        .{ .args = &.{ "bc7enc", "--reduced-entropy", "a.png" }, .err = error.ReducedEntropyNeedsScalar },
        .{ .args = &.{ "bc7enc", "--bc7-encoder", "scalar", "--reduced-entropy", "--pixel-format", "bc1", "a.png" }, .err = error.ReducedEntropyNeedsBc7 },
        .{ .args = &.{ "bc7enc", "--reduced-weight-modes", "off", "a.png" }, .err = error.ReducedToggleNeedsReducedEntropy },
    };
    for (rejected) |case| try testing.expectError(case.err, parseArgs(arena, case.args));

    const accepted = [_][]const u8{
        "bc7enc",
        "--bc1-level",
        "19",
        "--bc1-3color",
        "--bc1-transparent-black",
        "--bc1-approx",
        "nvidia",
        "--bc4-channel",
        "3",
        "--bc5-channels",
        "2,3",
        "--bc45-hq",
        "off",
        "--bc45-modes",
        "6",
        "--bc45-radius",
        "32",
        "--preset",
        "ultrafast",
        "--format",
        "ktx2",
        "--bc7-encoder",
        "scalar",
        "--scalar-uber",
        "0",
        "--scalar-max-partitions",
        "0",
        "--reduced-entropy",
        "--reduced-weight-modes",
        "off",
        "--reduced-low-freq-partitions",
        "off",
        "--reduced-quant-mode6",
        "off",
        "--reduced-pbit1-weighting",
        "off",
        "--scalar-filterbank",
        "on",
        "a.png",
    };
    const options = try parsedOptions(arena, &accepted);
    try testing.expectEqual(@as(u8, 19), options.bc1.level);
    try testing.expect(options.bc1.allow_3color);
    try testing.expect(options.bc1.transparent_black);
    try testing.expectEqual(rgbcx.Bc1Approx.nvidia, options.bc1.approx);
    try testing.expectEqual(@as(usize, 3), options.bc45.bc4_channel);
    try testing.expectEqual(@as(usize, 2), options.bc45.bc5_chan0);
    try testing.expectEqual(@as(usize, 3), options.bc45.bc5_chan1);
    try testing.expect(!options.bc45.hq);
    try testing.expectEqual(rgbcx.BC4_USE_MODE6_FLAG, options.bc45.mode_flags);
    try testing.expectEqual(@as(u32, 32), options.bc45.search_radius);
    try testing.expectEqual(@as(u8, 0), options.preset);
    try testing.expectEqual(OutputFormat.ktx2, options.format.?);
    try testing.expectEqualStrings("a.ktx2", options.output);
    try testing.expectEqual(Bc7Encoder.scalar, options.bc7_encoder);
    try testing.expectEqual(@as(u32, 0), options.scalar_uber);
    try testing.expectEqual(@as(u32, 0), options.scalar_max_partitions);
    try testing.expect(options.reduced_entropy);
    try testing.expect(!options.reduced_policy.weight_modes);
    try testing.expect(!options.reduced_policy.low_frequency_partitions);
    try testing.expect(!options.reduced_policy.quant_mode6_endpoints);
    try testing.expect(!options.reduced_policy.pbit1_weighting);
    try testing.expect(options.scalar_filterbank);
    try testing.expect(options.scalar_filterbank_set);

    // The other legal edge, and the defaults a missing flag leaves behind.
    // `-u 6` and `--preset slowest` are the same preset; checked apart so one
    // cannot hide a wrong mapping in the other.
    const slowest = try parsedOptions(arena, &.{ "bc7enc", "--preset", "slowest", "a.png" });
    try testing.expectEqual(@as(u8, 6), slowest.preset);
    const numbered = try parsedOptions(arena, &.{ "bc7enc", "-u", "6", "a.png" });
    try testing.expectEqual(@as(u8, 6), numbered.preset);
    const edges = try parsedOptions(arena, &.{
        "bc7enc",
        "--bc1-level",
        "0",
        "--bc45-radius",
        "0",
        "--bc45-modes",
        "8",
        "--bc45-hq",
        "on",
        "--pixel-format",
        "bc1",
        "--scalar-uber",
        "4",
        "--scalar-max-partitions",
        "64",
        "a.png",
    });
    try testing.expectEqual(@as(u8, 0), edges.bc1.level);
    try testing.expect(!edges.bc1.allow_3color);
    try testing.expect(!edges.bc1.transparent_black);
    try testing.expectEqual(rgbcx.Bc1Approx.ideal, edges.bc1.approx);
    try testing.expectEqual(@as(u32, 0), edges.bc45.search_radius);
    try testing.expectEqual(rgbcx.BC4_USE_MODE8_FLAG, edges.bc45.mode_flags);
    try testing.expect(edges.bc45.hq);
    try testing.expectEqual(@as(usize, 0), edges.bc45.bc4_channel);
    try testing.expectEqual(texture.Format.bc1, edges.pixel_format);
    try testing.expectEqual(@as(u32, 4), edges.scalar_uber);
    try testing.expectEqual(@as(u32, 64), edges.scalar_max_partitions);
    try testing.expectEqualStrings("a.dds", edges.output);
}

test "the unpack decoder clips a partial block to the image" {
    const allocator = testing.allocator;
    // 5x4 is two blocks; the second contributes only its first column. The
    // endpoints are white and black with a selector per texel, so a shifted
    // or swapped copy is a different colour. A solid block is the same
    // colour in every position, and the old checks passed for one.
    var left_bytes: [8]u8 = undefined;
    var right_bytes: [8]u8 = undefined;
    std.mem.writeInt(u16, left_bytes[0..2], 0xFFFF, .little);
    std.mem.writeInt(u16, left_bytes[2..4], 0x0000, .little);
    std.mem.writeInt(u16, right_bytes[0..2], 0xFFFF, .little);
    std.mem.writeInt(u16, right_bytes[2..4], 0x0000, .little);
    for (0..4) |y| {
        var left_row: u8 = 0;
        var right_row: u8 = 0;
        for (0..4) |x| {
            const left_sel: u8 = @intCast((x + y) % 4);
            const right_sel: u8 = @intCast((x + y + 1) % 4);
            left_row |= left_sel << @intCast(x * 2);
            right_row |= right_sel << @intCast(x * 2);
        }
        left_bytes[4 + y] = left_row;
        right_bytes[4 + y] = right_row;
    }

    var blocks: [16]u8 = undefined;
    blocks[0..8].* = left_bytes;
    blocks[8..16].* = right_bytes;

    var left: [16]image.Rgba8 = undefined;
    var right: [16]image.Rgba8 = undefined;
    _ = variants.decodeBc1(&left_bytes, &left, .ideal);
    _ = variants.decodeBc1(&right_bytes, &right, .ideal);
    // Adjacent texels, the next row, the column past the image, and the seam
    // differ. If they did not, a one-texel shift would still match.
    try testing.expect(!std.mem.eql(u8, &left[0], &left[1]));
    try testing.expect(!std.mem.eql(u8, &left[0], &left[4]));
    try testing.expect(!std.mem.eql(u8, &right[0], &right[1]));
    try testing.expect(!std.mem.eql(u8, &left[3], &right[0]));

    const empty = try allocator.alloc(image.Rgba8, 5 * 4);
    defer allocator.free(empty);
    const pixels = try decodeTopLevel(allocator, image.Image.init(5, 4, empty), .bc1, &blocks, .{});
    defer allocator.free(pixels);
    try testing.expectEqual(@as(usize, 20), pixels.len);

    const width: usize = 5;
    for (0..4) |y| {
        for (0..width) |x| {
            const decoded = if (x < 4) left[y * 4 + x] else right[y * 4 + (x - 4)];
            try testing.expectEqual(decoded, pixels[y * width + x]);
        }
    }
}

test "encodeLevel rejects a buffer that does not match its dimensions" {
    var pixels = [_]image.Rgba8{.{ 0, 0, 0, 255 }};
    const bad = image.Image{ .width = 2, .height = 2, .pixels = &pixels };
    const params = bc7e.Params.fast(.linear);
    try testing.expectError(error.LengthMismatch, encodeLevel(testing.allocator, bad, .bc7, .{ .params = &params }, 1, .{}, .{}));
    try testing.expectError(error.LengthMismatch, encodeLevel(testing.allocator, bad, .bc1, .{ .params = &params }, 1, .{}, .{}));
}

test "the unpack level needs its flags and a small value" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const no_unpack = [_][]const u8{ "bc7enc", "--mips", "--unpack-level", "1", "texture.png" };
    try testing.expectError(error.UnpackLevelNeedsUnpack, parseArgs(arena, &no_unpack));
    const no_mips = [_][]const u8{ "bc7enc", "--unpack", "x.png", "--unpack-level", "1", "texture.png" };
    try testing.expectError(error.UnpackLevelNeedsMips, parseArgs(arena, &no_mips));
    const too_high = [_][]const u8{ "bc7enc", "--mips", "--unpack", "x.png", "--unpack-level", "31", "texture.png" };
    try testing.expectError(error.BadUnpackLevel, parseArgs(arena, &too_high));

    const ok = [_][]const u8{ "bc7enc", "--mips", "--unpack", "x.png", "--unpack-level", "3", "texture.png" };
    const options = try parsedOptions(arena, &ok);
    try testing.expectEqual(@as(usize, 3), options.unpack_level);
    try testing.expect(options.unpack_level_set);
}

test "mips write a full chain and the sRGB format" {
    const allocator = testing.allocator;
    const decoded = try png.decode(allocator, @embedFile("png/fixtures/rgba8_5x4.png"));
    defer decoded.deinit(allocator);

    const chain = try image.generateMips(allocator, image.Image.init(decoded.width, decoded.height, decoded.pixels), .srgb);
    defer chain.deinit();
    try testing.expectEqual(@as(usize, 3), chain.levels.len);

    const params = bc7e.Params.fast(.linear);
    const blocks = try allocator.alloc([]const u8, chain.levels.len);
    defer allocator.free(blocks);
    const levels = try allocator.alloc(dds.Level, chain.levels.len);
    defer allocator.free(levels);
    for (chain.levels, 0..) |level, i| {
        blocks[i] = try encodeLevel(allocator, level, .bc7, .{ .params = &params }, 1, .{}, .{});
        levels[i] = .{ .width = level.width, .height = level.height, .blocks = blocks[i] };
    }
    defer for (blocks) |block| allocator.free(block);

    var out = std.Io.Writer.Allocating.init(allocator);
    defer out.deinit();
    try dds.write(&out.writer, .bc7, decoded.width, decoded.height, true, levels);

    const header = try dds.parseHeader(out.written());
    try testing.expectEqual(@as(usize, 3), header.mip_count);
    try testing.expectEqual(@as(u32, 99), header.dxgi_format);
    try testing.expectEqual(@as(usize, dds.data_offset + 32 + 16 + 16), out.written().len);
    // Levels 1 and 2 are both one block. The length check cannot tell them apart.
    var cursor: usize = dds.data_offset;
    for (blocks) |level_blocks| {
        try testing.expectEqualSlices(u8, level_blocks, out.written()[cursor..][0..level_blocks.len]);
        cursor += level_blocks.len;
    }
    try testing.expectEqual(out.written().len, cursor);
}

test "PNG to BC7 to KTX2" {
    const allocator = testing.allocator;
    const decoded = try png.decode(allocator, @embedFile("png/fixtures/rgba8_5x4.png"));
    defer decoded.deinit(allocator);

    const img = image.Image.init(decoded.width, decoded.height, decoded.pixels);
    const params = bc7e.Params.fast(.linear);
    const blocks = try encodeLevel(allocator, img, .bc7, .{ .params = &params }, 1, .{}, .{});
    defer allocator.free(blocks);

    const level = [_]ktx2.Level{.{ .width = 5, .height = 4, .blocks = blocks }};
    var out = std.Io.Writer.Allocating.init(allocator);
    defer out.deinit();
    try ktx2.write(&out.writer, .bc7, 5, 4, false, &level);

    const bytes = out.written();
    const header = try ktx2.parseHeader(bytes);
    try testing.expectEqual(@as(u32, 145), header.vk_format);
    try testing.expectEqual(@as(usize, 1), header.level_count);
    try testing.expectEqual(@as(usize, 148), header.base_data);

    const offset = std.mem.readInt(u64, bytes[80..88], .little);
    const length = std.mem.readInt(u64, bytes[88..96], .little);
    try testing.expectEqual(@as(u64, 160), offset);
    try testing.expectEqual(@as(u64, 32), length);
    const data_start: usize = @intCast(offset);
    try testing.expectEqualSlices(u8, blocks, bytes[data_start..][0..blocks.len]);
    try expectBc7Blocks(allocator, img, &params, blocks);
}

test "KTX2 output verification rejects overlapping levels and trailing data" {
    const block: [16]u8 = @splat(0xAB);
    const levels = [_]dds.Level{
        .{ .width = 4, .height = 4, .blocks = &block },
        .{ .width = 2, .height = 2, .blocks = &block },
    };
    var out = std.Io.Writer.Allocating.init(testing.allocator);
    defer out.deinit();
    try ktx2.write(&out.writer, .bc7, 4, 4, false, &levels);
    try checkContainer(out.written(), .ktx2, .bc7, false, &levels);

    const first_offset = out.written()[ktx2.header_size..][0..8];
    const second_offset = out.written()[ktx2.header_size + ktx2.level_index_size ..][0..8];
    const original = second_offset.*;
    second_offset.* = first_offset.*;
    try testing.expectError(error.LengthMismatch, checkContainer(out.written(), .ktx2, .bc7, false, &levels));
    second_offset.* = original;

    try out.writer.writeByte(0);
    try testing.expectError(error.LengthMismatch, checkContainer(out.written(), .ktx2, .bc7, false, &levels));
}

test "BC4 and BC5 levels write the matching container formats" {
    const allocator = testing.allocator;
    const decoded = try png.decode(allocator, @embedFile("png/fixtures/rgba8_5x4.png"));
    defer decoded.deinit(allocator);
    const img = image.Image.init(decoded.width, decoded.height, decoded.pixels);
    const params = bc7e.Params.fast(.linear);

    const bc4 = try encodeLevel(allocator, img, .bc4, .{ .params = &params }, 1, .{}, .{});
    defer allocator.free(bc4);
    try testing.expectEqual(@as(usize, 16), bc4.len);

    var dds_out = std.Io.Writer.Allocating.init(allocator);
    defer dds_out.deinit();
    const bc4_level = [_]texture.Level{.{ .width = 5, .height = 4, .blocks = bc4 }};
    try dds.write(&dds_out.writer, .bc4, 5, 4, true, &bc4_level);
    try testing.expectEqual(@as(u32, 80), (try dds.parseHeader(dds_out.written())).dxgi_format);
    try testing.expectEqualSlices(u8, bc4, dds_out.written()[dds.data_offset..][0..bc4.len]);

    var ktx_out = std.Io.Writer.Allocating.init(allocator);
    defer ktx_out.deinit();
    try ktx2.write(&ktx_out.writer, .bc4, 5, 4, true, &bc4_level);
    try testing.expectEqual(@as(u32, 139), (try ktx2.parseHeader(ktx_out.written())).vk_format);
    try expectLevel0Payload(ktx_out.written(), bc4);

    const bc5 = try encodeLevel(allocator, img, .bc5, .{ .params = &params }, 1, .{}, .{});
    defer allocator.free(bc5);
    try testing.expectEqual(@as(usize, 32), bc5.len);
    var ktx5 = std.Io.Writer.Allocating.init(allocator);
    defer ktx5.deinit();
    const bc5_level = [_]ktx2.Level{.{ .width = 5, .height = 4, .blocks = bc5 }};
    try ktx2.write(&ktx5.writer, .bc5, 5, 4, false, &bc5_level);
    try testing.expectEqual(@as(u32, 141), (try ktx2.parseHeader(ktx5.written())).vk_format);
    try expectLevel0Payload(ktx5.written(), bc5);
}

fn expectLevel0Payload(bytes: []const u8, blocks: []const u8) !void {
    const at: usize = @intCast(std.mem.readInt(u64, bytes[ktx2.header_size..][0..8], .little));
    const len: usize = @intCast(std.mem.readInt(u64, bytes[ktx2.header_size + 8 ..][0..8], .little));
    try testing.expectEqual(blocks.len, len);
    try testing.expectEqualSlices(u8, blocks, bytes[at..][0..blocks.len]);
}

test "the BC4 and BC5 quality options reach the block encoder" {
    const allocator = testing.allocator;
    const decoded = try png.decode(allocator, @embedFile("png/fixtures/rgba8_5x4.png"));
    defer decoded.deinit(allocator);
    const img = image.Image.init(decoded.width, decoded.height, decoded.pixels);
    const params = bc7e.Params.fast(.linear);
    const blocks_x = (img.width + 3) / 4;

    const cases = [_]struct { label: []const u8, options: Bc45Options }{
        .{ .label = "default", .options = .{} },
        .{ .label = "mode 6", .options = .{ .mode_flags = rgbcx.BC4_USE_MODE6_FLAG } },
        .{ .label = "mode 8", .options = .{ .mode_flags = rgbcx.BC4_USE_MODE8_FLAG } },
        .{ .label = "radius 9", .options = .{ .search_radius = 9 } },
        .{ .label = "fast", .options = .{ .hq = false } },
    };

    for (cases) |variant| {
        const bc4 = try encodeLevel(allocator, img, .bc4, .{ .params = &params }, 1, .{}, variant.options);
        defer allocator.free(bc4);
        const bc5 = try encodeLevel(allocator, img, .bc5, .{ .params = &params }, 1, .{}, variant.options);
        defer allocator.free(bc5);

        for (0..bc4.len / 8) |index| {
            errdefer std.debug.print("case {s}, block {d}\n", .{ variant.label, index });
            const block = extractBlock(img, index % blocks_x, index / blocks_x);
            var channel: [16]u8 = undefined;
            for (block, 0..) |pixel, i| channel[i] = pixel[variant.options.bc4_channel];

            const expected = if (variant.options.hq)
                rgbcx.encodeBc4Hq(&channel, variant.options.search_radius, variant.options.mode_flags, null).block
            else
                rgbcx.encodeBc4Basic(&channel);
            try testing.expectEqualSlices(u8, &expected, bc4[index * 8 ..][0..8]);

            const expected5 = if (variant.options.hq)
                rgbcx.encodeBc5Hq(&block, variant.options.bc5_chan0, variant.options.bc5_chan1, variant.options.search_radius, variant.options.mode_flags)
            else
                rgbcx.encodeBc5Basic(&block, variant.options.bc5_chan0, variant.options.bc5_chan1);
            try testing.expectEqualSlices(u8, &expected5, bc5[index * 16 ..][0..16]);
        }
    }
}

test "BC1 and BC3 levels write the matching container formats" {
    const allocator = testing.allocator;
    const decoded = try png.decode(allocator, @embedFile("png/fixtures/rgba8_5x4.png"));
    defer decoded.deinit(allocator);
    const img = image.Image.init(decoded.width, decoded.height, decoded.pixels);
    const params = bc7e.Params.fast(.linear);

    const bc1 = try encodeLevel(allocator, img, .bc1, .{ .params = &params }, 1, .{ .level = 10, .allow_3color = true, .transparent_black = true }, .{});
    defer allocator.free(bc1);
    try testing.expectEqual(@as(usize, 16), bc1.len); // two 8-byte blocks
    const blocks_x = (img.width + 3) / 4;
    for (0..bc1.len / 8) |index| {
        const block = extractBlock(img, index % blocks_x, index / blocks_x);
        const expected = rgbcx.encodeBc1(10, &block, true, true);
        try testing.expectEqualSlices(u8, &expected, bc1[index * 8 ..][0..8]);
    }

    var dds_out = std.Io.Writer.Allocating.init(allocator);
    defer dds_out.deinit();
    const bc1_level = [_]dds.Level{.{ .width = 5, .height = 4, .blocks = bc1 }};
    try dds.write(&dds_out.writer, .bc1, 5, 4, true, &bc1_level);
    try testing.expectEqual(@as(u32, 72), (try dds.parseHeader(dds_out.written())).dxgi_format);
    try testing.expectEqualSlices(u8, bc1, dds_out.written()[dds.data_offset..][0..bc1.len]);

    var ktx_out = std.Io.Writer.Allocating.init(allocator);
    defer ktx_out.deinit();
    try ktx2.write(&ktx_out.writer, .bc1, 5, 4, false, &bc1_level);
    try testing.expectEqual(@as(u32, 131), (try ktx2.parseHeader(ktx_out.written())).vk_format);
    try expectLevel0Payload(ktx_out.written(), bc1);

    var ktx_rgba = std.Io.Writer.Allocating.init(allocator);
    defer ktx_rgba.deinit();
    try ktx2.write(&ktx_rgba.writer, .bc1_rgba, 5, 4, false, &bc1_level);
    const rgba_header = try ktx2.parseHeader(ktx_rgba.written());
    try testing.expectEqual(@as(u32, 133), rgba_header.vk_format);
    // DFD sample 0 channelType is at dfdByteOffset + 31.
    try testing.expectEqual(@as(u8, 1), ktx_rgba.written()[rgba_header.dfd_offset + 31]);
    try expectLevel0Payload(ktx_rgba.written(), bc1);

    const bc3 = try encodeLevel(allocator, img, .bc3, .{ .params = &params }, 1, .{ .level = 10 }, .{});
    defer allocator.free(bc3);
    try testing.expectEqual(@as(usize, 32), bc3.len); // two 16-byte blocks

    var dds3 = std.Io.Writer.Allocating.init(allocator);
    defer dds3.deinit();
    const bc3_level = [_]dds.Level{.{ .width = 5, .height = 4, .blocks = bc3 }};
    try dds.write(&dds3.writer, .bc3, 5, 4, false, &bc3_level);
    try testing.expectEqual(@as(u32, 77), (try dds.parseHeader(dds3.written())).dxgi_format);
    try testing.expectEqualSlices(u8, bc3, dds3.written()[dds.data_offset..][0..bc3.len]);
    for (0..bc3.len / 16) |index| {
        const block = extractBlock(img, index % blocks_x, index / blocks_x);
        const expected = rgbcx.encodeBc3(10, &block, 5, rgbcx.BC4_USE_ALL_MODES);
        try testing.expectEqualSlices(u8, &expected, bc3[index * 16 ..][0..16]);
    }
}

test "an in-place output rewrite holds the lock through rollback" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = "output";
    const file = try tmp.dir.createFile(io, path, .{ .read = true });
    defer file.close(io);
    const other = try tmp.dir.openFile(io, path, .{ .mode = .read_write });
    defer other.close(io);
    const supported = other.tryLock(io, .exclusive) catch |err| switch (err) {
        error.FileLocksUnsupported => return error.SkipZigTest,
        else => return err,
    };
    try testing.expect(supported);
    other.unlock(io);

    const probe = struct {
        fn write(writer: *std.Io.Writer, contender: std.Io.File) !void {
            const acquired = try contender.tryLock(testing.io, .exclusive);
            defer if (acquired) contender.unlock(testing.io);
            try testing.expect(!acquired);
            try writer.writeAll("partial output");
            try writer.flush();
            return error.Interrupted;
        }
    };
    try file.writePositionalAll(io, "previous output", 0);
    try testing.expectError(error.Interrupted, rewriteOutput(io, file, path, true, probe.write, .{other}));
    try testing.expect(try other.tryLock(io, .exclusive));
    defer other.unlock(io);
    try testing.expectEqual(@as(u64, 0), (try other.stat(io)).size);
}

test "an in-place overwrite holds the file lock while writing" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const file = try tmp.dir.createFile(io, "out", .{ .read = true });
    defer file.close(io);
    try file.writePositionalAll(io, "previous contents", 0);
    const observer = try tmp.dir.openFile(io, "out", .{ .mode = .read_write });
    defer observer.close(io);
    const supported = observer.tryLock(io, .exclusive) catch |err| switch (err) {
        error.FileLocksUnsupported => return error.SkipZigTest,
        else => return err,
    };
    try testing.expect(supported);
    observer.unlock(io);

    const Probe = struct {
        fn write(writer: *std.Io.Writer, test_io: std.Io, other: std.Io.File) !void {
            const acquired = try other.tryLock(test_io, .exclusive);
            defer if (acquired) other.unlock(test_io);
            try testing.expect(!acquired);
            try writer.writeAll("new");
        }
    };
    try rewriteOutput(io, file, "out", true, Probe.write, .{ io, observer });

    try testing.expect(try observer.tryLock(io, .exclusive));
    observer.unlock(io);
    var contents: [16]u8 = undefined;
    const len = try observer.readPositionalAll(io, &contents, 0);
    try testing.expectEqualStrings("new", contents[0..len]);
}

test "bounded input reads reject oversized regular files before allocating" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const contents = "data";
    try tmp.dir.writeFile(io, .{ .sub_path = "input", .data = contents });
    const file = try tmp.dir.openFile(io, "input", .{});
    defer file.close(io);

    try testing.expectError(error.StreamTooLong, readBoundedInput(io, testing.failing_allocator, file, contents.len - 1));
    const bytes = try readBoundedInput(io, testing.allocator, file, contents.len);
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings(contents, bytes);
}

fn expectFileContents(dir: std.Io.Dir, path: []const u8, expected: []const u8) !void {
    const io = testing.io;
    const file = try dir.openFile(io, path, .{});
    defer file.close(io);
    try testing.expectEqual(@as(u64, expected.len), (try file.stat(io)).size);
    const contents = try testing.allocator.alloc(u8, expected.len);
    defer testing.allocator.free(contents);
    try testing.expectEqual(expected.len, try file.readPositionalAll(io, contents, 0));
    try testing.expectEqualSlices(u8, expected, contents);
}

test "a rejected container does not replace the previous file" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const dest = "out.dds";
    const Permissions = std.Io.File.Permissions;
    const private_permissions: Permissions = if (comptime @hasDecl(Permissions, "fromMode"))
        .fromMode(0o600)
    else
        .default_file;
    {
        const file = try tmp.dir.createFile(io, dest, .{ .permissions = private_permissions });
        defer file.close(io);
        try file.writePositionalAll(io, "KEEP", 0);
    }
    const existing = try tmp.dir.openFile(io, dest, .{});
    const identity = try openFileIdentity(io, existing);
    existing.close(io);

    // The payload fills a readback chunk on its own. The headers make both
    // containers need a second, partial read.
    const size = 256;
    const blocks = try testing.allocator.alloc(u8, texture.levelSize(.bc7, size, size));
    defer testing.allocator.free(blocks);
    @memset(blocks, 0xAB);
    const levels = [_]texture.Level{.{ .width = size, .height = size, .blocks = blocks }};
    try testing.expectError(error.Truncated, publishRegularFile(io, tmp.dir, dest, "nope", identity, private_permissions, .dds, .bc7, false, &levels));
    try expectFileContents(tmp.dir, dest, "KEEP");

    var staged = std.Io.Writer.Allocating.init(testing.allocator);
    defer staged.deinit();
    try dds.write(&staged.writer, .bc7, size, size, false, &levels);
    var flipped = try testing.allocator.dupe(u8, staged.written());
    defer testing.allocator.free(flipped);
    flipped[flipped.len - 1] ^= 0xFF;
    try testing.expectError(error.LengthMismatch, publishRegularFile(io, tmp.dir, dest, flipped, identity, private_permissions, .dds, .bc7, false, &levels));
    try expectFileContents(tmp.dir, dest, "KEEP");

    try tmp.dir.rename(dest, tmp.dir, "moved.dds", io);
    try tmp.dir.createDir(io, dest, .default_dir);
    try testing.expectError(error.OutputChanged, publishRegularFile(io, tmp.dir, dest, staged.written(), identity, private_permissions, .dds, .bc7, false, &levels));
    try tmp.dir.deleteDir(io, dest);
    try tmp.dir.rename("moved.dds", tmp.dir, dest, io);
    try expectFileContents(tmp.dir, dest, "KEEP");

    try publishRegularFile(io, tmp.dir, dest, staged.written(), identity, private_permissions, .dds, .bc7, false, &levels);
    try expectFileContents(tmp.dir, dest, staged.written());
    const replaced = try tmp.dir.openFile(io, dest, .{});
    defer replaced.close(io);
    if (comptime @hasDecl(Permissions, "toMode")) {
        try testing.expectEqual(@as(std.posix.mode_t, 0), (try replaced.stat(io)).permissions.toMode() & 0o077);
    }
    // The same publish path accepts a KTX2 file the header parser reads back.
    const ktx_dest = "out.ktx2";
    {
        const file = try tmp.dir.createFile(io, ktx_dest, .{});
        defer file.close(io);
        try file.writePositionalAll(io, "KEEP", 0);
    }
    const ktx_existing = try tmp.dir.openFile(io, ktx_dest, .{});
    const ktx_identity = try openFileIdentity(io, ktx_existing);
    ktx_existing.close(io);
    var ktx_staged = std.Io.Writer.Allocating.init(testing.allocator);
    defer ktx_staged.deinit();
    try ktx2.write(&ktx_staged.writer, .bc7, size, size, false, &levels);
    const ktx_bytes = ktx_staged.written();
    ktx_bytes[ktx_bytes.len - 1] ^= 0xFF;
    try testing.expectError(error.LengthMismatch, publishRegularFile(io, tmp.dir, ktx_dest, ktx_bytes, ktx_identity, .default_file, .ktx2, .bc7, false, &levels));
    try expectFileContents(tmp.dir, ktx_dest, "KEEP");
    ktx_bytes[ktx_bytes.len - 1] ^= 0xFF;
    try publishRegularFile(io, tmp.dir, ktx_dest, ktx_staged.written(), ktx_identity, .default_file, .ktx2, .bc7, false, &levels);
    try expectFileContents(tmp.dir, ktx_dest, ktx_bytes);
}

test "a container publish preserves a write-only destination mode" {
    const Permissions = std.Io.File.Permissions;
    if (comptime !@hasDecl(Permissions, "toMode")) return error.SkipZigTest;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const dest = "out.dds";
    const mode: std.posix.mode_t = 0o200;
    const permissions: Permissions = .fromMode(mode);
    const identity = blk: {
        const file = try tmp.dir.createFile(io, dest, .{ .permissions = permissions });
        defer file.close(io);
        try file.writePositionalAll(io, "KEEP", 0);
        break :blk try openFileIdentity(io, file);
    };

    const block: [16]u8 = @splat(0xAB);
    const levels = [_]dds.Level{.{ .width = 4, .height = 4, .blocks = &block }};
    var bytes = std.Io.Writer.Allocating.init(testing.allocator);
    defer bytes.deinit();
    try dds.write(&bytes.writer, .bc7, 4, 4, false, &levels);
    try publishRegularFile(io, tmp.dir, dest, bytes.written(), identity, permissions, .dds, .bc7, false, &levels);

    const published = try tmp.dir.openFile(io, dest, .{ .mode = .write_only });
    defer published.close(io);
    try testing.expectEqual(mode, (try published.stat(io)).permissions.toMode() & 0o777);
    try published.setPermissions(io, .fromMode(0o600));
    try expectFileContents(tmp.dir, dest, bytes.written());
}

test "a container publish rejects a symlink substituted for the destination" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const dest = "out.dds";
    const original = "original.dds";
    const identity = blk: {
        const file = try tmp.dir.createFile(io, dest, .{ .read = true });
        defer file.close(io);
        try file.writePositionalAll(io, "KEEP", 0);
        break :blk try openFileIdentity(io, file);
    };
    try tmp.dir.rename(dest, tmp.dir, original, io);
    try tmp.dir.symLink(io, original, dest, .{});

    const block: [16]u8 = @splat(0xAB);
    const levels = [_]dds.Level{.{ .width = 4, .height = 4, .blocks = &block }};
    var staged = std.Io.Writer.Allocating.init(testing.allocator);
    defer staged.deinit();
    try dds.write(&staged.writer, .bc7, 4, 4, false, &levels);
    try testing.expectError(error.OutputChanged, publishRegularFile(io, tmp.dir, dest, staged.written(), identity, .default_file, .dds, .bc7, false, &levels));
    try testing.expectEqual(.sym_link, (try tmp.dir.statFile(io, dest, .{ .follow_symlinks = false })).kind);
    try expectFileContents(tmp.dir, original, "KEEP");
    try expectFileContents(tmp.dir, dest, "KEEP");
}

test "a container publish preserves a file created after the destination check" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const dest = "out.dds";
    const block: [16]u8 = @splat(0xAB);
    const levels = [_]dds.Level{.{ .width = 4, .height = 4, .blocks = &block }};
    var staged = std.Io.Writer.Allocating.init(testing.allocator);
    defer staged.deinit();
    try dds.write(&staged.writer, .bc7, 4, 4, false, &levels);

    const Open = struct {
        fn run(userdata: ?*anyopaque, dir: std.Io.Dir, path: []const u8, options: std.Io.Dir.OpenFileOptions) std.Io.File.OpenError!std.Io.File {
            const file = io.vtable.dirOpenFile(userdata, dir, path, options) catch |err| {
                if (err == error.FileNotFound and options.path_only and std.mem.eql(u8, path, dest)) {
                    // Simulate a competing creator immediately after the lookup.
                    dir.writeFile(io, .{ .sub_path = path, .data = "KEEP" }) catch unreachable;
                }
                return err;
            };
            return file;
        }
    };
    var vtable = io.vtable.*;
    vtable.dirOpenFile = Open.run;
    const racing_io: std.Io = .{ .userdata = io.userdata, .vtable = &vtable };
    const identity = FileIdentity{ .device = 0, .inode = 1 };

    try testing.expectError(error.OutputChanged, publishRegularFile(racing_io, tmp.dir, dest, staged.written(), identity, .default_file, .dds, .bc7, false, &levels));
    try expectFileContents(tmp.dir, dest, "KEEP");

    try tmp.dir.deleteFile(io, dest);
    try publishRegularFile(io, tmp.dir, dest, staged.written(), identity, .default_file, .dds, .bc7, false, &levels);
    try expectFileContents(tmp.dir, dest, staged.written());
}

test "a container publish preserves a file created after the absence check" {
    const InjectCreate = struct {
        fn create(dir: std.Io.Dir, path: []const u8) error{Unexpected}!void {
            dir.writeFile(testing.io, .{ .sub_path = path, .data = "concurrent output", .flags = .{ .exclusive = true } }) catch return error.Unexpected;
        }

        fn rename(_: ?*anyopaque, from: std.Io.Dir, src: []const u8, to: std.Io.Dir, dest: []const u8) std.Io.Dir.RenameError!void {
            try create(to, dest);
            return from.rename(src, to, dest, testing.io);
        }

        fn renamePreserve(_: ?*anyopaque, from: std.Io.Dir, src: []const u8, to: std.Io.Dir, dest: []const u8) std.Io.Dir.RenamePreserveError!void {
            try create(to, dest);
            return from.renamePreserve(src, to, dest, testing.io);
        }
    };

    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dest = "out.dds";
    const identity = blk: {
        const original = try tmp.dir.createFile(io, dest, .{ .read = true });
        defer original.close(io);
        break :blk try openFileIdentity(io, original);
    };
    try tmp.dir.deleteFile(io, dest);

    const block: [16]u8 = @splat(0xAB);
    const levels = [_]dds.Level{.{ .width = 4, .height = 4, .blocks = &block }};
    var staged = std.Io.Writer.Allocating.init(testing.allocator);
    defer staged.deinit();
    try dds.write(&staged.writer, .bc7, 4, 4, false, &levels);

    try publishRegularFile(io, tmp.dir, dest, staged.written(), identity, .default_file, .dds, .bc7, false, &levels);
    try expectFileContents(tmp.dir, dest, staged.written());
    try tmp.dir.deleteFile(io, dest);

    var vtable = io.vtable.*;
    vtable.dirRename = InjectCreate.rename;
    vtable.dirRenamePreserve = InjectCreate.renamePreserve;
    const race_io: std.Io = .{ .userdata = io.userdata, .vtable = &vtable };
    try testing.expectError(error.OutputChanged, publishRegularFile(race_io, tmp.dir, dest, staged.written(), identity, .default_file, .dds, .bc7, false, &levels));
    try expectFileContents(tmp.dir, dest, "concurrent output");
}
