---
kind: report
---

# Disposition of the sixth audit's findings

**Kind:** `report`

[The sixth audit](2026-11-15-port-review-6.md) reviewed `cca6942` and listed
four findings. All four are addressed here; B01 and B02 were real failures, B03
a public-API boundary, and B04 a documentation mismatch.

## B01 — paths that name the same file bypassed overwrite protection

Confirmed and fixed. The string comparison could not see a symbolic link, a
hard link, or an aliased parent directory, and the later `truncate` followed
them.

The tool now compares **filesystem identity** — device and inode — of the
input, the container and the unpacked PNG. It opens every output without
truncating, stats those very handles, refuses a match with
`InputIsOutput`/`UnpackIsOutput` (exit 2), and only then truncates and writes.
Because the check and the write use one handle, a rename after the check
cannot redirect the truncation.

Evidence, the three reproductions:

```bash
audit_case=$(mktemp -d)
cp src/png/fixtures/rgba8_5x4.png "$audit_case/source.png"
ln -s source.png "$audit_case/alias.dds"
zig-out/bin/bc7enc "$audit_case/source.png" -o "$audit_case/alias.dds"
od -An -tc -N4 "$audit_case/source.png"
```

exit 2, message `InputIsOutput`, source still begins `211 P N G`. The
hard-link output/unpack case exits 2 with `UnpackIsOutput` and leaves the
shared file untouched. A parent-directory alias
(`real/source.png` versus `link/source.png` where `link -> real`) is refused
the same way. A normal overwrite of a different output still succeeds.

`tools/cli-checks.sh` gained four alias cases: `alias-symlink`,
`alias-hardlink`, `alias-parent` (an aliased parent directory) and
`alias-unpack-input` (the unpack path hard-linked to the source), each with a
byte comparison that the source survived.

On Linux the identity is exact (`statx` with `AT.EMPTY_PATH` gives device and
inode); if an old kernel or a sandbox refuses `statx`, and on every other OS,
the helper falls back to the inode alone. That can refuse two files on
different filesystems that happen to share an inode number — a false refusal,
never a missed alias on one filesystem.

## B02 — the public scale helper overflowed before rejecting its grid

Confirmed and fixed. `computeBlockMseScales` compared
`block_pixels.len < total_blocks * 16`; two `0xffffffff` dimensions overflow
that multiply. It now compares `total_blocks > block_pixels.len / 16`, which
cannot overflow and keeps the zero-grid check. A test calls it with the maximum
u32 grid, a zero dimension and one block against an empty slice, and requires
`LengthMismatch` for each.

## B03 — the PNG writer had no chunk-size bound

Confirmed in the source. The writer now splits the compressed stream into
IDAT chunks of at most 1 MiB, and `writeChunk` asserts the format's 2^31-1
limit; the cast can no longer trap or overflow. A test writes 10 bytes with a
4-byte limit and parses the three chunks back: each length is within the limit,
each CRC matches, and their concatenation is the input.

The stream is still compressed into memory before chunking. That is the
implementation cost the audit names, not a correctness failure.

## B04 — the KTX2 parser promised per-level validation it did not do

Confirmed and fixed by narrowing the guarantee. `ktx2.parseHeader` checks the
identifier, format, dimensions, level count, face count, supercompression, the
DFD's placement and its self-length. It does not read the level entries; the
comment now says so, and the container contract says a level reader checks the
entry it uses. `psnr` owns that check and already rejects an out-of-file index
entry in a crafted case.

## Verification

| Command | Result |
|---|---|
| `zig fmt --check build.zig build.zig.zon src tools` | Passed |
| `zig build docs-check` | Passed, 76 pages |
| `zig build test --summary all` | 97/97 |
| `tools/cli-checks.sh` | failures=0, including the four alias cases |
| `tools/psnr-checks.sh` | failures=0 |
| B01 reproductions above | exit 2, source bytes intact |

## Limits

The identity check is exact on Linux; the non-Linux fallback is inode-only, as
described above. The input is opened before it is read and its identity comes
from that same handle, so the bytes decoded and the file compared with each
output cannot be separated by a rename. Another process can still remove or
replace an output *path* after the check, but the write goes to the handle
that was checked, not to whatever the path names later.
