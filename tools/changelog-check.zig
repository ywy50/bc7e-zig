//! Check CHANGELOG.md against build.zig.zon and the versioning rules.
//!
//!   zig build changelog-check
//!   zig-out/bin/changelog-check [--help]
//!
//! The rules are the ones in docs/contracts/cli.md, applied to the file a
//! release takes its notes from:
//!
//! 1. The first `## [...]` section is `## [Unreleased]`.
//! 2. Every other section is `## [X.Y.Z] - YYYY-MM-DD`, with three numeric
//!    parts and a date the calendar has.
//! 3. Sections descend: a newer version never follows an older one, and no
//!    version appears twice.
//! 4. Once a released section exists, `build.zig.zon`'s `.version` is the
//!    newest of them. Before the first release there is nothing to compare
//!    against, so only the shape is checked.
//! 5. While the version is 0, a section whose `### Added` or `### Removed`
//!    list is not empty has PATCH zero, because a new feature and a breaking
//!    change both raise MINOR.
//! 6. Once a released section exists, `[Unreleased]:` and a `[X.Y.Z]:` link
//!    definition exist for every section, so the notes render with links.
//!
//! Only the six Keep a Changelog subsections are accepted, so the file cannot
//! grow a heading a release note reader has no label for.

const std = @import("std");

const subsections = [_][]const u8{ "Added", "Changed", "Deprecated", "Removed", "Fixed", "Security" };

const Section = struct {
    name: []const u8,
    version: ?[3]u64 = null,
    date: ?[]const u8 = null,
    unreleased: bool = false,
    has_added: bool = false,
    has_removed: bool = false,
};

fn isDigits(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |c| {
        if (c < '0' or c > '9') return false;
    }
    return true;
}

fn parseVersion(text: []const u8) ?[3]u64 {
    var components = std.mem.splitScalar(u8, text, '.');
    var parts: [3]u64 = undefined;
    for (&parts) |*number| {
        const part = components.next() orelse return null;
        if (!isDigits(part) or (part.len > 1 and part[0] == '0')) return null;
        number.* = std.fmt.parseInt(u64, part, 10) catch return null;
    }
    if (components.next() != null) return null;
    return parts;
}

fn parseDate(text: []const u8) bool {
    if (text.len != 10) return false;
    if (text[4] != '-' or text[7] != '-') return false;
    if (!isDigits(text[0..4]) or !isDigits(text[5..7]) or !isDigits(text[8..10])) return false;
    const year = std.fmt.parseInt(std.time.epoch.Year, text[0..4], 10) catch return false;
    const month = std.fmt.parseInt(u8, text[5..7], 10) catch return false;
    const day = std.fmt.parseInt(u8, text[8..10], 10) catch return false;
    if (month < 1 or month > 12) return false;
    return day >= 1 and day <= std.time.epoch.getDaysInMonth(year, @fromBackingInt(@intCast(month)));
}

fn orderNewer(a: [3]u64, b: [3]u64) bool {
    if (a[0] != b[0]) return a[0] > b[0];
    if (a[1] != b[1]) return a[1] > b[1];
    return a[2] > b[2];
}

fn sameVersion(a: [3]u64, b: [3]u64) bool {
    return a[0] == b[0] and a[1] == b[1] and a[2] == b[2];
}

fn formatVersion(allocator: std.mem.Allocator, v: [3]u64) ![]const u8 {
    return std.fmt.allocPrint(allocator, "{d}.{d}.{d}", .{ v[0], v[1], v[2] });
}

/// The `.version = "..."` value in build.zig.zon, which is its only home.
fn zonVersion(zon: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, zon, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (!std.mem.startsWith(u8, trimmed, ".version")) continue;
        const open = std.mem.indexOfScalar(u8, trimmed, '"') orelse continue;
        const close = std.mem.indexOfScalarPos(u8, trimmed, open + 1, '"') orelse continue;
        return trimmed[open + 1 .. close];
    }
    return null;
}

fn check(
    allocator: std.mem.Allocator,
    changelog: []const u8,
    zon: []const u8,
    problems: *std.array_list.Managed([]const u8),
) !void {
    var sections = std.array_list.Managed(Section).init(allocator);
    defer sections.deinit();
    var links = std.array_list.Managed([]const u8).init(allocator);
    defer links.deinit();
    var current: ?usize = null;

    var lines = std.mem.splitScalar(u8, changelog, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.startsWith(u8, line, "## [")) {
            const close = std.mem.indexOfScalar(u8, line, ']') orelse {
                try problems.append(try std.fmt.allocPrint(allocator, "a section heading has no closing bracket: {s}", .{line}));
                continue;
            };
            const name = line[4..close];
            var section = Section{ .name = name };
            const tail = std.mem.trim(u8, line[close + 1 ..], " ");
            if (std.mem.eql(u8, name, "Unreleased")) {
                section.unreleased = true;
                if (tail.len != 0) {
                    try problems.append(try std.fmt.allocPrint(allocator, "the Unreleased heading carries '{s}'", .{tail}));
                }
            } else {
                // `- YYYY-MM-DD` after the version.
                if (!std.mem.startsWith(u8, tail, "- ")) {
                    try problems.append(try std.fmt.allocPrint(allocator, "[{s}]: a version section needs ' - YYYY-MM-DD'", .{name}));
                } else {
                    const date = tail[2..];
                    if (!parseDate(date)) {
                        try problems.append(try std.fmt.allocPrint(allocator, "[{s}]: '{s}' is not a date", .{ name, date }));
                    } else {
                        section.date = date;
                    }
                }
                if (parseVersion(name)) |parsed| {
                    section.version = parsed;
                } else {
                    try problems.append(try std.fmt.allocPrint(allocator, "[{s}]: not a MAJOR.MINOR.PATCH version", .{name}));
                }
            }
            try sections.append(section);
            current = sections.items.len - 1;
            continue;
        }
        if (std.mem.startsWith(u8, line, "## ")) {
            // A heading outside the version list would drop out of the release
            // notes without anyone noticing.
            try problems.append(try std.fmt.allocPrint(allocator, "a '##' heading is not a version section: {s}", .{line}));
            current = null;
            continue;
        }
        if (std.mem.startsWith(u8, line, "### ")) {
            const name = std.mem.trim(u8, line[4..], " ");
            var known = false;
            for (subsections) |candidate| {
                if (std.mem.eql(u8, name, candidate)) known = true;
            }
            if (!known) {
                try problems.append(try std.fmt.allocPrint(allocator, "'### {s}' is not a Keep a Changelog subsection", .{name}));
            }
            if (current) |at| {
                if (std.mem.eql(u8, name, "Added")) sections.items[at].has_added = true;
                if (std.mem.eql(u8, name, "Removed")) sections.items[at].has_removed = true;
            }
            continue;
        }
        if (std.mem.startsWith(u8, line, "[") and std.mem.indexOf(u8, line, "]: ") != null) {
            const close = std.mem.indexOfScalar(u8, line, ']') orelse continue;
            try links.append(line[1..close]);
        }
    }

    if (sections.items.len == 0) {
        try problems.append(try allocator.dupe(u8, "no '## [...]' section at all"));
        return;
    }
    if (!sections.items[0].unreleased) {
        try problems.append(try allocator.dupe(u8, "the first section must be ## [Unreleased]"));
    }

    var released: usize = 0;
    var newest: ?[3]u64 = null;
    var previous: ?[3]u64 = null;
    for (sections.items, 0..) |section, index| {
        const version = section.version orelse continue;
        released += 1;
        if (newest == null) newest = version;
        if (index != 0 and sections.items[index - 1].unreleased and section.date == null) {
            // The date is already reported; nothing more to say.
        }
        // Descending, and no duplicate.
        for (sections.items[0..index]) |earlier| {
            const other = earlier.version orelse continue;
            if (sameVersion(other, version)) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s} appears twice", .{section.name}));
            }
        }
        if (previous) |prev| {
            if (!orderNewer(prev, version)) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s} is not older than the section above it", .{section.name}));
            }
        }
        previous = version;
        // While the version is 0, a feature or a removal raises MINOR.
        if (version[0] == 0 and version[2] != 0) {
            if (section.has_added) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s}: '### Added' in a patch release; a feature raises MINOR", .{section.name}));
            }
            if (section.has_removed) {
                try problems.append(try std.fmt.allocPrint(allocator, "{s}: '### Removed' in a patch release; a breaking change raises MINOR", .{section.name}));
            }
        }
    }

    const declared = zonVersion(zon) orelse {
        try problems.append(try allocator.dupe(u8, "build.zig.zon has no .version"));
        return;
    };
    const declared_version = parseVersion(declared) orelse {
        try problems.append(try std.fmt.allocPrint(allocator, "build.zig.zon: '{s}' is not a MAJOR.MINOR.PATCH version", .{declared}));
        return;
    };

    if (newest) |top| {
        if (!sameVersion(top, declared_version)) {
            const top_text = try formatVersion(allocator, top);
            try problems.append(try std.fmt.allocPrint(
                allocator,
                "build.zig.zon says {s} but the newest section is {s}; a release sets both together",
                .{ declared, top_text },
            ));
        }
        // Every section, and Unreleased, needs its link definition.
        var missing_unreleased = true;
        for (links.items) |link| {
            if (std.mem.eql(u8, link, "Unreleased")) missing_unreleased = false;
        }
        if (missing_unreleased) {
            try problems.append(try allocator.dupe(u8, "no '[Unreleased]: ...' link definition at the bottom"));
        }
        for (sections.items) |section| {
            if (section.version == null and !section.unreleased) continue;
            if (section.unreleased) continue;
            var found = false;
            for (links.items) |link| {
                if (std.mem.eql(u8, link, section.name)) found = true;
            }
            if (!found) {
                try problems.append(try std.fmt.allocPrint(allocator, "no '[{s}]: ...' link definition at the bottom", .{section.name}));
            }
        }
    }
}

pub fn main(init: std.process.Init) void {
    run(init) catch |err| {
        var buffer: [128]u8 = undefined;
        const line = std.fmt.bufPrint(&buffer, "changelog-check: {s}\n", .{@errorName(err)}) catch "changelog-check: failed\n";
        stderr(init.io, line) catch {};
        std.process.exit(1);
    };
}

fn run(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len > 2) return usage(io);
    if (args.len == 2) {
        if (!std.mem.eql(u8, args[1], "--help") and !std.mem.eql(u8, args[1], "-h")) return usage(io);
        try stdout(io, usage_text);
        return;
    }
    const changelog = try std.Io.Dir.cwd().readFileAlloc(io, "CHANGELOG.md", arena, .limited(1 << 20));
    const zon = try std.Io.Dir.cwd().readFileAlloc(io, "build.zig.zon", arena, .limited(1 << 16));

    var problems = std.array_list.Managed([]const u8).init(arena);
    try check(arena, changelog, zon, &problems);
    for (problems.items) |problem| {
        try stdout(io, try std.fmt.allocPrint(arena, "{s}\n", .{problem}));
    }
    try stdout(io, try std.fmt.allocPrint(arena, "changelog-check: {d} problem(s)\n", .{problems.items.len}));
    if (problems.items.len != 0) std.process.exit(1);
}

const usage_text =
    \\usage: changelog-check
    \\
    \\Checks CHANGELOG.md against build.zig.zon and the versioning rules in
    \\docs/contracts/cli.md. Run it from the repository root, or as
    \\`zig build changelog-check`.
    \\
;

fn usage(io: std.Io) !void {
    try stderr(io, usage_text);
    std.process.exit(2);
}

fn stdout(io: std.Io, text: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var file: std.Io.File.Writer = .initStreaming(.stdout(), io, &buffer);
    try file.interface.writeAll(text);
    try file.interface.flush();
}

fn stderr(io: std.Io, text: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var file: std.Io.File.Writer = .initStreaming(.stderr(), io, &buffer);
    try file.interface.writeAll(text);
    try file.interface.flush();
}

test "versions and dates are parsed strictly" {
    try std.testing.expectEqualSlices(u64, &[_]u64{ 0, 2, 10 }, &parseVersion("0.2.10").?);
    try std.testing.expect(parseVersion("0.2") == null);
    try std.testing.expect(parseVersion("0.2.10.") == null);
    try std.testing.expect(parseVersion("0.2.10.1") == null);
    try std.testing.expect(parseVersion("0.02.10") == null);
    try std.testing.expect(parseVersion("0.x.1") == null);
    try std.testing.expect(parseVersion("") == null);
    try std.testing.expect(parseDate("2026-12-07"));
    try std.testing.expect(parseDate("2026-02-28"));
    try std.testing.expect(!parseDate("2026-02-29"));
    try std.testing.expect(!parseDate("2026-02-30"));
    try std.testing.expect(parseDate("2028-02-29"));
    try std.testing.expect(!parseDate("2028-02-30"));
    try std.testing.expect(!parseDate("1900-02-29"));
    try std.testing.expect(parseDate("2000-02-29"));
    try std.testing.expect(parseDate("2026-04-30"));
    try std.testing.expect(!parseDate("2026-04-31"));
    try std.testing.expect(!parseDate("2026-13-07"));
    try std.testing.expect(!parseDate("2026-12-32"));
    try std.testing.expect(!parseDate("2026-1-7"));
    try std.testing.expect(!parseDate("07-12-2026"));
}

test "released headings must match the tag spelling and use a calendar date" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const zon = "    .version = \"0.1.0\",\n";
    const cases = .{
        .{ "0.1.0", "2026-02-28", "" },
        .{ "0.1.0.", "2026-02-28", "[0.1.0.]: not a MAJOR.MINOR.PATCH version" },
        .{ "0.01.0", "2026-02-28", "[0.01.0]: not a MAJOR.MINOR.PATCH version" },
        .{ "0.1.0", "2026-02-30", "[0.1.0]: '2026-02-30' is not a date" },
    };
    inline for (cases) |case| {
        const version, const date, const diagnostic = case;
        const changelog = try std.fmt.allocPrint(arena,
            \\## [Unreleased]
            \\
            \\## [{s}] - {s}
            \\
            \\### Fixed
            \\
            \\- A fix.
            \\
            \\[Unreleased]: https://example.invalid/compare
            \\[{s}]: https://example.invalid/tag
        , .{ version, date, version });
        var problems = std.array_list.Managed([]const u8).init(arena);
        try check(arena, changelog, zon, &problems);
        if (diagnostic.len == 0) {
            try std.testing.expectEqual(0, problems.items.len);
        } else {
            try std.testing.expectEqual(1, problems.items.len);
            try std.testing.expectEqualStrings(diagnostic, problems.items[0]);
        }
    }
}

test "the rules accept a pre-release file and reject a mislabelled one" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const zon = "    .version = \"0.1.0\",\n";

    {
        var problems = std.array_list.Managed([]const u8).init(arena);
        try check(arena,
            \\# Changelog
            \\
            \\## [Unreleased]
            \\
            \\### Added
            \\
            \\- a thing
            \\
        , zon, &problems);
        try std.testing.expectEqual(@as(usize, 0), problems.items.len);
    }

    {
        // A patch section adding something: a feature raises MINOR.
        var problems = std.array_list.Managed([]const u8).init(arena);
        try check(arena,
            \\## [Unreleased]
            \\
            \\## [0.1.1] - 2026-12-07
            \\
            \\### Added
            \\
            \\- a thing
            \\
            \\[Unreleased]: https://example.invalid/compare
            \\[0.1.1]: https://example.invalid/tag
            \\
        , "    .version = \"0.1.1\",\n", &problems);
        var found = false;
        for (problems.items) |problem| {
            if (std.mem.indexOf(u8, problem, "patch release") != null) found = true;
        }
        try std.testing.expect(found);
    }

    {
        // The version in the zon file must be the newest section.
        var problems = std.array_list.Managed([]const u8).init(arena);
        try check(arena,
            \\## [Unreleased]
            \\
            \\## [0.2.0] - 2026-12-07
            \\
            \\### Added
            \\
            \\- a thing
            \\
            \\[Unreleased]: https://example.invalid/compare
            \\[0.2.0]: https://example.invalid/tag
            \\
        , zon, &problems);
        var found = false;
        for (problems.items) |problem| {
            if (std.mem.indexOf(u8, problem, "newest section is 0.2.0") != null) found = true;
        }
        try std.testing.expect(found);
    }

    {
        // Sections must descend, and the first must be Unreleased.
        var problems = std.array_list.Managed([]const u8).init(arena);
        try check(arena,
            \\## [0.1.0] - 2026-12-01
            \\
            \\## [Unreleased]
            \\
            \\[Unreleased]: https://example.invalid/compare
            \\[0.1.0]: https://example.invalid/tag
            \\
        , zon, &problems);
        var found = false;
        for (problems.items) |problem| {
            if (std.mem.indexOf(u8, problem, "first section must be") != null) found = true;
        }
        try std.testing.expect(found);
    }
}
