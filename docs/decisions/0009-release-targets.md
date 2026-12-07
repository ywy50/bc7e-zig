---
kind: decision
status: Decided
---

# 0009: A release carries five cross-compiled archives

**Kind:** `decision`

## Question

[Decision 0001](0001-packaging-confidence.md) settled on archives rather than
packages, and named two: Linux on x86-64 and ARM64, each built on a runner of
its own architecture. The tool is meant to be used without building it, on
Windows and macOS too. Which systems does a release cover, and where is each
binary built?

## Options

1. Keep two Linux archives, each built natively. Windows and macOS users build
   from source.
2. Five archives — Linux x86-64 and ARM64, Windows x86-64, macOS x86-64 and
   ARM64 — each built on a runner of its own system. Five build environments
   to keep alike.
3. The same five, all cross-compiled by Zig on one Linux runner, then each
   downloaded and run on a runner of its own system before the release is
   published.

## Decision

Option 3 replaces the two-target plan in [decision 0001](0001-packaging-confidence.md).
Linux and macOS use `.tar.gz` archives, and Windows uses a `.zip` archive.

## Reasons

The tool links no libc and no C, so Zig builds every target from any host with
one command, and one build environment produces all five. That was checked
rather than assumed: the Linux x86-64 archive, the ARM64 one under qemu and the
Windows one under Wine each wrote a file identical to the others' for the same
picture, and each reproduces the upstream reference's block bytes for the
committed fixture through `tools/verify-archive.sh`.

Cross-compiling leaves one gap — a binary nobody ran on its own system — and
the workflow is written to close it: the release stays a draft until the
`verify` job has run each archive where it will be used. The
[November 2026 verification report](../reports/2026-11-17-verification.md)
lists the targets exercised before the first release.

Windows needs no installer and macOS no bundle for a command-line tool; the
archive is the binary and its licences. Windows on ARM64 and the BSDs are left
out until someone asks: each is one more line in `tools/dist.sh` and one more
runner.

## Cost

A macOS binary downloaded through a browser is quarantined until the user
clears the attribute, because the binaries carry the linker's ad-hoc signature
and no Developer ID. The ARM64 Linux archive is no longer built on ARM64
hardware, only run there.

## Reopens if

A target needs something Zig cannot cross-compile — a signed and notarised
macOS binary, a system library — or the verify job shows a cross-compiled
binary behaving differently from a native build.
