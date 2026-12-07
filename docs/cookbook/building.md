---
kind: cookbook
---

# Building

**Kind:** `cookbook`

Prerequisite: Zig 0.17.1, the version pinned in `build.zig.zon`.

Targets must be 64-bit. Block and container sizes are computed in `usize`, and
a 32-bit `usize` cannot hold a large level's block count before the bounds
check runs, so `src/root.zig` refuses to compile for such a target. The release
binaries are the five `tools/dist.sh` targets: x86_64 and aarch64 Linux,
x86_64 Windows, and x86_64 and aarch64 macOS. CI cross-compiles all five on
every push, so a target-specific slip fails there.

Build the library and the tool:

```bash
zig build
```

Build with optimisation, as a release does:

```bash
zig build -Doptimize=ReleaseSafe
```

Run the formatter check the way CI does (`zig build fmt` is that check), then
format the same paths:

```bash
zig build fmt
zig fmt build.zig build.zig.zon src tools
```

Check the docs tree's structure, which CI also does:

```bash
zig build docs-check
```

It fails on a page without a metadata block, an unknown kind, a kind that
disagrees with its folder's template (or a template declaring an unknown kind), a page the catalog does not link or does
not list in its pages table, a catalog row whose kind is wrong, a broken
relative link, a code span naming a `src/` or `tools/` file that does not
exist, or a prose pointer at a local-only path. The rules are in
[`../AGENTS.md`](../AGENTS.md#checks).

The checker's own rules are tested against a temporary tree, one case per rule:

```bash
tools/docs-check-test.sh
```

Check CHANGELOG.md against build.zig.zon and the versioning rules in
[`../contracts/cli.md`](../contracts/cli.md), which is the file a release takes
its notes from:

```bash
zig build changelog-check
```

It fails on a first section that is not `Unreleased`, a heading that is not a
`## [X.Y.Z] - YYYY-MM-DD` section, sections out of order or repeated, a
subsection that is not one of the six Keep a Changelog labels, a `build.zig.zon`
version that is not the newest section once a release exists, and — while the
version is 0 — a patch section with an `### Added` or `### Removed` list, since
both raise MINOR. Its parsing rules are unit tests in the same file.

It must print `failures=0`; CI runs it after the check on the real tree.

The build installs `zig-out/bin/bc7enc`. A build failure is a real failure:
there is no generated C and no optional dependency to blame.

## Check

`zig build`, `zig build fmt`, `zig build docs-check` and `zig build changelog-check` all exit zero.
