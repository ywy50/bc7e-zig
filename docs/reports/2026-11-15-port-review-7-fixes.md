---
kind: report
---

# Disposition of the seventh audit's findings

**Kind:** `report`

[The seventh audit](2026-11-15-port-review-7.md) reviewed `041eb6d` and found
two reproducible issues plus one stale comment. All are addressed here; the
sixth audit's findings remain fixed in this tree.

## C01 — a long valid output path turned success into an error

Confirmed and fixed. The container was flushed, then its status line was
formatted into a 256-byte stack buffer; a path longer than the buffer made
`bufPrint` return `NoSpaceLeft`, which propagated after the output was already
complete. The unpack status line had the same shape.

Both lines are now formatted with `std.fmt.allocPrint` into the run's arena and
written through the same stdout writer, so path length is bounded by memory,
not by a status buffer. A formatting or allocation failure is still an error,
but it is no longer triggered by ordinary valid paths. The error paths
(`failWrite`, `failRead`, `refuseAlias` and `psnr`'s `fail`) now print through
a streaming writer as well, so a long path in an error message is not
truncated.

Evidence: `tools/cli-checks.sh` builds a directory whose name is six 52-byte
components below the temporary work directory (over 300 bytes) and requires
both the container and unpack runs to exit 0 with non-empty files. Both pass;
the reproduction from the report now exits 0.

## C02 — empty images were constructible but unsafe for mip generation

Confirmed and fixed by defining the boundary at mip generation.
`Image.init` remains the buffer descriptor it was (its only assertion is that
the pixel count matches the dimensions), and `generateMips` now returns
`error.EmptyImage` when either dimension is zero, before it touches the
source. It no longer samples pixel zero of an empty buffer or produces a 1×1
level from nothing.

Tests cover 0×0, 0×2 and 2×0, alongside the existing 1×1 case. The module doc,
the library contract's `image` row and decision 0004's mip policy record the
rule. PNG input already rejects zero dimensions, so the CLI cannot reach the
case.

The same boundary now checks the buffer length: the constructor's assertion is
compiled out in a release build, so `generateMips` returns `LengthMismatch`
when `pixels.len` does not equal `width * height`. A test builds that image
directly rather than through `init`. `flipVertically` follows the same policy:
it returns `LengthMismatch` for a mismatched buffer, and only an empty image or
a single row is a no-op.

## Stale comment

`png.encode`'s doc comment said one IDAT; it now says consecutive IDAT chunks
of at most 1 MiB, matching the implementation and the PNG contract.

## Previous findings

B01–B04 from the sixth audit are unchanged and verified by their existing
tests and CLI cases. The inode-only identity fallback on platforms without
device identity remains the documented behaviour.

## Verification

| Command | Result |
|---|---|
| `zig fmt --check build.zig build.zig.zon src tools` | Passed |
| `zig build docs-check` | Passed, 79 pages |
| `zig build test --summary all` | 100/100 |
| `zig build test -Doptimize=ReleaseFast --summary all` | 100/100 |
| `zig build test -Doptimize=ReleaseSafe --summary all` | 100/100 |
| `tools/cli-checks.sh` | failures=0, including the two long-path cases |
| `tools/psnr-checks.sh` | failures=0 |

## Limits

The long-path case exercises one filesystem and a path comfortably below
`PATH_MAX`; a path near the system limit can still fail in the kernel, which is
a genuine I/O error. The empty-image policy applies to `generateMips`; other
callers that build an image with zero dimensions remain responsible for not
indexing it, and PNG input is the tool's only construction path.
