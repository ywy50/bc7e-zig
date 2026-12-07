//! Check the docs tree's structure.
//!
//!   zig build docs-check
//!   zig-out/bin/docs-check [ROOT]
//!   zig-out/bin/docs-check --help
//!
//! ROOT defaults to `docs`. One path only: a second argument is a usage error,
//! not another tree that is silently skipped. `--help` and `-h` print the
//! usage on stdout and exit 0. The rules are the ones in docs/AGENTS.md: every
//! page carries a `kind`, a folder with a `TEMPLATE.md` fixes the kind of its
//! pages, a `README.md` or `INDEX.md` is an index, every page is registered in
//! the catalog or its folder's index once, every relative link resolves, a code
//! span naming a src/ or tools/ file exists, a `module.symbol` span names a
//! symbol the module declares, and no page points at a path that exists on one
//! machine only.

const std = @import("std");

const kinds = [_][]const u8{
    "index",    "taxonomy",  "architecture", "contract", "cookbook", "decision",
    "handoff",  "migration", "primer",       "roadmap",  "report",   "glossary",
    "template", "review",    "guard",        "tuning",
};

const banned = [_][]const u8{ "/tmp/", ".scratch/", ".worktrees/", "~/.local/state" };

/// A code span that names a repository file is a claim that the file exists.
/// Only these prefixes are checked, so shell snippets and container names are
/// left alone.
const source_prefixes = [_][]const u8{ "src/", "tools/" };
const source_suffixes = [_][]const u8{ ".zig", ".bin", ".sh", ".py", ".cpp", ".h", ".png", ".rgba", ".ispc" };

const Page = struct {
    /// Path relative to the docs root, e.g. "contracts/library.md".
    path: []const u8,
    text: []const u8,
    kind: []const u8 = "",
    declares: []const u8 = "",
};

fn kindAllowed(name: []const u8) bool {
    for (kinds) |k| {
        if (std.mem.eql(u8, k, name)) return true;
    }
    return false;
}

fn basename(path: []const u8) []const u8 {
    return std.fs.path.basename(path);
}

fn dirname(path: []const u8) []const u8 {
    return std.fs.path.dirname(path) orelse "";
}

/// Page identity uses '/'. The directory walker joins with the native
/// separator, so on Windows a page path is `contracts\cli.md` while every
/// catalog row and markdown link spells `contracts/cli.md`. Leaving the
/// backslash in makes the catalog miss every page.
/// A leading U+FEFF is an editor's encoding mark. Left in place, the first
/// line is `\xef\xbb\xbf---` and the page is reported as having no metadata.
fn withoutUtf8Bom(text: []const u8) []const u8 {
    if (std.mem.startsWith(u8, text, "\xef\xbb\xbf")) return text[3..];
    return text;
}

fn pagePath(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    const copy = try allocator.dupe(u8, path);
    if (std.fs.path.sep != '/') std.mem.replaceScalar(u8, copy, std.fs.path.sep, '/');
    return copy;
}

/// Normalize a relative path: drop `.` and empty segments, apply `..`.
fn normalize(allocator: std.mem.Allocator, path: []const u8) ![]const u8 {
    var parts = std.array_list.Managed([]const u8).init(allocator);
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) {
            if (parts.items.len > 0 and !std.mem.eql(u8, parts.items[parts.items.len - 1], "..")) {
                _ = parts.pop();
                continue;
            }
        }
        try parts.append(part);
    }
    return std.mem.join(allocator, "/", parts.items);
}

/// Parse the front-matter block: a leading `---`, `key: value` lines, `---`.
fn parseHeader(page: *Page, problems: *std.array_list.Managed([]const u8), allocator: std.mem.Allocator) !void {
    var lines = std.mem.splitScalar(u8, page.text, '\n');
    const first = lines.next() orelse "";
    if (!std.mem.eql(u8, std.mem.trimEnd(u8, first, "\r"), "---")) {
        try problems.append(try std.fmt.allocPrint(allocator, "{s}: no metadata block", .{page.path}));
        return;
    }
    var closed = false;
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.eql(u8, line, "---")) {
            closed = true;
            break;
        }
        if (std.mem.startsWith(u8, line, "kind:")) {
            page.kind = std.mem.trim(u8, line["kind:".len..], " ");
        } else if (std.mem.startsWith(u8, line, "declares:")) {
            page.declares = std.mem.trim(u8, line["declares:".len..], " ");
        }
    }
    if (!closed) {
        try problems.append(try std.fmt.allocPrint(allocator, "{s}: metadata block is not closed", .{page.path}));
    }
    if (page.kind.len == 0) {
        try problems.append(try std.fmt.allocPrint(allocator, "{s}: metadata block has no kind", .{page.path}));
    }
}

/// Find the target of every markdown link in `text`.
fn eachLink(text: []const u8, context: anytype, callback: anytype) !void {
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, text, pos, "](")) |start| {
        // A `)` on a later line does not close this `](`. Taking it would
        // swallow the next link into this target, and a `://` in the gap
        // would then skip that link with no problem reported.
        const line_end = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
        const end = std.mem.indexOfScalarPos(u8, text, start + 2, ')') orelse {
            pos = start + 2;
            continue;
        };
        if (end > line_end) {
            pos = start + 2;
            continue;
        }
        var target = text[start + 2 .. end];
        pos = end + 1;
        if (std.mem.indexOfScalar(u8, target, '#')) |hash| target = target[0..hash];
        target = std.mem.trim(u8, target, " ");
        if (target.len == 0) continue;
        if (std.mem.indexOf(u8, target, "://") != null) continue;
        if (std.mem.startsWith(u8, target, "mailto:")) continue;
        try callback(context, target);
    }
}

const Context = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    problems: *std.array_list.Managed([]const u8),
    from: []const u8,
};

fn checkLink(ctx: *Context, target: []const u8) !void {
    const base = dirname(ctx.from);
    const joined = if (base.len == 0)
        try ctx.allocator.dupe(u8, target)
    else
        try std.fmt.allocPrint(ctx.allocator, "{s}/{s}", .{ base, target });
    const resolved = try normalize(ctx.allocator, joined);
    const full = try std.fmt.allocPrint(ctx.allocator, "{s}/{s}", .{ ctx.root, resolved });
    // A missing target is a broken link. Any other failure means the check
    // never saw the file, and reporting it as missing would send the edit at
    // the link.
    std.Io.Dir.cwd().access(ctx.io, full, .{}) catch |err| switch (err) {
        error.FileNotFound => try ctx.problems.append(try std.fmt.allocPrint(ctx.allocator, "{s}: link does not resolve: {s}", .{ ctx.from, target })),
        else => try ctx.problems.append(try std.fmt.allocPrint(ctx.allocator, "{s}: cannot check link {s}: {s}", .{ ctx.from, target, @errorName(err) })),
    };
}

fn sourcePath(token: []const u8) ?[]const u8 {
    var path = token;
    // A `path:line` citation checks the path before the line number.
    if (std.mem.lastIndexOfScalar(u8, path, ':')) |colon| {
        if (colon + 1 < path.len and std.mem.indexOfNone(u8, path[colon + 1 ..], "0123456789") == null) {
            path = path[0..colon];
        }
    }
    var prefixed = false;
    for (source_prefixes) |prefix| {
        if (std.mem.startsWith(u8, path, prefix)) {
            prefixed = true;
            break;
        }
    }
    if (!prefixed) return null;
    // A glob or brace expansion is a pattern, not a file.
    if (std.mem.indexOfAny(u8, path, "*?{}") != null) return null;
    for (source_suffixes) |suffix| {
        if (std.mem.endsWith(u8, path, suffix)) return path;
    }
    return null;
}

/// A code span naming `src/...` or `tools/...` claims that the file exists.
/// Check the claim, since a renamed file leaves the prose linking nothing.
fn checkSourceSpans(
    allocator: std.mem.Allocator,
    page: Page,
    repo_root: []const u8,
    io: std.Io,
    problems: *std.array_list.Managed([]const u8),
) !void {
    var in_fence = false;
    var lines = std.mem.splitScalar(u8, page.text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, std.mem.trim(u8, line, " "), "```")) {
            in_fence = !in_fence;
            continue;
        }
        if (in_fence) continue;
        var pos: usize = 0;
        while (std.mem.indexOfScalarPos(u8, line, pos, '`')) |open| {
            const close = std.mem.indexOfScalarPos(u8, line, open + 1, '`') orelse break;
            var tokens = std.mem.tokenizeAny(u8, line[open + 1 .. close], " \t");
            while (tokens.next()) |raw| {
                const token = std.mem.trim(u8, raw, "()[]{}.,;:\"'");
                const path = sourcePath(token) orelse continue;
                const full = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ repo_root, path });
                // Same split as a link: absence is the claim the span made, and
                // a read of the directory that fails for another reason is not
                // evidence the file was renamed.
                std.Io.Dir.cwd().access(io, full, .{}) catch |err| switch (err) {
                    error.FileNotFound => try problems.append(try std.fmt.allocPrint(allocator, "{s}: source path does not exist: {s}", .{ page.path, path })),
                    else => try problems.append(try std.fmt.allocPrint(allocator, "{s}: cannot check source path {s}: {s}", .{ page.path, path, @errorName(err) })),
                };
            }
            pos = close + 1;
        }
    }
}

/// The modules a `module.symbol` code span may name, with the file that
/// declares them. A span like `image.blockTexels` claims the symbol exists, and
/// a renamed function leaves the prose pointing at nothing.
const modules = [_]struct { name: []const u8, file: []const u8 }{
    .{ .name = "image", .file = "src/image.zig" },
    .{ .name = "png", .file = "src/png.zig" },
    .{ .name = "dds", .file = "src/dds.zig" },
    .{ .name = "ktx2", .file = "src/ktx2.zig" },
    .{ .name = "ert", .file = "src/ert.zig" },
    .{ .name = "rgbcx", .file = "src/rgbcx.zig" },
    .{ .name = "decode", .file = "src/decode.zig" },
    .{ .name = "decode_fast", .file = "src/decode_fast.zig" },
    .{ .name = "report", .file = "src/report.zig" },
    .{ .name = "tool", .file = "src/tool.zig" },
    .{ .name = "bc7e", .file = "src/bc7e.zig" },
    .{ .name = "bc7enc", .file = "src/bc7enc.zig" },
    .{ .name = "root", .file = "src/root.zig" },
};

/// What a read of a module source produced. An absent file is not a problem:
/// the span does not claim the file exists. A file that cannot be read is,
/// and it is remembered so later spans do not report a missing symbol for a
/// source the checker never saw.
const ModuleSource = union(enum) {
    missing,
    unreadable,
    text: []const u8,
};

/// A code span of the form `module.symbol` claims that
/// `src/<module>.zig` declares `symbol`. Only single-dot spans are checked, and
/// only for the modules above, so a file name, a value or a dotted path is not
/// mistaken for one; a module file that is absent is skipped, because the span
/// does not claim the file exists. A read error other than absence is recorded.
fn checkSymbolSpans(
    allocator: std.mem.Allocator,
    page: Page,
    repo_root: []const u8,
    io: std.Io,
    cache: *std.StringHashMap(ModuleSource),
    problems: *std.array_list.Managed([]const u8),
) !void {
    var in_fence = false;
    var lines = std.mem.splitScalar(u8, page.text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, std.mem.trim(u8, line, " "), "```")) {
            in_fence = !in_fence;
            continue;
        }
        if (in_fence) continue;
        var pos: usize = 0;
        while (std.mem.indexOfScalarPos(u8, line, pos, '`')) |open| {
            const close = std.mem.indexOfScalarPos(u8, line, open + 1, '`') orelse break;
            const span = std.mem.trim(u8, line[open + 1 .. close], " \t");
            pos = close + 1;
            const dot = std.mem.indexOfScalar(u8, span, '.') orelse continue;
            if (std.mem.indexOfScalarPos(u8, span, dot + 1, '.') != null) continue;
            const module = span[0..dot];
            // `module.symbol(...)` still names the symbol; a file name
            // (`ert.cpp`, `decode.zig`) and a path are not symbols.
            const after_dot = span[dot + 1 ..];
            const symbol = if (std.mem.indexOfScalar(u8, after_dot, '(')) |paren| after_dot[0..paren] else after_dot;
            if (symbol.len == 0 or std.mem.indexOfAny(u8, symbol, "/\\*? -") != null) continue;
            var is_file = false;
            for ([_][]const u8{ ".zig", ".cpp", ".h", ".md", ".ispc", ".sh", ".bin", ".png", ".rgba", ".dds", ".ktx2", ".csv", ".txt", ".json", ".yml" }) |suffix| {
                if (std.mem.endsWith(u8, span, suffix)) {
                    is_file = true;
                    break;
                }
            }
            if (is_file) continue;

            var source: ?[]const u8 = null;
            for (modules) |known| {
                if (!std.mem.eql(u8, module, known.name)) continue;
                if (cache.get(known.file)) |cached| {
                    source = switch (cached) {
                        .missing, .unreadable => null,
                        .text => |text| text,
                    };
                } else {
                    const full = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ repo_root, known.file });
                    // A missing module file is not a claim the span made, so it
                    // is skipped. Any other read failure is: the span's symbol
                    // was not checked, and a clean exit would say that it was.
                    if (std.Io.Dir.cwd().readFileAlloc(io, full, allocator, .limited(4 << 20))) |text| {
                        try cache.put(known.file, .{ .text = text });
                        source = text;
                    } else |err| switch (err) {
                        error.FileNotFound => try cache.put(known.file, .missing),
                        else => {
                            try problems.append(try std.fmt.allocPrint(allocator, "{s}: cannot read {s}: {s}", .{ page.path, known.file, @errorName(err) }));
                            try cache.put(known.file, .unreadable);
                        },
                    }
                }
                break;
            }
            const text = source orelse continue;

            var found = false;
            for ([_][]const u8{ "fn ", "const ", "var " }) |kind| {
                const needle = try std.fmt.allocPrint(allocator, "{s}{s}", .{ kind, symbol });
                if (std.mem.indexOf(u8, text, needle) != null) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s}: no such symbol: {s}.{s}", .{ page.path, module, symbol }));
            }
        }
    }
}

fn repoRoot(root: []const u8) []const u8 {
    const parent = dirname(root);
    return if (parent.len == 0) "." else parent;
}

pub fn main(init: std.process.Init) void {
    // Anything still returned is an allocation or I/O failure. Zig would print
    // its own error line and a trace; the exit stays 1 and names the error.
    run(init) catch |err| {
        var buffer: [128]u8 = undefined;
        const line = std.fmt.bufPrint(&buffer, "docs-check: {s}\n", .{@errorName(err)}) catch "docs-check: failed\n";
        stderr(init.io, line) catch {};
        std.process.exit(1);
    };
}

fn run(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const io = init.io;
    const args = init.minimal.args.toSlice(allocator) catch |err| {
        const message = std.fmt.allocPrint(allocator, "docs-check: {s}\n", .{@errorName(err)}) catch "docs-check: failed\n";
        stderr(io, message) catch {};
        std.process.exit(1);
    };
    // `--help` is not a docs root. Checked before the path is opened, and
    // before the extra-argument refusal, so `docs-check docs --help` still
    // prints the usage.
    if (wantsHelp(args)) help(io);
    if (args.len > 2) badUsage(io);
    const root: []const u8 = if (args.len >= 2) args[1] else "docs";

    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch |err| {
        // A failed write must not turn exit 2 into Zig's exit 1.
        const message = std.fmt.allocPrint(allocator, "docs-check: cannot open {s}: {s}\n", .{ root, @errorName(err) }) catch "docs-check: cannot open the docs root\n";
        stderr(io, message) catch {};
        std.process.exit(2);
    };
    defer dir.close(io);

    var pages = std.array_list.Managed(Page).init(allocator);
    var walker = dir.walk(allocator) catch |err| {
        const message = std.fmt.allocPrint(allocator, "docs-check: cannot walk {s}: {s}\n", .{ root, @errorName(err) }) catch "docs-check: cannot walk the docs root\n";
        stderr(io, message) catch {};
        std.process.exit(1);
    };
    defer walker.deinit();
    while (walker.next(io) catch |err| {
        const message = std.fmt.allocPrint(allocator, "docs-check: cannot walk {s}: {s}\n", .{ root, @errorName(err) }) catch "docs-check: cannot walk the docs root\n";
        stderr(io, message) catch {};
        std.process.exit(1);
    }) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.path, ".md")) continue;
        const page_path = pagePath(allocator, entry.path) catch |err| {
            const message = std.fmt.allocPrint(allocator, "docs-check: {s}\n", .{@errorName(err)}) catch "docs-check: failed\n";
            stderr(io, message) catch {};
            std.process.exit(1);
        };
        const full = std.fmt.allocPrint(allocator, "{s}/{s}", .{ root, page_path }) catch |err| {
            const message = std.fmt.allocPrint(allocator, "docs-check: {s}\n", .{@errorName(err)}) catch "docs-check: failed\n";
            stderr(io, message) catch {};
            std.process.exit(1);
        };
        const raw = std.Io.Dir.cwd().readFileAlloc(io, full, allocator, .limited(1 << 20)) catch |err| {
            const message = std.fmt.allocPrint(allocator, "docs-check: cannot read {s}: {s}\n", .{ full, @errorName(err) }) catch "docs-check: cannot read a page\n";
            stderr(io, message) catch {};
            std.process.exit(1);
        };
        pages.append(.{ .path = page_path, .text = withoutUtf8Bom(raw) }) catch |err| {
            const message = std.fmt.allocPrint(allocator, "docs-check: {s}\n", .{@errorName(err)}) catch "docs-check: failed\n";
            stderr(io, message) catch {};
            std.process.exit(1);
        };
    }

    var problems = std.array_list.Managed([]const u8).init(allocator);
    // Module sources are read once and reused across pages.
    var module_cache = std.StringHashMap(ModuleSource).init(allocator);

    // The kind each folder declares, from its TEMPLATE.md.
    var declared = std.StringHashMap([]const u8).init(allocator);
    for (pages.items) |*page| {
        const base = basename(page.path);
        if (std.mem.eql(u8, base, "AGENTS.md") or std.mem.eql(u8, base, "CLAUDE.md")) continue;
        try parseHeader(page, &problems, allocator);
        if (page.kind.len != 0 and !kindAllowed(page.kind)) {
            try problems.append(try std.fmt.allocPrint(allocator, "{s}: unknown kind '{s}'", .{ page.path, page.kind }));
        }
        if (std.mem.endsWith(u8, page.path, "TEMPLATE.md")) {
            if (!std.mem.eql(u8, page.kind, "template")) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s}: a template must say kind: template", .{page.path}));
            } else if (page.declares.len == 0) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s}: a template must declare the kind it fixes", .{page.path}));
            } else if (!kindAllowed(page.declares)) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s}: declares an unknown kind '{s}'", .{ page.path, page.declares }));
            } else {
                try declared.put(dirname(page.path), page.declares);
            }
        }
    }

    for (pages.items) |page| {
        const name = basename(page.path);
        if (std.mem.eql(u8, name, "AGENTS.md") or std.mem.eql(u8, name, "CLAUDE.md")) continue;
        if (std.mem.eql(u8, name, "README.md") or std.mem.eql(u8, name, "INDEX.md")) {
            if (!std.mem.eql(u8, page.kind, "index")) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s}: an index must say kind: index", .{page.path}));
            }
        } else if (std.mem.eql(u8, name, "TEMPLATE.md")) {
            // The template is where the folder's kind is declared.
        } else if (declared.get(dirname(page.path))) |want| {
            if (!std.mem.eql(u8, page.kind, want)) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s}: kind '{s}', but the folder's template declares '{s}'", .{ page.path, page.kind, want }));
            }
        }

        // No pointers at paths that exist on one machine only. Commands may
        // write under such a path, so code spans and fenced blocks are skipped.
        const prose = try stripCode(allocator, page.text);
        for (banned) |needle| {
            if (std.mem.indexOf(u8, prose, needle) != null) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s}: mentions the local-only path '{s}'", .{ page.path, needle }));
            }
        }

        var ctx = Context{ .allocator = allocator, .io = io, .root = root, .problems = &problems, .from = page.path };
        try eachLink(page.text, &ctx, checkLink);
        try checkSourceSpans(allocator, page, repoRoot(root), io, &problems);
        try checkSymbolSpans(allocator, page, repoRoot(root), io, &module_cache, &problems);
    }

    // Every page is registered: linked from the docs catalog or its folder index.
    for (pages.items) |page| {
        const name = basename(page.path);
        if (std.mem.eql(u8, name, "TEMPLATE.md") or std.mem.eql(u8, name, "INDEX.md")) continue;
        const index_path = "INDEX.md";
        const folder = dirname(page.path);
        const is_folder_index = std.mem.eql(u8, name, "README.md");
        const folder_index = if (folder.len == 0 or is_folder_index) "" else try std.fmt.allocPrint(allocator, "{s}/README.md", .{folder});
        var found = false;
        const candidates = [_][]const u8{ index_path, folder_index };
        for (candidates) |candidate| {
            if (candidate.len == 0) continue;
            if (std.mem.eql(u8, candidate, page.path)) continue;
            var source: ?[]const u8 = null;
            for (pages.items) |other| {
                if (std.mem.eql(u8, other.path, candidate)) source = other.text;
            }
            if (source) |text| {
                const Searcher = struct {
                    from: []const u8,
                    target: []const u8,
                    allocator: std.mem.Allocator,
                    hit: bool = false,

                    fn visit(self: *@This(), link: []const u8) !void {
                        const base = dirname(self.from);
                        const joined = if (base.len == 0)
                            try self.allocator.dupe(u8, link)
                        else
                            try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ base, link });
                        const resolved = try normalize(self.allocator, joined);
                        if (std.mem.eql(u8, resolved, self.target)) self.hit = true;
                    }
                };
                var searcher = Searcher{ .from = candidate, .target = page.path, .allocator = allocator };
                try eachLink(text, &searcher, Searcher.visit);
                if (searcher.hit) found = true;
            }
        }
        if (!found) {
            try problems.append(try std.fmt.allocPrint(allocator, "{s}: not registered in INDEX.md or its folder's index", .{page.path}));
        }
    }

    // The catalog's pages table is the other direction: every page has a row
    // there, and the row's kind column agrees with the page's block.
    var catalog = std.StringHashMap([]const u8).init(allocator);
    for (pages.items) |entry| {
        if (!std.mem.eql(u8, entry.path, "INDEX.md")) continue;
        var lines = std.mem.splitScalar(u8, entry.text, '\n');
        while (lines.next()) |line| {
            const row = catalogRow(line) orelse continue;
            if (std.mem.startsWith(u8, row.path, "../")) continue;
            if (catalog.contains(row.path)) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s}: listed twice in the catalog's pages table", .{row.path}));
                continue;
            }
            try catalog.put(row.path, row.kind);
        }
    }
    // Every index's own table is the third direction: a page listed twice says
    // the reader cannot trust the list to say what the folder holds, and the
    // two rows usually disagree, so neither is authoritative.
    for (pages.items) |entry| {
        const name = basename(entry.path);
        if (!std.mem.eql(u8, name, "README.md") and !std.mem.eql(u8, name, "INDEX.md")) continue;
        var seen = std.StringHashMap(void).init(allocator);
        var lines = std.mem.splitScalar(u8, entry.text, '\n');
        while (lines.next()) |line| {
            const path = indexRowPath(line) orelse continue;
            if (seen.contains(path)) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s}: lists {s} twice", .{ entry.path, path }));
                continue;
            }
            try seen.put(path, {});
        }
    }
    for (pages.items) |entry| {
        const name = basename(entry.path);
        if (std.mem.eql(u8, name, "TEMPLATE.md") or std.mem.eql(u8, name, "INDEX.md") or
            std.mem.eql(u8, name, "AGENTS.md") or std.mem.eql(u8, name, "CLAUDE.md")) continue;
        const listed = catalog.get(entry.path) orelse {
            try problems.append(try std.fmt.allocPrint(allocator, "{s}: no row in the catalog's pages table", .{entry.path}));
            continue;
        };
        if (!std.mem.eql(u8, listed, entry.kind)) {
            try problems.append(try std.fmt.allocPrint(allocator, "{s}: the catalog says '{s}', the page says '{s}'", .{ entry.path, listed, entry.kind }));
        }
    }

    for (problems.items) |problem| {
        // A closed stdout must not replace exit 1 with Zig's own error return.
        const message = std.fmt.allocPrint(allocator, "{s}\n", .{problem}) catch "docs-check: problem\n";
        stdout(io, message) catch {};
    }
    const line = std.fmt.allocPrint(allocator, "docs-check: {d} problem(s) in {d} page(s)\n", .{ problems.items.len, pages.items.len }) catch "docs-check: failed\n";
    if (problems.items.len == 0) {
        stdout(io, line) catch {
            stderr(io, "docs-check: WriteFailed\n") catch {};
            std.process.exit(1);
        };
    } else {
        stderr(io, line) catch {};
        std.process.exit(1);
    }
}

fn stdout(io: std.Io, text: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var file: std.Io.File.Writer = .initStreaming(.stdout(), io, &buffer);
    try file.interface.writeAll(text);
    try file.interface.flush();
}

/// The page's text with fenced blocks and inline code removed.
fn stripCode(allocator: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out = std.array_list.Managed(u8).init(allocator);
    var in_fence = false;
    var in_tick = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, std.mem.trim(u8, line, " "), "```")) {
            in_fence = !in_fence;
            try out.append('\n');
            continue;
        }
        if (in_fence) {
            try out.append('\n');
            continue;
        }
        for (line) |c| {
            if (c == '`') {
                in_tick = !in_tick;
                continue;
            }
            if (!in_tick) try out.append(c);
        }
        try out.append('\n');
    }
    return out.items;
}

/// A row of the catalog's pages table: `| [`path`](path) | `kind` | owns |`.
const CatalogRow = struct { path: []const u8, kind: []const u8 };

fn catalogRow(line: []const u8) ?CatalogRow {
    const trimmed = std.mem.trimEnd(u8, line, "\r");
    if (!std.mem.startsWith(u8, trimmed, "| [`")) return null;
    const path_start = "| [`".len;
    const path_end = std.mem.indexOfPos(u8, trimmed, path_start, "`](") orelse return null;
    const separator = ") | `";
    const sep_start = std.mem.indexOfPos(u8, trimmed, path_end, separator) orelse return null;
    const kind_start = sep_start + separator.len;
    const kind_end = std.mem.indexOfPos(u8, trimmed, kind_start, "`") orelse return null;
    const kind = trimmed[kind_start..kind_end];
    if (!kindAllowed(kind)) return null;
    return .{ .path = trimmed[path_start..path_end], .kind = kind };
}

/// The page a markdown table row links to, in either index style: the catalog's
/// `| [`path`](path) | kind |` or a folder index's `| [`name`](name) | holds |`.
fn indexRowPath(line: []const u8) ?[]const u8 {
    const trimmed = std.mem.trimEnd(u8, line, "\r");
    if (!std.mem.startsWith(u8, trimmed, "| [`")) return null;
    const path_start = "| [`".len;
    const path_end = std.mem.indexOfPos(u8, trimmed, path_start, "`](") orelse return null;
    return trimmed[path_start..path_end];
}

test "a UTF-8 BOM is not part of the metadata block" {
    const marked = "\xef\xbb\xbf---\nkind: contract\n---\n";
    try std.testing.expect(std.mem.startsWith(u8, withoutUtf8Bom(marked), "---\n"));
    try std.testing.expectEqualStrings("---\n", withoutUtf8Bom("---\n"));
}

fn stderr(io: std.Io, text: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var file: std.Io.File.Writer = .initStreaming(.stderr(), io, &buffer);
    try file.interface.writeAll(text);
    try file.interface.flush();
}

const usage_text =
    \\usage: docs-check [ROOT]
    \\  ROOT is the docs tree to check (default: docs).
    \\  --help  print this text and stop
    \\
;

fn wantsHelp(args: []const []const u8) bool {
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) return true;
    }
    return false;
}

/// A request for help is not a missing tree. A closed stdout is exit 1 in the
/// tool's own words, not Zig's error line.
fn help(io: std.Io) noreturn {
    stdout(io, usage_text) catch {
        stderr(io, "docs-check: WriteFailed\n") catch {};
        std.process.exit(1);
    };
    std.process.exit(0);
}

fn badUsage(io: std.Io) noreturn {
    stderr(io, usage_text) catch {};
    std.process.exit(2);
}
