const std = @import("std");
const bc7e_levels = @import("src/bc7e/levels.zig");

/// Link `src/bc7e.zig`, compiled for `target` and exported as kernel `name`,
/// into the module.
fn addKernel(
    b: *std.Build,
    mod: *std.Build.Module,
    name: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
) void {
    const options = b.addOptions();
    options.addOption([]const u8, "kernel_name", name);
    const kernel = b.addObject(.{
        .name = b.fmt("bc7e_{s}", .{name}),
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bc7e_kernel.zig"),
            .target = target,
            .optimize = optimize,
            // The executable is a static PIE, so this separately compiled
            // object is position-independent too. Debug info records the
            // build directory; only Debug keeps it.
            .pic = true,
            .strip = optimize != .debug,
        }),
    });
    kernel.root_module.addOptions("build_options", options);
    mod.addObject(kernel);
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.addModule("bc7enc", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        // Without this the module keeps its Debug default, and `mod_tests`
        // below would link it that way however `-Doptimize` is set — the
        // optimised test run would quietly test unoptimised code.
        .optimize = optimize,
        // Position-independent, so it can link into the PIE executable.
        // Release debug info embeds the directory the build ran in and the
        // compiler's install path, so two machines would not produce the same
        // binary. Debug keeps the info. Stack protection stays off: this
        // toolchain requires libc for it, and the Linux release is static.
        .pic = true,
        .strip = optimize != .debug,
    });

    // The version in build.zig.zon is the one place it is written. The binary
    // reports it, and the release workflow checks the tag against it.
    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", @import("build.zig.zon").version);
    mod.addOptions("build_options", build_options);

    // The BC7 encoder is linked in more than once, and picks one copy when it
    // first runs (docs/decisions/0008-bc7e-kernels.md):
    //
    // - On x86-64, compiled for each feature level the target does not already
    //   guarantee: a binary built for any x86-64 would otherwise call a
    //   library routine for every `@floor` lane.
    // - In ReleaseSafe, compiled for the build's own target without the
    //   safety checks, and the levels likewise. The checks stay on everything
    //   that reads a file or an argument; the encoder's loops take sixteen
    //   texels of any value, and the checks cost them a quarter of their speed.
    //
    // The package's consumers get the same kernels, because they are linked
    // into the module.
    const kernel_optimize: std.lang.Optimize = if (optimize == .safe) .fast else optimize;
    var kernel_names: std.ArrayList([]const u8) = .empty;
    if (optimize == .safe) {
        addKernel(b, mod, "base", target, kernel_optimize);
        kernel_names.append(b.allocator, "base") catch @panic("OOM");
    }
    if (target.result.cpu.arch == .x86_64) {
        for (bc7e_levels.levels) |level| {
            const guaranteed = for (level.features) |feature| {
                if (!target.result.cpu.features.isEnabled(@backingInt(feature))) break false;
            } else true;
            if (guaranteed) continue;

            var query = std.Target.Query.fromTarget(&target.result);
            query.cpu_model = .{ .explicit = std.Target.Cpu.Arch.x86_64.parseCpuModel(level.cpu_model).? };
            query.cpu_features_add = .empty;
            query.cpu_features_sub = .empty;
            addKernel(b, mod, level.name, b.resolveTargetQuery(query), kernel_optimize);
            kernel_names.append(b.allocator, level.name) catch @panic("OOM");
        }
    }
    build_options.addOption([]const []const u8, "bc7e_kernels", kernel_names.items);

    const exe = b.addExecutable(.{
        .name = "bc7enc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .pic = true,
            .strip = optimize != .debug,
            .imports = &.{
                .{ .name = "bc7enc", .module = mod },
            },
        }),
    });
    // Static PIE: the file is not loaded at a fixed address, and it still
    // links no libc (tools/dist.sh checks that, and `file` still reports a
    // static Linux binary). Stack protection needs libc, which this binary
    // does not link.
    exe.pie = true;
    b.installArtifact(exe);

    const run_step = b.step("run", "Run the tool");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    run_step.dependOn(&run_cmd.step);

    // Filters are applied when the test binary is compiled. The runner rejects
    // a runtime `--test-filter`, and an empty list runs the whole suite. The
    // same list goes to every test binary, so a name that lives in only one of
    // them still succeeds: the others report zero tests.
    const test_filters = b.option(
        []const []const u8,
        "test-filter",
        "Run only tests whose names contain this substring",
    ) orelse &.{};
    const mod_test_root = switch (target.result.os.tag) {
        .macos, .windows => if (optimize == .debug) blk: {
            // Zig 0.17.1 emits invalid LLVM debug metadata for this test root.
            const stripped = b.allocator.create(std.Build.Module) catch @panic("OOM");
            stripped.init(b, .{ .existing = mod });
            stripped.strip = true;
            break :blk stripped;
        } else mod,
        else => mod,
    };
    const mod_tests = b.addTest(.{ .root_module = mod_test_root, .filters = test_filters });
    const run_mod_tests = b.addRunArtifact(mod_tests);
    const exe_tests = b.addTest(.{ .root_module = exe.root_module, .filters = test_filters });
    const run_exe_tests = b.addRunArtifact(exe_tests);

    const test_step = b.step("test", "Run the tests");
    test_step.dependOn(&run_mod_tests.step);
    const standalone_files = b.addWriteFiles();
    const standalone_root = standalone_files.addCopyFile(b.path("src/decode_fast.zig"), "decode_fast.zig");
    _ = standalone_files.addCopyFile(b.path("src/bc7e/tables.zig"), "bc7e/tables.zig");
    const standalone = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = standalone_root,
        .target = target,
        .optimize = optimize,
    }) });
    const run_standalone = b.addRunArtifact(standalone);
    test_step.dependOn(&run_standalone.step);
    b.step("test-standalone-decoder", "Test the fast BC7 decoder with only its tables").dependOn(&run_standalone.step);

    // The library's tests alone, built with LLVM: the target of
    // `zig build test-lib --fuzz`. The fuzzer refuses a run that includes a
    // test binary with no fuzz test, and it needs coverage instrumentation,
    // which Zig's own backend — the default for a Debug build on x86-64 — does
    // not emit: without it the fuzzer stops with "pcs_len was zero".
    const fuzz_tests = b.addTest(.{ .root_module = mod_test_root, .use_llvm = true, .filters = test_filters });
    const lib_test_step = b.step("test-lib", "Run the library's tests alone, built with LLVM (the --fuzz target)");
    lib_test_step.dependOn(&b.addRunArtifact(fuzz_tests).step);
    test_step.dependOn(&run_exe_tests.step);

    // The comparison harness encodes a raw RGBA8 file to blocks. It is a
    // development tool, not the command-line encoder, so it is not installed
    // by the default step. `tools/` is outside the package's file whitelist in
    // `build.zig.zon`, so every target rooted there is registered only when the
    // directory is present: a tree built from the published package runs 140
    // tests, and a checkout runs the harness's nine as well. The probe looks
    // beside build.zig. Zig finds that file in a parent and does not change
    // directory, so a cwd probe would miss `tools/` and drop these steps. It
    // is not a configure dependency, because Zig 0.17 fails to configure a
    // missing path; the only consequence is that a package tree which later
    // gains `tools/` keeps its cached configuration until `build.zig` changes.
    // `tools/package-check.sh` runs the whitelisted tree for real.
    const have_tools = if (b.root.root_dir.handle.access(b.graph.io, "tools", .{})) |_| true else |_| false;
    // CI's formatter check. `tools/` is checkout-only, same as the steps below:
    // a missing path fails configuration on Zig 0.17.
    const fmt_paths: []const std.Build.LazyPath = if (have_tools) &.{
        b.path("build.zig"),
        b.path("build.zig.zon"),
        b.path("src"),
        b.path("tools"),
    } else &.{
        b.path("build.zig"),
        b.path("build.zig.zon"),
        b.path("src"),
    };
    const fmt_step = b.step("fmt", "Check formatting (the CI formatter check)");
    fmt_step.dependOn(&b.addFmt(.{ .paths = fmt_paths, .check = true }).step);
    if (have_tools) {
        const raw_bc7 = b.addExecutable(.{
            .name = "raw-bc7",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tools/raw-bc7.zig"),
                .target = target,
                .optimize = optimize,
                .pic = true,
                .strip = optimize != .debug,
                .imports = &.{
                    .{ .name = "bc7enc", .module = mod },
                },
            }),
        });
        raw_bc7.pie = true;
        const raw_bc7_step = b.step("raw-bc7", "Build the BC7 comparison harness");
        raw_bc7_step.dependOn(&b.addInstallArtifact(raw_bc7, .{}).step);

        const raw_decode = b.addExecutable(.{
            .name = "raw-decode",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tools/raw-decode.zig"),
                .target = target,
                .optimize = optimize,
                .pic = true,
                .strip = optimize != .debug,
                .imports = &.{
                    .{ .name = "bc7enc", .module = mod },
                },
            }),
        });
        raw_decode.pie = true;
        const raw_decode_step = b.step("raw-decode", "Build the block decoder comparison harness");
        raw_decode_step.dependOn(&b.addInstallArtifact(raw_decode, .{}).step);

        const raw_png = b.addExecutable(.{
            .name = "raw-png",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tools/raw-png.zig"),
                .target = target,
                .optimize = optimize,
                .pic = true,
                .strip = optimize != .debug,
                .imports = &.{
                    .{ .name = "bc7enc", .module = mod },
                },
            }),
        });
        raw_png.pie = true;
        const raw_png_step = b.step("raw-png", "Build the PNG decoder comparison harness");
        raw_png_step.dependOn(&b.addInstallArtifact(raw_png, .{}).step);

        const psnr = b.addExecutable(.{
            .name = "psnr",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tools/psnr.zig"),
                .target = target,
                .optimize = optimize,
                .pic = true,
                .strip = optimize != .debug,
                .imports = &.{
                    .{ .name = "bc7enc", .module = mod },
                },
            }),
        });
        psnr.pie = true;
        const psnr_step = b.step("psnr", "Build the quality measurement tool");
        psnr_step.dependOn(&b.addInstallArtifact(psnr, .{}).step);

        // The raw harnesses have no tests and no default install, so nothing
        // else compiles them: a removed identifier once broke `raw-bc7` while
        // every test passed. The suite compiles them without installing.
        test_step.dependOn(&raw_bc7.step);
        test_step.dependOn(&raw_decode.step);
        test_step.dependOn(&raw_png.step);

        // The harness reads containers, so its tests run with the suite.
        const psnr_tests = b.addTest(.{ .root_module = psnr.root_module, .filters = test_filters });
        test_step.dependOn(&b.addRunArtifact(psnr_tests).step);

        // The docs checker reads the tree, so its step runs it rather than
        // building it for later use.
        const docs_check = b.addExecutable(.{
            .name = "docs-check",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tools/docs-check.zig"),
                .target = target,
                .optimize = optimize,
                .pic = true,
                .strip = optimize != .debug,
            }),
        });
        docs_check.pie = true;
        const docs_check_step = b.step("docs-check", "Check the docs tree's structure");
        const run_docs_check = b.addRunArtifact(docs_check);
        docs_check_step.dependOn(&run_docs_check.step);

        // The BOM unit test lives in this file. `docs-check` runs the
        // executable, and the shell harness does not call that function, so
        // without this the test never runs.
        const docs_check_tests = b.addTest(.{ .root_module = docs_check.root_module, .filters = test_filters });
        test_step.dependOn(&b.addRunArtifact(docs_check_tests).step);

        // CHANGELOG.md against build.zig.zon and the versioning rules: a
        // release takes its notes from that file and its version from the zon.
        const changelog_check = b.addExecutable(.{
            .name = "changelog-check",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tools/changelog-check.zig"),
                .target = target,
                .optimize = optimize,
                .pic = true,
                .strip = optimize != .debug,
            }),
        });
        changelog_check.pie = true;
        // It reads the two files from the working directory, so the step runs
        // it the way a person would.
        const changelog_check_step = b.step("changelog-check", "Check CHANGELOG.md against build.zig.zon");
        changelog_check_step.dependOn(&b.addRunArtifact(changelog_check).step);

        // Its parsing rules are unit tests in the same file.
        const changelog_check_tests = b.addTest(.{ .root_module = changelog_check.root_module, .filters = test_filters });
        test_step.dependOn(&b.addRunArtifact(changelog_check_tests).step);

        // The checker's own negative cases run the installed binary against a
        // temporary tree, so it is installable on its own.
        const docs_check_build_step = b.step("docs-check-build", "Install the docs structure checker");
        docs_check_build_step.dependOn(&b.addInstallArtifact(docs_check, .{}).step);

        // CI downloads ShellCheck 0.11.0. The system package on the same
        // Ubuntu release is 0.9.0 and does not apply .shellcheckrc. The
        // script names that mismatch instead of reporting a clean run.
        const shellcheck = b.addSystemCommand(&.{ "sh", "tools/shellcheck.sh" });
        shellcheck.setCwd(b.path("."));
        const shellcheck_step = b.step("shellcheck", "Run ShellCheck 0.11.0 with -S style (the CI shellcheck)");
        shellcheck_step.dependOn(&shellcheck.step);
    }
}
