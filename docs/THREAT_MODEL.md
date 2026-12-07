---
kind: architecture
---

# Threat model

**Kind:** `architecture`

**Owns:** what this tree can be attacked through, what that costs, and which controls the code actually implements.
**Not:** module layout ([`architecture/architecture.md`](architecture/architecture.md)), the PNG and container contracts, or a vulnerability fix. A defect found here stays a defect until a change to the code.

Last reviewed: 2026-12-07, against the source named below. No owner and no review cadence are named in this repository. There is no `SECURITY.md` and no disclosure contact in the tree.

## Risk-ranked summary

The program is a local encoder. It has no listener, no account, and no stored credential. Every ranked item is a local process that reads files the invoking user can already read and writes files that user can already write. Ranks are exploitability first, then blast radius of one run.

| Rank | What goes wrong | Where it enters | What the code does | What it does not do |
|---|---|---|---|---|
| High | A PNG whose `IDAT` is long enough for the expansion check still makes `decode` allocate and fill `width * height` RGBA8 pixels before any `IDAT` byte is inflated. At 16384 texels per `IDAT` byte, a 1 GiB read can name 2^44 pixels (2^46 bytes). A host that overcommits faults those pages in during the fill and can kill this process or others. The shipped tool then names `OutOfMemory` and exits 4. | `decode` in `src/png.zig`, after a read of at most 1 GiB in `readOpenPng` (`src/tool.zig`) or in `tools/raw-png.zig` | Each axis must be 1..(2^24). A pixel count above `IDAT length * 16384` is `InvalidData` and the RGBA buffer is not allocated, so a few-dozen-byte file cannot name a 2^24 by 2^24 picture. A count the `IDAT` can hold is `allocator.alloc` of `width * height` pixels and a `@memset` of that buffer. Inflation is one scanline: `rowBytes` is `(width * channels * depth + 7) / 8`, so a wide row can still be large and is held twice (`row_storage` and `prev`). `expectedRawSize` is only the countdown in `remaining`; a short or overlong zlib stream is `InvalidData`. `failDecode` in `src/tool.zig` exits 4; `tools/raw-png.zig` exits 1. | The expansion allowance is not a memory cap. `decode` has no compressed-size cap of its own; the 1 GiB cap is the tool read and `tools/raw-png.zig`. |
| Medium | A memory-safety bug in the encoder loops the shipped build compiles with safety checks off, or in the legacy DDS walk that no fuzz target calls. | Encoder kernels: `build.zig`. Legacy fourCC DDS: `payloadAtLevel` in `tools/psnr.zig`. | PNG chunk CRC, order, and dimensions are checked (`src/png.zig`). DX10 and KTX2 headers reject sizes and formats they do not implement (`src/dds.zig`, `src/ktx2.zig`). Release archives are built `ReleaseSafe` (`tools/dist.sh`). Coverage-guided fuzz targets: `fuzzDecode` in `src/png.zig` (a 1024-byte buffer); `fuzzEncode` in `src/bc7e.zig` (one 64-byte block through `compressBlocks`, required to match `compressBlock`); `fuzzContainerHeader` and `fuzzParse` in `src/ktx2.zig` (the first also calls `dds.parseHeader`); `fuzzBlock` and `fuzzBc7Block` in `src/decode.zig`. | In a `ReleaseSafe` build the bc7e kernels are still compiled as `ReleaseFast` (`kernel_optimize` in `build.zig`), so a bug in those loops is not a safety panic in the binary people download. `fuzzEncode` is one block and does not run the threaded split. `fuzzDecode` returns on any error, including `OutOfMemory` and `InvalidData`, so it does not require a picture the `IDAT` can hold to be refused for size. The PNG fuzz buffer is 1024 bytes, so it does not exercise an allocation at that allowance. |
| Low | A run overwrites a file it also read, or two concurrent runs drop a CSV row. | Output paths in `src/tool.zig` | Outputs are opened without truncation, compared to the still-open inputs by file identity, and truncated only after that. | Off Linux the device id is recorded as 0, so the check can only false-refuse across filesystems when both inodes are non-zero. An inode of 0 is not compared, so a volume that reports no file ids is not refused wholesale; a resolved path that matches an opened input is still refused, case-insensitively on Windows. On Windows a reserved device name is refused before the open. If the filesystem cannot lock, the CSV row is still written (`appendCsvRow`). |
| Low | A checkout harness truncates its output as soon as the path opens, including when that path is the file it just read. | `tools/raw-png.zig`, `tools/raw-bc7.zig`, `tools/raw-decode.zig` | The shipped `bc7enc` refuses that alias (`refuseRoleCollision` in `src/tool.zig`). | These three call `createFile` with truncation on and never compare file identities. |
| — | Network attack, stolen credentials, cross-tenant access | None of these exist in `src/` | — | — |

## Boundaries

### Internet

Nothing listens. `src/main.zig` calls `run` in `src/root.zig`, which reads the argument vector and then `tool.run`. A search of `src/` finds no environment read and no socket. Dependencies in `build.zig.zon` are empty. A copy of the repository cannot be reached from the network unless the person who runs it is reached some other way.

### Authentication

There is no authentication boundary and no privilege transition. The process keeps the uid of whoever invoked it. It does not setuid, does not read a token, and does not impersonate another user. Spoofing a caller is not a meaningful threat: the caller is the operating system's process, and the files it can open are already that user's.

### Files and arguments to the process

This is the boundary that exists. Bytes outside the process are the argument vector and the files those arguments name. They are untrusted as image data and as paths. They are trusted as "this user is allowed to read and write these paths," because the kernel enforces that, not this program.

Path strings are resolved and then discarded for the alias decision. The decision uses the identity of the file descriptors the run still holds (`FileIdentity` in `src/tool.zig`), so a rename onto the input path after the read does not make a later output check a different file.

### Caller to the library

`png.decode`, `dds.parseHeader`, and `ktx2.parseHeader` take a byte slice and treat it as untrusted. `bc7e.compressBlocksThreaded` checks that the block slice and the texel slice agree in length, then encodes. The caller is trusted to own the memory. Embedding the library in a process that decodes PNGs from anyone else moves the high-ranked allocation threat into that process; the library does not add a sandbox.

### Build to the binary people download

A tag build runs in [`.github/workflows/release.yml`](../.github/workflows/release.yml): the tag must be on `main` and match `build.zig.zon`, an already-published release is not replaced, actions are pinned by commit, archives are uploaded with `.sha256` files, and each archive is run on its own OS before the draft is published. Provenance attestation runs only when the repository is not private, and the workflow does not fail closed when attestation is skipped. Checksums are the control a downloader can always run; the root `README.md` tells them to. Attestation is not a control on a private repository.

The published package list in `build.zig.zon` is `src/` plus the build files and the licence texts. `tools/` is a checkout-only surface.

## Entry points

Shipped, from `src/main.zig`:

| Input | Bound | Code |
|---|---|---|
| Argument vector | Parsed as flags; unknown or incomplete flags exit 2 before any picture is written | `parseArgs` in `src/tool.zig` |
| Positional PNG, and `--alpha-from` | Read capped at 1 GiB, then `png.decode` | `readOpenPng` in `src/tool.zig` |
| `--sweep` listing | Listing capped at 16 MiB; each named path is read as a PNG under the same cap | `runSweep` in `src/tool.zig` |
| `-o`, `--unpack`, `--report`, `--csv` | Created with truncation off, then refused if the open file is one this run already opened | `run` in `src/tool.zig` |
| `--threads` | Workers capped at four times the CPU count and at the block count; the RDO pass caps at 128 | `workerCount` in `src/tool.zig` (BC1–BC5), `src/bc7e.zig`, `src/bc7enc.zig`, and `src/ert.zig` |

Checkout only, built when `tools/` is present (`build.zig`). Not in the package file list:

| Input | Bound | Code |
|---|---|---|
| `psnr` raw RGBA plus a DDS or KTX2 | Each file capped at 1 GiB. The compared width and height must be 1..65536, and a level slice must lie inside the file. A DX10 header goes through `dds.parseHeader`; a KTX2 header through `ktx2.parseHeader`. A legacy fourCC file must be at least 128 bytes with header size 124 and a known fourCC (`legacyFormat`) before `payloadAtLevel` walks it. A dimension above `dds.max_dimension` (2^24) is `Unsupported`. A level past the header's mip count, or past `dds.levelsFromDimensions`, is `LevelOutOfRange`. No fuzz target calls this walk. | `tools/psnr.zig` |
| `raw-png`, `raw-bc7`, `raw-decode` | Each input capped at 1 GiB. `raw-bc7` width and height must be 1..65536. `raw-decode` takes 1..16777216 blocks. Outputs are truncated on open, with no identity check against the input. `raw-png` calls `png.decode`, so the high-ranked allocation applies. | `tools/raw-png.zig`, `tools/raw-bc7.zig`, `tools/raw-decode.zig` |
| `docs-check` | Walks a local tree. One markdown page is capped at 1 MiB. A module source opened to check a symbol span is capped at 4 MiB. | `tools/docs-check.zig` |

DDS and KTX2 writers in `src/dds.zig` and `src/ktx2.zig` emit bytes this process computed. They are not a second picture input of `bc7enc`. Their header parsers exist for tests and for `psnr`.

## Assets

Worth corrupting or exhausting, and nothing else was found in the tree:

- The user's source image. The alias check exists so a run cannot replace it with a container.
- The outputs (container, unpacked PNG, report, CSV). Their integrity is the run's result. The CSV lock is the only control against two runs sharing one log.
- CPU, memory, and disk of the machine the user ran the command on. A header whose pixel count the `IDAT` can hold spends the memory on the RGBA8 buffer before any row is inflated. One the `IDAT` cannot hold is `InvalidData` and allocates nothing. The scanline buffers are a much smaller second cost when the picture is accepted.
- The release archives and the version string baked in from `build.zig.zon`. There is no signing key in this repository.

No password, token, key, or tenant record is read or stored by `src/`.

## Controls on the file boundary

These are the controls the high and low rows rely on. Each one is present in the code cited.

- PNG: signature, chunk CRC, chunk type, critical-chunk rejection, dimension cap, and a pixel count of at most 16384 times the `IDAT` length (`src/png.zig`). Inflated length is checked against `expectedRawSize` one scanline at a time; that size is not allocated. Ancillary chunks, including colour profiles and text, are skipped and not interpreted.
- Containers the tool writes: dimensions and level chain checked before a byte is written (`dds.validateChain`, and the same rules in `src/ktx2.zig`).
- Alias refusal on the open descriptors (device and inode on Linux; inode only elsewhere; resolved paths when an inode is 0, case-insensitively on Windows), truncation only afterwards, and only for a regular file so a FIFO is not resized (`src/tool.zig`).
- Thread-count caps so `--threads` cannot spawn an unbounded number of workers.

Not controls, and not claimed here: a sandbox, a memory quota on a picture the `IDAT` can hold, or safety checks inside the bc7e kernels of a `ReleaseSafe` build. `fuzzEncode` in `src/bc7e.zig` compares one block from those kernels with the checked encoder; that is not a substitute for the checks. Nothing fuzzes the legacy fourCC walk in `tools/psnr.zig`. The fuzz targets that do exist are named in the medium row.

## Not recorded yet

Per-boundary STRIDE rows beyond the ranking above, business-logic abuse cases, and the path from a report to a shipped fix. The entry points above were checked against the code on the date at the top; those three sections are still unwritten.
