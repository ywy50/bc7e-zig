---
kind: decision
status: Decided
---

# 0001: Tarballs only

**Kind:** `decision`

## Question

Which release artifacts should `bc7enc` publish: static tarballs, Debian and
RPM packages, an Arch package, a macOS app, or all of them?

## Options

1. Static tarballs for x86_64 and aarch64 Linux, with checksums and
   provenance. One script, no packaging dependencies.
2. Tarballs plus `.deb` and `.rpm` through nfpm, and an AUR `-bin` package, as
   the niimbench release does.
3. Tarballs plus a Homebrew formula and a macOS bundle.

## Decision

Option 1: static archives with `.sha256` files, not distro packages. Which
systems a release covers, and that the archives are cross-compiled, is
[decision 0009](0009-release-targets.md). The workflow attests build
provenance when the repository is public; a private repository's release does
not depend on one ([releasing](../cookbook/releasing.md)).

## Reasons

`bc7enc` is a single-file CLI with no runtime data, no service and no menu
entry; installation is "put the binary on `PATH`". The niimbench process exists
partly because it ships fonts, icons, a desktop file and a Mac app bundle, and
each needs a package to install it. None of that applies here. The parts of the
niimbench process that do apply are kept: tag on `main`, version from
`build.zig.zon`, release notes from the changelog section, tests on the tagged
tree, static `ReleaseSafe` binaries, checksums and attestation.

## Cost

A user who wants `apt install bc7enc` must package it themselves. Adding
packages later is additive and does not invalidate existing tags.

## Reopens if

Which systems the archives cover is no longer this record's:
[decision 0009](0009-release-targets.md) widened it to five, cross-compiled.

The tool grows runtime data, a desktop entry, or a second binary that must be
installed together.
