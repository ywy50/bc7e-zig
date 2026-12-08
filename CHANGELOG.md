# Changelog

Notable changes to bc7enc are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Each section matches
a release tag, and its version is the one `build.zig.zon` declares, which
`bc7enc --version` reports.

Releases are tag-driven, and [docs/cookbook/releasing.md](docs/cookbook/releasing.md)
is the procedure.

## [Unreleased]

## [0.2.0] - 2026-12-08

### Changed

- RDO searches use the corrected distortion scale and smoothness scores.
  Encodes that enable RDO can produce different block bytes. Rewrite statistics
  count BC3 and BC5 components separately and handle passes with no candidates.
- Sweeps encode each image once and reuse its base blocks across all lambda
  values. Sweep CSV headers escape control bytes and names that spreadsheets
  could interpret as formulas.
- BC7 batches avoid repeated table checks. The PNG reader, container
  verification and deflate size measurement use less peak memory.

### Fixed

- BC4 and BC5 reports measure the selected source channels, including a
  supplied alpha mask when selected. BC1 RGB reports omit alpha measurements.
- PNG, DDS and KTX2 readers reject malformed sizes, streams and layouts before
  using them. The CLI checks input sizes before allocating for regular files.
- Concurrent writes to a regular report, sweep CSV or unpacked PNG serialize
  when file locks are available. Container publication checks file aliases and
  preserves destinations created concurrently. The CLI supports write-only
  output files and reports write failures on stdout.
- Benchmark and RDO measurement scripts reject stale outputs and incomplete
  results. Archive checks detect version, timestamp and packaging failures.

## [0.1.0] - 2026-12-07

### Added

- `zig build changelog-check` validates CHANGELOG.md against build.zig.zon and
  the versioning rules in the CLI contract: the first section is `Unreleased`,
  every other is a dated `## [X.Y.Z]` section in descending order, subsections
  are the six Keep a Changelog labels, the zon version is the newest section
  once a release exists, and while the version is 0 a patch section adds
  nothing and removes nothing because both raise MINOR. CI and the release job
  run it before a tag's section becomes the release notes.
- A release now carries one `checksums.txt` beside the per-archive `.sha256`
  files, written by `tools/dist.sh` after every build and uploaded by the
  workflow. The README's install verifies that single file. It also carries
  `sbom.json`: a CycloneDX document naming the tool, the upstream project at
  its pinned commit and the Zig compiler, with no timestamp so it is
  reproducible.
- The release workflow refuses a tag that is not newer than the newest
  published release, since a published release cannot be replaced and
  `releases/latest` is what consumers resolve. Its four jobs now pin
  `LC_ALL`/`TZ` and keep the implicit token out of the environment.
- The release procedure gained "Rolling back a published release" and
  "Supported versions", and records that `git tag -s` is the stronger choice
  where a signing key exists.

### Changed

- **`--report -` and `--csv -` leave stdout as that document.** The `wrote`
  line and the alpha status line go to stderr for those runs. They used to
  follow the report or the row on stdout, so a pipe was not the document the
  report contract shows. A run that does not send either to `-` still prints
  those lines on stdout.
- **`--sweep` honours `--bc1-approx`.** The approximation's tables are built
  before the sweep encodes. They were not, so a BC1 or BC3 sweep row used the
  ideal tables and its rate and PSNR disagreed with one run of the same
  options. `ideal` is unchanged.
- **A `.ktx2` output name is recognised in any case.** `texture.KTX2` selects
  KTX2. The check used to require the lowercase suffix, so that name was
  written as DDS. `.ktx` is still DDS, because that extension means KTX1.

- **The exit code now says which kind of failure it was.** 3 is an input that
  cannot be read, 4 one that cannot be decoded, 5 an output that cannot be
  written; all three were 1. 0, 2 and 1 for everything else are unchanged.
- **`--version` prints the version and nothing else**: `0.1.0`, where it
  printed `bc7enc 0.1.0`.
- Release binaries are built for five systems instead of two, cross-compiled
  by `tools/dist.sh` (which replaces `tools/linux-dist.sh`): Linux x86-64 and
  ARM64, Windows x86-64, macOS x86-64 and ARM64, each with a `.sha256`. Linux
  binaries are static PIE. Archive bytes do not depend on the clock, the
  umask, or directory order: member times follow `SOURCE_DATE_EPOCH` or the
  epoch, modes are fixed, names are sorted, and the archive is ustar plus
  `gzip -n`, or `zip -X`. Two builds of one tree hash the same. The release
  workflow publishes only after `tools/verify-archive.sh` has run each
  archive on its own system.
- **A `--sweep` listing's BOM is not part of the first path, and a picture
  name that would split a CSV column is quoted.** A leading UTF-8 or UTF-16
  BOM is the file's encoding. It used to be the first bytes of the first
  path, so a listing saved as Unicode did not open. A basename containing a
  comma, a quote, or a line break is one quoted field, with an internal quote
  doubled. A name without those characters is still unquoted, the shape the
  report contract shows.
- **`ert.applyLevel` no longer confuses a rejected block with a bad setting.**
  On one thread, a block the scorer rejects used to return `error.InvalidBlock`.
  The blocks already rewritten stay, the rest of that range keeps the old
  bytes, and the call succeeds, as a threaded level already did. A non-finite
  or negative lambda, a non-positive RMS ratio, a negative smooth-block
  deviation, or a custom smooth scale that is non-finite or negative is still
  `error.InvalidBlock`, checked before any range starts. A threaded level used
  to swallow that refusal and report success after writing nothing.
- A `ReleaseSafe` build compiles the BC7 encoder's loops without safety checks,
  which were costing them a quarter of their speed; everything that reads a
  file or an argument keeps them.

- bc7e is 3.7 times faster on one thread and on 32 at the slowest preset, with
  the same bytes: 455 s to 122 s and 24.0 s to 6.5 s on an 8192x8192 picture,
  which puts one thread level with the original's AVX2 build. Its texel loops
  run as 16-lane vectors that keep the scalar order of every float operation,
  sixteen partitions are scored per pass, an endpoint pair or a selector set a
  cell has already tried is skipped, and workers take blocks in chunks from a
  shared counter instead of one fixed slice each.
- On Windows the tool resolves relative paths through the current directory
  opened again by its absolute path; under Wine a relative open through the
  inherited handle failed, so `bc7enc texture.png` could not read its input.
- `vendor/bc7enc_rdo/` no longer carries ten files of ISPC build output that
  the pinned commit does not contain, and `tools/build-reference.sh` no longer
  reads a generated header from there.
- On x86-64 the encoder is also compiled for x86-64-v2 and x86-64-v3 and picks
  the best the CPU supports on its first call, so a binary built for any
  x86-64 runs as fast as one built for the machine. `bc7e.kernelName` says
  which. `bc7e.Params`, `OpaqueSettings` and `AlphaSettings` are now
  `extern struct`.
- The ultrafast preset on 32 threads took 1.78 s for the same picture and now
  takes 0.14 s: every block took a spin lock to check that the tables were
  built. The scalar BC7 encoder and rgbcx had the same check.
- `--mips` on that picture took 16.0 s and now takes 4.6 s with an identical
  file: the sRGB conversion is a table, and `image.generateMipsThreaded` splits
  a level's rows over the thread count.

### Fixed

- Windows opens output files with the access needed for file identity and
  type checks. It verifies staged DDS and KTX2 output through a readable
  handle before atomically publishing it.
- The changelog checker rejects malformed release versions and dates that do
  not exist on the calendar. The release checksum manifest covers only the
  targets built by the current `tools/dist.sh` invocation.
- **The BC7 comparison harness builds again.** `raw-bc7` referred to two
  variables removed when it moved to the shared block layout, so
  `tools/compare.sh` and the benchmark stopped before their first case.
  `zig build test` now compiles `raw-bc7`, `raw-decode` and `raw-png`, so a
  harness that no longer builds fails the suite.
- A PNG whose header names more pixels than its `IDAT` can expand to is
  `InvalidData`, and the RGBA buffer is not allocated. The reader allows
  16384 texels per `IDAT` byte, twice the densest row it turns into RGBA, so
  a few-dozen-byte file can no longer ask for a 2^24 by 2^24 picture. A
  picture the `IDAT` can hold is unchanged, including one that does not fit
  memory (`OutOfMemory`). The PNG contract's error table records the row.
- On Windows, an encode onto a FAT or exFAT volume is no longer refused as
  writing over its own input. Those filesystems report inode 0 for every file,
  and the alias check treated that as one file. An inode of 0 is not an
  identity. A path whose name is a reserved device (`CON`, `NUL`, `AUX`,
  `PRN`, `COM1`–`COM9`, `LPT1`–`LPT9`, with an extension or not) is refused
  before it is opened, instead of reading the console or writing the
  container to the device.

### Added

- `zig build test -Dtest-filter=name` runs only the tests whose names contain
  that substring, and `zig build fmt` is the formatter check CI runs.

- `tools/corpus-compare.sh` compares the tool with the original over 23
  pictures — photographs, flat colour, gradients, noise, cut-out and smooth
  alpha, sizes that are not a multiple of four, pictures that are not square,
  and 1 to 8 texels a side — at every preset and with RDO, and
  `tools/decode-outside.py` decodes what the tool wrote with an unrelated
  software decoder and on the graphics card. On four Kodak photographs and the
  generated pictures, all 322 encodes and all 23 RDO encodes equal the
  original's bytes, three BC7 decoders agree on every texel, and `ktx validate`
  accepts all 46 KTX2 files. What was and was not verified is in
  `docs/reports/2026-11-17-verification.md`.

- `tools/export-public.sh` writes the committed tree without `vendor/` and
  checks it stands alone; `tools/fetch-upstream.sh` fetches the original at
  the pinned commit where it is absent. An exported tree fetched it, built it,
  matched its bytes and regenerated identical fixtures.
- A fuzz target for the PNG reader repairs chunk checksums so mutations reach
  the parser; `zig build test-lib --fuzz` drives it with coverage feedback
  (30 million inputs, no failure), and a seeded sweep of 20,000 inputs drives
  it on every test run. The step builds with LLVM, without which Zig's fuzzer
  has no coverage to read.
- The toolchain pin is Zig 0.17.1.
- `tools/decode-outside.py --level N` decodes any mip level, and
  `tools/corpus-compare.sh` checks every level of each picture's chain on the
  graphics card.

- `docs/contracts/cli.md` states how another program calls the tool: the exit
  codes, `--version`, the stable shape of `--report`, what counts as a breaking
  change and how the version number shows it.

- A golden test pins bc7e's bytes on a second, generated picture: fourteen
  SHA-256 digests at four worker counts through every kernel, and the squared
  error of each decode. `tools/determinism-check.sh` runs the suite built for
  each x86-64 level and for ARM64 under qemu.
- `tools/bench-presets.sh` times the seven presets on a picture and prints the
  closeness of each.

### Added

- `tools/psnr-checks.sh` now requires the tool's `--report` and `psnr` to agree
  on every finite PSNR the fixture produces — g, b, a, rgb and rgba to three
  decimals. They are independent implementations: the report measures the
  picture it encoded, `psnr` decodes the container the tool wrote. Renaming the
  channel in one pairing makes the check fail, so the agreement is enforced
  rather than observed once.

- `tools/consumer-check.sh` treats the published package as a dependency: a
  second project's `build.zig.zon` depends on the `.paths` copy by path,
  imports `bc7enc` as a module, encodes a block, decodes it with the library's
  own decoder and prints the bytes. This is the distribution check the ninth
  audit asked for — the package contents and an external consumer, not the
  checkout — and it needs nothing but Zig.

- Seven *combination* fixtures for the scalar encoder, the ninth audit's
  remaining coverage limit: two settings that reach the same code path, where
  either alone would not show the interaction — reduced entropy at uber 2,
  reduced entropy with the filterbank back on, forced selectors on the mode 5
  alpha path, the mode 1 p-bit bias at uber 2, quantised mode 6 endpoints with
  a mode 6 error weight, modes 1 and 6 without least squares, and forced alpha
  through mode 7. All seven match the reference. Generating the mode 5 case with
  selector values above 3 segfaulted the upstream probe, which makes the
  contract's precondition concrete: a forced selector must be below the
  encoding mode's count, so that fixture forces 0..3.

- Seven scalar BC7 fixtures pin the parameter fields nothing covered before:
  the four per-mode error weights, `pbit1_weight`,
  `low_frequency_partition_weight` and an asymmetric `weights` vector. Each
  byte sequence differs from the unweighted run, so a port that ignored a field
  would fail; `tools/bc7enc-encode-probe.cpp` gained the configs and
  `tools/make-bc7enc-fixtures.sh` the lines that regenerate them. The encoder
  matched all seven on the first run.
- Five allocation-failure cases join the suite: `ert.applyLevel` at the
  threading threshold, `bc7e.compressBlocksThreaded`, `image.generateMips`,
  `png.decode` and `png.encode` each run once per allocation with that
  allocation failing, so an error path that leaks or traps now fails a test.
  The library contract's error table says which calls are covered and notes that
  the PNG writer reports the failure through its writer as `error.WriteFailed`.

- `tools/compare-readers.sh` reads all six formats back from KTX2 files that
  libktx wrote with `ktx create --raw`, and requires the measurement to equal
  the DDS holding the same blocks. Those files carry a key/value block the tool
  never writes, so the check covers the reader's key/value path, its DFD
  comparison and its 8-byte level-offset rule against another writer.
- The six stride-taking entry points upstream has — `encode_bc4`, `encode_bc4_hq`,
  `encode_bc5`, `encode_bc5_hq`, `unpack_bc4` and `unpack_bc5` — now have
  equivalents: `encodeBc4Strided`, `encodeBc4HqStrided`, `encodeBc5Strided`,
  `encodeBc5HqStrided`, `decode.decodeBc4Strided` and
  `decode.decodeBc5Strided`. They take a slice, so a stride or channel the
  buffer cannot hold is refused instead of read or written past, and their bytes
  equal the packed entry point's at every stride the tests cover.
- `image.extractBlock` and `image.blockTexels` expose the padded, block-major
  texels the encoders and the RDO pass both read, with the edge repetition the
  tool used privately; the composition the library contract documents now names
  them.
- `tools/package-check.sh` copies exactly `build.zig.zon`'s `.paths` into an
  empty directory and runs the two commands the README gives a consumer there.
- Decision 0007 records that the RDO primitives plus a written composition are
  parity, not a port of `rdo_bc_encoder`'s C++ result object, and the library
  contract gains the step-by-step composition, including the one buffer the
  caller must copy before the in-place pass.

### Added

- `tools/fuzz-inputs.sh` mutates a valid PNG, DDS and KTX2 with one to four
  random bytes per round and runs the built binaries on them, which reaches the
  tool's own file path — open, read, decode, identity checks, output creation —
  that the in-process mutation tests in `png.zig` and `ktx2.zig` cannot. A round
  passes on exit 0, 1 or 2 and no trap. 360 mutations across the three inputs
  found nothing; pointing the driver at a stub that exits 5 and prints `panic`
  makes it report every round. Four built shapes follow the random rounds —
  dimensions at the reader's bound, no image data, a chunk longer than the file
  and a file cut in half — since byte flips rarely produce them; the tool
  refuses all four with a named message and no large allocation.
- `psnr-checks.sh` gained the same treatment: seven hostile vectors (a bad
  format with a bad channel, a level past the chain, a bad approximation, zero
  dimensions, a width past the bound, a bare invocation, a `%` and `%s%n`)
  each required to exit 0, 1 or 2 with no trap. A 220-run random sweep of that
  parser found no panic first, and the block is checked against a stub that
  exits 4 with `panic` to prove the assertion fires.
- `cli-checks.sh` gained twelve hostile argument vectors — combinations of bad
  options, a `%s%n` in a value, a sweep of a missing listing — and asserts each
  exits 0, 1 or 2 and prints no trap. A 220-run random sweep found no panic
  first; the fixed vectors are the part worth keeping, and they are checked
  against a stub that exits 3 to prove the assertion fires. A bare run in that
  sweep wrote its container beside the source, which is the documented default
  and was cleaned up.

### Fixed

- Exit 2 prints the usage on stdout when the clash is found after parsing —
  two arguments naming the same file — and when `--unpack-level` is past the
  chain. Those paths used to exit 2 with only the reason on stderr. A closed
  stdout still exits 2. `--help` says the `-o` default is `INPUT.ktx2` when
  `--format` is ktx2, and that `--sweep` refuses `--unpack` and a positional
  PNG as well as `-o`, `--mips` and `--csv`.
- The milliseconds on the `wrote` line are the encode and the container
  write. Unpack, `--report` and `--csv` are timed after that. They were
  included, so a report made a fast encode look slow. The text of the line
  is not part of the command-line contract; the clock's extent is.
- `psnr` caps every score at 99 dB, the figure it already prints for a
  perfect match. One code of error across 512×512 RGB is about 107 dB
  uncapped and used to rank above an exact one. A score the formula already
  puts under 99 dB is unchanged. `--report` still prints `inf` for a zero
  MSE and the uncapped formula otherwise, so the two agree below 99 dB and
  differ above it.
- The BC7 mode histogram saturates a mode's count at the `u32` maximum
  instead of trapping when that mode fills 2^32 blocks. Below that the
  counts are unchanged.
- `image.blockTexels` and `tool.encodeLevel` return `error.LengthMismatch`
  when the block grid does not fit in `usize`, including a dimension for
  which `width + 3` overflows, instead of trapping. `extractBlock` on an
  empty image returns zeros, and a block coordinate past the image clamps
  to the edge.
- A DDS top level that does not fit the 32-bit pitch is refused before any
  encode, as `bc7enc: cannot write <path>: LevelTooLarge`, exit 5, and no
  file is created. That failure used to exit 1 with the bare error name
  after the encode.
- A failed `stat` of an output is `cannot write` for that path, exit 5.
  Treating the failure as "not a regular file" skipped truncation and left
  the previous file's tail in place.
- The notice when `--csv` cannot take an exclusive lock is `bc7enc: warning:
  cannot lock ...`. It was printed without `warning:`, so it did not match
  the warning shape the command-line contract requires.
- `--flip-y` and `--alpha-from` had no comparison with the reference at all,
  although both change the payload upstream emits — the flip by reversing rows
  before the encode, the mask by pasting a green channel into alpha. Four cases
  now compare `-y` for BC1, BC3 and BC7 and `-aFILE` for BC3; all pass, and
  dropping the flag from one side makes its case differ by 4,838 bytes. The
  mask is generated by the harness, so no fixture is added; upstream reads a
  copy because its argument handling can overwrite the name it is given.
- `--bc1-approx` reached no plain-encode comparison: `compare-rdo.sh` covered
  it through the RDO path only, while the tables it selects change ordinary BC1
  and BC3 bytes (checked: ideal, nvidia, amd and ideal_round4 all differ on the
  fixture). Four cases now compare `-n`, `-m`, `-r` and `-3 -n` against the
  reference; all pass.
- `tools/compare-bc45.sh` compared only option variants — every case passed
  `-h6`, `-h8`, `-hl` or `-hr9` — so the default path of all four rgbcx formats
  had no CLI comparison against the reference. Four cases now do: a plain
  `-3`, `-4` and `-5`, and a `-1` against `--pixel-format bc1` with the two
  flags that reproduce upstream's defaults. All fourteen pass, which also pins
  the identity the README states for those flags.
- The README introduced `--bc1-3color` and `--bc1-transparent-black` without
  saying that upstream's tool turns both on by default, so a bare
  `--pixel-format bc1` differs from a bare upstream `-1` and the option
  paragraph gave no way to tell. It now says they are off here and that adding
  both reproduces upstream's default run — verified byte for byte against the
  reference, whose BC1 output in that comparison carries a legacy 128-byte
  header rather than the DX10 one this tool writes.
- The help and tuning page now state how upstream's scalar effort is derived:
  `m_uber_level = min(4, -u)`, so `-C -u0` is `--bc7-encoder scalar
  --scalar-uber 0` here and `-C -u6` is the default 4. The identity was
  checked against the reference binary byte for byte at 0, 2, 4 and 6; the
  port's separate controls are the documented difference.
- The README promised a build-provenance attestation for every release, but the
  workflow only attests on a public repository — GitHub does not offer it on a
  private one, and this tree is private. The sentence now says where it applies.
  The release procedure's check list also gains the two package checks that CI
  runs, so a releaser runs what CI runs.
- The CI workflow never ran the two checks that guard the ninth audit's F01: the
  `test` job now builds and tests the whitelisted package tree and consumes it
  from a second project, and `differential-bc7e` runs the reader-interop check
  next to the container writer check. Both workflow files were parsed with a
  YAML reader to confirm the edit, since no job can start to prove it.
- `--alpha-from` printed `alpha: … covered WxH` even when the mask could not
  change the bytes. The tool warns in that case. BC3 and BC7 store alpha, BC1
  only with `--bc1-3color` or `--bc1-transparent-black`, and BC4 or BC5 only
  when a chosen channel is alpha (`--bc4-channel 3`, or either
  `--bc5-channels` value is 3) — those runs stay quiet, because that channel
  is what the encoder reads. A plain BC1 run, and a BC4 or BC5 run whose
  channel is not alpha, warn. The warning used to fire for every BC4 and BC5
  run, including the ones the mask changes. The tuning page states the same
  rule.
- `--bc4-channel` or `--bc5-channels` combined with `--rdo-lambda` silently lost
  quality on the stored channel: the pass scores BC4 on red and BC5 on red and
  green whatever the base encoder held, which is upstream's split. On the
  committed fixture `--bc4-channel 2` alone stores blue exactly (99 dB against
  that channel) and measures 15.6 dB at lambda 1. The bytes stay upstream's, so
  the tool now warns on stderr and the tuning page says which knobs conflict;
  three harness cases pin the warning's presence and absence.
- `cli-checks.sh` pins the sweep's averaging: over a two-picture listing, every
  `avg_rate` and `avg_psnr` must be the mean of that row's per-picture figures.
  The arithmetic had no test — a row whose average was 0.5 off passes nothing
  now — and the script's `mixed` fixture path moved to the top so the case can
  use it under `set -u`.
- `cli-checks.sh` now pins the report's channel masking: BC4's `g` and `rgb`
  rows and BC5's `b` row must be `-`, while BC4's `r`, BC5's `g` and BC7's `g`
  must be numbers. A future change that started measuring decoded zeros again
  would fail here.
- `report.zig`'s header said SSIM is "not ported yet", which reads as missing
  work; the original compiles it out with `COMPUTE_SSIM (0)`, and the decision
  not to port it is settled.
- `--report` and `--csv` measured channels a format does not carry. A BC4
  report showed `g` and `b` max errors of 255 and 128 and an `rgb` PSNR of
  10.4 dB on a fine encode, because those rows compare the source against
  decoded zeros; `psnr` already refuses that comparison. The report now prints
  `-` for a channel the format lacks and for a pooled row that includes one,
  quotes one `psnr per bit` figure labelled with the channels it covers, and the
  CSV and sweep quote the pooled figure over carried channels — so a BC4 row is
  65.0 dB rather than 10.4. The report contract states the rule and why it
  departs from the original's four-row output.
- The tool-and-containers guard now carries the rule the last three fixes
  enforced but nothing stated: a failure names the file it is about and prints
  one `bc7enc: …` or `psnr: …` line, including the sweep listing's pictures, the
  alpha mask, a length mismatch with both lengths, and `--version`/`--help`
  failing to write. The guard also binds `tools/psnr.zig` and lists
  `psnr-checks.sh` among the checks to run.
- `psnr` reported a wrong-length file as "input length does not match W*H*4" or
  "block length does not match the image size", naming neither file nor either
  length. Two files are on its command line, so the message could not say which
  was wrong; it now prints the path, the length it has and the length it needs.
  Two harness cases pin both.
- `--version` and `--help` with a stdout that cannot be written printed Zig's
  own `error: WriteFailed` line, because the early path returned the error to
  `main` instead of the tool's reporter. Both now print `bc7enc: WriteFailed`
  and exit 1 like every other failure, and `cli-checks.sh` checks them with
  stdout closed.
- A file that could not be decoded printed the bare error name — `bc7enc:
  NotPng` — while the README promised the message names the path. It now prints
  `bc7enc: cannot decode <path>: NotPng`, and the same for a picture in a
  `--sweep` listing and for the `--alpha-from` mask. `cli-checks.sh` gained
  cases for a corrupt picture, an input that is a directory, an output that is a
  directory, an unpack path that is a directory, and a symlink loop, so the
  filesystem error paths are covered rather than merely observed.
- `ert.Settings.threads` said the base encoders' four-times-the-CPU cap applies
  to the RDO pass; it does not — the pass caps at 128, upstream's own clamp,
  because the chunk count sets the bytes. The comment also contradicted the
  contract and the tuning table, both of which already had it right.
- `compressBlocksThreaded`'s doc comment was glued to `workerCount` in `bc7e.zig`
  and `bc7enc.zig`, the same merge the tool's helper had, so neither function
  documented what it does.
- Three counts and figures the README carried were stale. The scalar encoder's
  reference basis is 54 configurations over 26,656 blocks, not 40 over 19,488;
  the ERT basis is *eight* base encodings two settings each plus the BC5
  lookback case, which is the 17 fixtures and 8,704 blocks the sentence already
  claimed; and reduced entropy saves 1.83% under zlib level 9 at a cost of
  3.26 dB RGB PSNR on the 128x64 fixture, not 3.32% and 2.46 dB.
  `tools/measure-reduced-entropy.sh` prints the current pair, and the testing
  page's scalar row lists what the 54 configurations cover.
- The speed claims quoted one all-core figure as if it were stable. Three runs
  of `tools/bench.sh` on the same machine give single-thread times that repeat
  within 1% but all-core times that swing by up to 20% — 150, 185 and 161 ms for
  the port at preset 6 — so the ratio against AVX2 is a range, about 1.5-2.2x,
  not the 1.8x point the README and decision 0006 stated. Both now say the
  range, the benchmark report records the three runs, and the cookbook says
  which column carries a ratio.
- A page could cite a function that no longer exists — `ert.applyLevelZ` would
  have passed every check — because nothing tied a `module.symbol` code span to
  the module's declarations. `zig build docs-check` now fails when a span names
  a symbol its module does not declare, skipping file names, calls with
  arguments and modules the checker does not know; the checker's own cases pin
  the accepted and rejected forms.
- Three reports were listed twice in the docs catalog, each time with a
  different description, so neither row could be trusted; `INDEX.md` listed the
  same three twice as well. `zig build docs-check` now rejects a page listed
  twice in the catalog or twice in its folder's index, which is how the second
  set of duplicates was found, and the checker's own cases pin both.
- `zig build test` failed in a tree holding only the published package: `tools/`
  is outside `.paths`, but the test step depended on a test artifact rooted at
  `tools/psnr.zig`. Every tools-rooted target is now registered only when
  `tools/` exists, so a package tree runs the library and tool tests and a
  checkout also runs the harness's nine.
- The tool's `--csv FILE` append raced: two runs could both read the file's
  size and both write their row at it, so one row was lost. The size and the
  write are now one critical section under an exclusive lock, with a warning
  where the filesystem cannot lock; `tools/cli-checks.sh` runs four concurrent
  encodes and checks that every row survives.
- An empty `--sweep` listing printed the bare error name, which does not say
  which file the sweep read; it now names the listing and exits 4, and the
  harness covers an empty listing and a CRLF one. The report contract also
  stops describing the CSV row as a bare positional write: that sentence
  survived the change that put the size and the row under one lock.
- Documentation corrected where a review found it stale: decision 0006 no longer
  says parallel RDO needs the original, the review prompt no longer lists
  sequential ERT as out of scope, the CLI inventory gains upstream's `-6` row,
  and `src/root.zig` no longer calls a 65536x65536 image "2^32 blocks" when it
  is 2^28 blocks and a 2^32-byte payload.
- The KTX2 reader trusted the key/value and supercompression fields it skipped:
  a key/value block could sit on top of the level index or past the end of the
  file, and supercompression global data was accepted under scheme 0. Both are
  now checked, and the DFD must describe the format `vkFormat` names — its
  length, colour model, block dimensions, block size and sample count — instead
  of only carrying a matching `totalSize`.
- The DDS reader trusted the rest of the header vocabulary it read around: it
  now requires the pixel format's own `dwSize` to be 32, refuses a DX10 cube-map
  `miscFlag`, and requires `dwPitchOrLinearSize` to be the first level's byte
  count rather than any value.
- `psnr` bounded a KTX2 level offset against the file but not against the
  metadata in front of it, so a crafted index could point a measurement at the
  header, and it accepted an offset the KTX2 spec would not. The payload must
  now start after the level index, DFD and key/value block, on the 8-byte
  boundary the spec gives a level.

### Added

- A CI matrix job runs the formatter check, the docs check, the suite in Debug
  and `ReleaseSafe` and the built binary's `--version` and `--help` on
  `windows-latest` and `macos-latest`, so the suite executes on the release
  targets instead of only cross-compiling for them.
- The Windows suite is also runnable without a Windows machine:
  `zig build test -Dtarget=x86_64-windows` executes the test binaries under Wine
  and passes 129/129 in `ReleaseSafe`, the first non-Linux execution of the
  suite. The macOS binaries compile for `aarch64-macos` and need a real runner
  to execute.

### Added

- Four PNG fixtures close the gaps a review of the reader found: 2-bit grey and
  2-bit palette (the only bit depth no fixture used), an indexed `tRNS` shorter
  than `PLTE` so the opaque tail of the table is exercised, and an Adam7 file
  whose pass rows use Sub, Up, Average and Paeth rather than only filter 0. The
  generator's interlaced path now honours a filter list and resets the previous
  row per pass; ImageMagick confirms each new expected buffer, and
  `compare-png.sh` covers 33 files.

### Fixed

- The PNG reader accepted a file whose compressed data continued past the zlib
  stream: a second stream, or bytes after the footer, decoded as if the chunks
  ended where the stream did. The reader now requires the stream to end exactly
  at the end of the `IDAT` contents, and a test inserts a chunk that would have
  been ignored. A legal image too large to fit memory is `OutOfMemory` rather
  than `InvalidData`; the contract's error table gains that row, the palette-index
  rejection it was missing, and a note that `TruncatedData` is defensive.
- The module header claimed the writer emits one IDAT; it emits consecutive
  chunks of at most 1 MiB, as the contract says.

### Added

- The report prints the original's `psnr per bit` figure — `psnr / bits per
  texel * 10000` — for the pooled RGB and RGBA values, the one number the
  original's measurement output had that this report did not.

### Fixed

- `--csv -` created a file literally named `-` while `--report -` and
  `--sweep` wrote to stdout. All three now treat `-` as stdout, so a reader
  piping the row does not find a stray file in the working directory.
- `--sweep` silently ignored `-o`, `--mips` and `--csv`: a user who passed one of
  them expected a container, mip levels or a per-run row file and got none. Each
  is now refused (`SweepWritesNoContainer`, `SweepTakesNoMips`,
  `SweepTakesNoCsv`), the help text says so, and the sweep contract lists the
  options that do apply.
- The tool-and-containers guard and the step 6 handoff still said the RDO pass
  stays sequential. The guard is corrected; the handoff keeps its record and
  gains a superseded-by line, so the dated evidence is not rewritten but no
  reader takes it as current.
- `ert.applyLevel` refused a payload only when its *block count* passed
  `2^31 - 1`, but the pass casts byte offsets to `int`, so a payload between
  2 GiB and 32 GiB still trapped in a checked build despite the contract
  promising it cannot. The bound is now the payload's byte length, which is what
  the offsets are measured in, and the contract says so.
- The ERT contract now lists the three arguments the port refuses where upstream
  built with `NDEBUG` accepts them — `num_comps` of zero, a zero-area block grid
  and a stride or lookback past `INT_MAX` — so a library caller reading "false
  means an argument was out of range" knows which ones.
- The contract now states one more defined choice where upstream is undefined: a
  BC7 mode 3 cell packed as one colour, or through the average-colour path,
  keeps zero p-bits, because those packers never write the field and upstream
  reads it uninitialised. A full review of `bc7e.zig` found the undocumented
  divergence; the encoder-format contract and the guards page record it, and the
  port's output stays deterministic.

- The measurement writers could destroy files the run was using: a `--report`
  naming the alpha mask replaced it with the report text, a `--csv` naming the
  unpacked PNG appended a row after its `IEND`, and a `--sweep` output naming a
  listed picture overwrote the picture. All outputs now go through one role
  check — every writer's filesystem identity is compared against every file the
  run has opened (input, mask, container, unpacked PNG, and the other
  measurement outputs) — and every measurement writer is opened and checked
  before anything is written, so a refusal leaves existing files byte-identical.
  The new names are `ReportIsAlpha`, `CsvIsUnpack`, `CsvIsAlpha`, `ReportIsCsv`,
  `SweepIsListing`, `SweepIsImage` and `SweepIsMask`; `cli-checks` keeps a
  byte-identical copy of each file a collision would have destroyed.
- A perceptual `--sweep` measured a different base encode from a single run at
  the same lambda: a positive lambda forces the BC7 base encoder to linear
  (upstream's rule, which the normal path applied and the sweep did not), so the
  sweep's rate and PSNR differed. The sweep now builds its parameters per
  lambda with the effective metric; a `cli-checks` case compares one sweep row
  against a single run's `--csv` row and requires them equal.
- `image.generateMips`, `flipVertically` and `applyAlphaFrom` computed
  `width * height` before comparing it with the buffer's length, so a directly
  built descriptor whose product wraps aborted on the overflow instead of
  returning the `LengthMismatch` they promise. The product is checked now, with
  a test for dimensions past `usize`'s range.
- A worker that found an undecodable block left the `errdefer` armed after the
  normal join, so the error return joined every thread a second time — undefined
  behaviour, since `Thread.join` consumes the handle. The join is now the only
  one.
- A chunk's undecodable block now stops that chunk where it is instead of
  failing the whole level: upstream ignores `reduce_entropy`'s return, keeps the
  blocks it rewrote, and reports success, and the port's error after other
  chunks had already rewritten their bytes was both a divergence and a
  half-modified level. Documented in the contract's Threads section, and a test
  now pins it: a 4096-block payload with one rejected block at the head of the
  third of four ranges succeeds, leaves that block and the rest of its range
  untouched, and still rewrites the fourth range.
- The RDO chunk count is capped at 128, upstream's own clamp, rather than at the
  base encoders' four times the CPU count. The chunk count decides the bytes, so
  a machine-dependent cap was wrong there; `--threads 64` now means 64 chunks as
  it does upstream, and a unit test pins the cap against the CPU count.

### Added

- CI's `differential-bc7e` job now pins KTX-Software 4.4.2 by SHA-256 alongside
  ISPC and runs `compare-containers.sh`, so the DDS and KTX2 writers are
  validated by the Khronos tool on every push. It also installs ImageMagick,
  which `compare-rdo.sh` uses for its generated image when it is present. Every
  byte-comparison harness now runs in CI; only the timing measurements
  (`measure-rdo.sh`, `bench.sh`) stay local.
- The decoders expose upstream's parameterised forms alongside the whole-texel
  conveniences: `decodeBc1Into` (upstream's `unpack_bc1` `set_alpha`),
  `decodeBc4Into` (its `unpack_bc4` writes one channel) and
  `decodeBc5Channels` (its `unpack_bc5` `chan0`/`chan1`). Each writes only the
  channels it was asked for and leaves the rest of the caller's buffer, which a
  composite over an existing image needs; tests check the untouched channels on
  every fixture block.
- The RDO split's fixtures now cover every format: a 256x256 source encoded by
  the reference at `OMP_NUM_THREADS=1` and at 4, for BC1, BC3, BC4 and BC5 as
  well as BC7, each reproduced byte for byte from the port's own base encode.
  Every pair differs, so the test distinguishes the sequential pass from the
  split one rather than passing on a non-discriminating case.
- `decode.decodeBc1Colors` is upstream's `unpack_bc1_block_colors`: a BC1
  block's four palette colours and its punch-through flag without the selectors,
  checked against the texel decode on every committed fixture block in all four
  variants. `decode.decodeBc3` returns its colour half's punch-through flag, as
  rgbcx's `unpack_bc3` does; it returned `void`.
- `--report FILE` writes the measurement the original tool prints after an
  encode, which was the last named coverage gap: per-channel max error, RMSE and
  PSNR, the pooled RGB and RGBA PSNR, the deflate size and bits per texel of
  level 0's payload, and the BC7 mode histogram. `FILE` may be `-` for stdout.
  It is computed after the container so a report failure cannot leave a
  half-written container, and a path that names another input or output is
  refused. `src/report.zig` is new code with worked-value tests;
  [`docs/contracts/report.md`](docs/contracts/report.md) owns what it claims —
  notably that the deflate figure is this port's zlib rather than miniz, and
  that the original's SSIM is not ported because its `test.cpp` ships with
  `#define COMPUTE_SSIM (0)`, so no released behaviour computes one.
- `--csv FILE` is the original's `-vFILE`: one `lambda,rate,psnr` row appended
  per run, positionally at the file's size, with the same rate and pooled RGB
  PSNR the report uses, so many runs accumulate into one log. Both the report
  and the row divide the rate by the **block-padded** texel count, as the
  original does, and the row's PSNR matches the original's exactly for the same
  encode; only the rate differs, by miniz's deflate against this port's.
- `--sweep LIST` is the original's `graph_mode`: it encodes every picture in a
  listing at the fifteen lambdas the original sweeps and writes its
  `graph5.csv` shape — mean rate and PSNR, then each picture's own — to
  `--report FILE` or stdout. The rate is this tool's zlib figure, so a sweep
  compares with this tool's reports rather than with the original's miniz
  number. It writes no container and refuses a positional input.
- The RDO pass is parallel, with upstream's chunking: above 4096 blocks and with
  more than one worker, a level is split into `Settings.threads` consecutive
  ranges whose match histories start empty, exactly as upstream's OpenMP loop
  does. `--rdo-sequential` is upstream's `-zt`, and `--threads` sets the count
  for the base encode and the pass, as upstream's OpenMP count does.
  `ert.Settings` gained `multithreading` (default on) and `threads`.
  **This changes output bytes**: above the threshold the RDO payload now depends
  on the thread count, which is upstream's behaviour and was previously a
  deliberate exclusion (decision 0006, reopened there). Two committed 256x256
  payloads — the reference at `OMP_NUM_THREADS=1` and at 4 — pin the port to
  upstream at both counts, and they differ from each other, so the test tells
  the two paths apart. `tools/compare-rdo.sh` and `tools/fuzz-compare.sh` now
  pass `--rdo-sequential` wherever they pass the reference `-zt`, so the mode
  being compared is stated rather than implied by a small level.
- A test drives ten parameter sets that enable a mode while switching off every
  sub-option that gates it — zero partition counts for modes 0/1/2/3/7, zero
  rotation and index masks for modes 4 and 5, zero and one refinement passes,
  the lowest uber level with and without the p-bit search, and a partition count
  past any mode's count — over an opaque and an alpha block. Every set encodes,
  through the mode 6 fallback where nothing else runs, and none traps. Upstream
  leaves the block uninitialised for the same sets.
- `tools/compare-containers.sh` also writes the two single-texel-axis shapes,
  1x64 and 64x1, where the chain is 7 levels long and the small axis never
  halves: 50 configurations, every `ktx validate` clean and every extracted
  level equal to the DDS. Neither shape revealed a defect; a 1x4096 BC1 chain
  also decodes in ImageMagick to the same bytes as this port's `--unpack` PNG.
- The committed BC1-BC5 decoder fixtures now include 128 seeded random blocks
  per format alongside the hand-made corner cases (134 BC1, 132 BC3, 134 BC4,
  68 BC5 blocks). The random half pins both endpoint orderings, every selector
  value and arbitrary endpoint pairs inside `zig build test`, which previously
  met those only through the reference-binary harness. The generator is
  deterministic: a re-run produces no diff.
- CI gained a `differential` job: it builds the reference without ISPC and runs
  the BC3/BC4/BC5, scalar-BC7, decoder and PNG comparisons on every push, so a
  change that alters those bytes fails CI instead of the first benchmark. The
  byte-exactness harnesses were previously local-only.
- `tools/build-reference.sh` takes `--no-bc7e`, which builds the BC1-BC5 and
  scalar-BC7 oracle with `g++` alone (no ISPC), and resolves a relative output
  directory against the caller's directory instead of the vendored one.
- `tools/compare-containers.sh` now covers both metrics and both parities:
  every format is written on an even 128x64 picture and a generated odd 13x9
  one, as linear data and with `--srgb`, and a single-level file is checked
  alongside the mip chains. It pins the declaration each metric implies —
  `VK_FORMAT_BC7_SRGB_BLOCK` rather than `..._UNORM_BLOCK`, DXGI 99 rather than
  98 — because `ktx validate` only checks that a file's own declaration is
  consistent, not that the writer chose the right one. Every configuration
  matches; the writers had no defect.
- `--alpha-from FILE.png` takes the source's alpha from FILE's green channel,
  pasted top-left over the area the two images share, which is upstream's `-a`;
  its status line reports the covered size, so a partial mask is visible. The
  library function is `image.applyAlphaFrom`. Upstream's `-a` takes its filename
  attached and, given `-a FILE` with a space, treats FILE as a second source
  image and can write over it; this option always takes a separate argument.
  Every format matches the reference with a full mask, a smaller odd mask, and
  a mask read as BC4's fourth channel.
- The four weights of the scalar encoder's reduced-entropy set can be turned
  off one at a time, matching upstream's `-zw`, `-zp`, `-zq` and `-zo`:
  `--reduced-weight-modes`, `--reduced-low-freq-partitions`,
  `--reduced-quant-mode6` and `--reduced-pbit1-weighting`, each `on|off` and
  each on by default. The library gains
  `bc7enc.reducedEntropyParamsPolicy(metric, ReducedEntropyPolicy)`;
  `reducedEntropyParams` is its all-on shorthand. `tools/fuzz-compare.sh`
  compares each toggle against the reference; all four match.
- The BC7 decoder sweep compares the fast and reference decoders texel for
  texel over its random blocks instead of only calling both, and asserts that
  all eight modes were reached.

### Changed

- `bc7enc --help`'s examples are now one runnable command per line with an
  annotation in a second column, the same shape as the option list, and every
  line fits 80 columns. The old block had bare commands, two of them wrapped
  onto a continuation line. A test pins the shape: every example starts with
  `bc7enc `, carries an annotation, and no help line runs past 80 columns.

### Fixed

- The comparison harnesses `raw-decode` and `raw-png` built their error
  messages in a 256-byte buffer, so a long input path fell back to a generic
  message that did not say which file failed — the same defect the tool itself
  had. Both stream their messages now and name the whole path; a 331-character
  path prints in full.
- `--help` and `--version` were honoured only as the first argument. Anywhere
  else the tool treated them as unknown options: it printed the whole usage on
  stdout and `bc7enc: UnknownOption` on stderr, then exited 2. Both are now
  recognised in any position and exit 0 with the message on stdout only, and a
  test pins that a flag's *value* is still a value (`-o --help` writes a file
  with that name). The version text now has one home, in `tool.printVersion`.
- [`docs/reviews/port-review.md`](docs/reviews/port-review.md), the prompt a
  fresh audit follows, linked `../AGENTS.md` as if it were the standing orders;
  from `docs/reviews/` that path is the docs taxonomy, so a reviewer reading
  "Read first" got the wrong file. The standing orders are `../../AGENTS.md`,
  and the guards page had the same mislabelled reference to "order 1".
- The review prompt's command list predated most of the harnesses: it ran two
  of the eight differential checks. It now runs the suite, the docs checker's
  own cases and every comparison, and its probe list gains the classes this
  session's audits found defects through — one module at a time against the
  pinned source, odd scoping in that source, side effects on an error path,
  argument bounds as well as byte bounds, terminal and document shape — and
  says which modules have already had that pass.
- `-o /dev/null` failed with `NonResizable`: the tool truncated every output
  with `setLength(0)`, which a character device cannot do. It now truncates only
  a regular file, so a device or FIFO receives the container, and `/dev/full`
  reports the write failure it actually has. `cli-checks.sh` covers
  `/dev/null`, a FIFO and `/dev/full`.
- A `--threads` value past the CPU count could spawn that many OS threads, up
  to the block count: a 4096x4096 encode with `--threads 10000` would try ten
  thousand spawns, and one mistyped argument could exhaust the machine. Both
  encoders and the tool's BC1-BC5 path now cap the worker count at four times
  the CPU count as well as at the block count, which cannot change the bytes.
  Upstream's tool clamps its own count to 128; the port's cap follows the
  machine instead. A test pins the rule and gives both encoders a million-thread
  request on 32 blocks.
- The fast BC7 decoder now zeroes the 16 texels before returning
  `error.InvalidBlock`, as `bc7decomp.cpp` does; the reference decoder still
  leaves the buffer untouched, as `bc7decomp_ref.cpp` does. The difference is
  upstream's and is now stated in the contract and pinned by a test.
- The BPTC mode table said mode 6 has no p-bits; it has one per endpoint, which
  both decoders fold into the endpoints.
- The BC3 section claimed its colour half decodes with the three-colour rule
  disabled. It does not: like rgbcx's `unpack_bc3`, a colour half with
  `colour0 <= colour1` takes the punch-through path. The page says so now, and
  its description of BC4's signed form was wrong in the same way.
- Four contract and tuning claims contradicted the code, none of them in the
  code:
  - the BC1 palette put the interpolants at entries 1 and 2 where they are 2
    and 3, which would have had a reader overwrite `colour1`;
  - the BC7 mode layout gave mode 5 an index-selection bit it does not have, so
    a mode-5 reader would have consumed one bit too many;
  - the invalid-block rule described a 15-zero-bit prefix and an out-of-range
    partition index; the only invalid BC7 block is one whose first byte is zero,
    and a partition field is always exactly as wide as the mode's count;
  - the decoder fixture's coverage credited mode 5 with index-selection values.

  The architecture page also said RDO always scores BC1 with the ideal decode
  where it follows `--bc1-approx`, and the tuning page named a `--metric` option
  that does not exist (`--perceptual` and `--linear` are the flags).
- The two contract pages that said "where this page and the code disagree, the
  code is wrong" now say a disagreement is a defect in one of them, because
  every claim this audit found wrong was on the page rather than in the code.
- The scalar BC7 fallback missed a mode switched off twice: mode 1 needs both
  its mask bit and a non-zero `max_partitions`, so `mode_mask = 1 << 1` with
  `max_partitions = 0` ran no opaque mode and wrote the default `opt_results` —
  a zeroed mode 0 block that decodes to black — instead of the documented mode
  6 fallback. The eligibility test now names the modes that can actually run,
  and a test compares the result with a mode-6-only encode.
- `force_selectors` is documented as a precondition with its range, and asserted
  in safe builds. A selector past the mode's count makes upstream read
  uninitialised stack, and the port indexed its 16-entry table with it, so a
  safe build panicked on an out-of-bounds index instead of saying why.
- The errors table's length rule was dimensionally wrong: it read
  `blocks.len * 16 != pixels.len * 4` where the rule is a partial block or a
  pixel count that is not one 16-texel block per 16 output bytes.
- The block-format contract had BC3's halves reversed: it said BC1 colour came
  first, where D3D, Khronos and rgbcx all store the BC4 alpha block in bytes
  0..7 and the colour block in 8..15, which is what the port does. A caller
  following the page would have written non-standard blocks. A test now pins
  the order against the encoder's own BC4 and BC1 halves. The same paragraph
  named three BC1 decodes and omitted `ideal_round4`, which the port has.
- The contract now records that the BC1, BC3, BC4 and BC5 encoders build the
  ideal tables themselves when nothing has been initialised. Upstream only
  asserts and would read zeroed tables in a release build; a test pins the
  port's behaviour.
- bc7e's mode 7 endpoint table is filled by a running minimum across the four
  p-bit pairs, as upstream declares `best` once per component, so an entry can
  carry an earlier pair's endpoints. The port reset it per pair, matching
  `bc7enc.cpp` rather than `bc7e.ispc`. A test pins the stale-entry property.
  Output on the committed fixtures and the 623-case sweep is unchanged, and 448
  encode runs comparing the two builds produced identical bytes, so the
  divergence is faithful correction rather than a measured quality change.
- bc7e's mode 4/5 alpha error term multiplies `be * be` by `weights[3]` in
  `u32`, as upstream's `int32_t * uint32_t` does, instead of widening to `u64`;
  a caller's weight of 2^31 or more scored differently from upstream.
- bc7e now keeps the documented promise that a parameter set enabling no mode
  falls back to mode 6, for opaque and alpha-bearing blocks. It previously
  wrote a zeroed mode 0 block, which decodes to black, where upstream leaves the
  block undefined.
- ERT's weighted squared error is computed in `u32` per term and per texel, as
  upstream's `uint32_t` arithmetic does, instead of exactly in `i64`. The two
  agree for every weight the CLI passes (all ones) but not for a library
  caller's large weights, where upstream wraps; the port now reproduces the
  wrap rather than returning a number upstream never produces.
- `Bc1Settings.allow_3color` and `transparent_black` default to `true`, which is
  upstream's `rdo_bc_params` default, so a library call with `.{}` scores
  punch-through BC1 blocks the way the original does. The tool passes its own
  values, so no CLI output changes.
- `ert.applyLevel` refuses a block payload past `2^31 - 1` blocks as
  `TooManyBlocks`: the pass addresses blocks with the `int` upstream uses, and
  the cast trapped in a checked build where upstream's plain cast does not.
- A completed encode no longer exits 1 when its output path is longer than the
  fixed status buffer: the container and unpack status lines are formatted
  through the arena, so a valid long path reports success. Error messages use a
  streaming writer as well, so a long path is printed whole instead of being
  truncated.
- `image.generateMips` rejects an image with a zero dimension as `EmptyImage`
  instead of sampling the empty source; tests cover 0×0, 0×2 and 2×0, and the
  policy is in decision 0004. It also returns `LengthMismatch` when the pixel
  count does not match the dimensions, since the constructor's assertion is
  compiled out in a release build; `flipVertically` follows the same policy.
- The `png.encode` comment says consecutive IDAT chunks, as the implementation
  and the PNG contract already did.
- `psnr` names an invalid BC7 block and exits 2; it used to skip the block and
  score only the rest of the file, which looked like a valid measurement.
- The tool compiles for Windows and macOS again: the filesystem-identity
  helper's non-Linux path bit-casts the platform's inode type instead of
  assuming `u64`. CI now cross-compiles for both targets.
- The tool refuses an output that names the same file as the input, the
  container or the unpacked PNG by filesystem identity (device and inode),
  checked on the open handles before truncation. A symbolic link, hard link or
  aliased parent directory could previously overwrite the source or leave the
  container holding PNG bytes.
- `ert.computeBlockMseScales` validates the block grid without multiplying the
  two u32 dimensions by 16, so a crafted grid returns `LengthMismatch` instead
  of trapping on an empty pixel slice.
- `png.encode` splits the compressed stream into bounded IDAT chunks instead of
  narrowing one buffer's length to a u32, and the chunk writer asserts the
  format's 2^31-1 limit. It also compresses before writing the signature, so a
  failure leaves no partial header behind.
- The KTX2 header parser's documentation now says it checks the header, index
  placement and DFD, not the per-level index entries; a level reader owns that
  check, as `psnr` does.
- `dds.parseHeader` and `ktx2.parseHeader` reject dimensions above the 2^24
  block-grid bound, so a crafted header cannot make a consumer overflow while
  sizing a level; `psnr` applies the same bound to a legacy fourCC header.
- The RDO options reject values upstream's tool clamps away: lambda outside
  0..500, lookback outside 8..131072, smooth scale outside 1..500, smooth
  std-dev outside 0.000125..256, and an RMS ratio of zero or less. They used to
  be passed through, producing output no upstream run produces; the boundary
  values match the reference bytes.
- The tool now refuses an output path that *resolves* to the input, not just
  an identical string: `texture.png -o ./texture.png` used to truncate the
  source before writing the container.
- `psnr` refuses a `--channel` mask that names a channel the decoded format
  does not store — BC4 carries only red, BC5 red and green — instead of
  scoring decoded zeros against the source and printing a plausible number.
  Without the option those formats now default to the channels they carry.
- `psnr` reports a non-numeric width or height and an unreadable input as a
  one-line message with exit code 2 or 1; those errors used to surface as a
  Zig error trace.
- `zig build test -Doptimize=ReleaseFast` now compiles the library tests with
  that optimisation too. The build declared the library module without
  `optimize`, so the branch holding most tests always ran Debug however the
  option was set.
- `psnr` accepts the container variants the tool writes: the sRGB DXGI and
  Vulkan identifiers where a format has one, and BC1_RGBA KTX2 files. It still
  rejects a different block family, and its doc says it compares decoded
  8-bit codes with the source bytes, applying no transfer function.
- The library refuses a 32-bit target with a compile error instead of letting
  a large level's block count overflow `usize`; the building page records the
  64-bit boundary and the released architectures.
- `--reduced-entropy` now passes `has_alpha` false, because upstream's
  `m_has_alpha` is never assigned: `init_source_image` computes a local and
  drops it, so the encoder always uses the opaque weights, even for an image
  with alpha. The library keeps the parameter.
- `--scalar-filterbank` no longer overrides reduced entropy's filterbank-off
  unless it is given explicitly; the default `-e` output now matches upstream.
- With RDO on, the BC7 base encode now uses the linear metric whatever
  `--perceptual` says, as upstream's `init_encoder_params` does: its pass scores
  in linear RGB and clears the flag before building either encoder's
  parameters. Previously the port encoded a perceptual base and produced bytes
  the upstream tool never would for `--perceptual --rdo-lambda`.
- `rgbcx.BC4_USE_MODE6_FLAG` and `BC4_USE_MODE8_FLAG` had each other's values:
  upstream's bit 0 selects the 8-value order and bit 1 the 6-value order, so a
  caller asking for six values got eight. No shipped path passed a single-mode
  flag, so no output changed; the constants, the constant-block branch and the
  new single-mode fixtures now agree with upstream. A test pins the values.
- PNG: palette indices are bounds-checked; tRNS allocations are released on
  every error path; unknown critical chunks are rejected; chunk order and
  structure are validated (IHDR first, one PLTE before IDAT, consecutive
  IDAT, empty IEND, no trailing bytes); tRNS payloads are checked against the
  header and palette; palette length is checked against the bit depth.
- Mips now average the full source area, so an odd trailing row or column
  contributes instead of disappearing.
- DDS and KTX2 writers reject invalid mip chains and dimensions before
  writing.
- ERT rejects zero dimensions, oversized blocks, short inputs and an
  out-of-range lookback count before computing, without overflowing, and
  rejects a non-finite or negative lambda or smooth scale.
- `ert.applyLevel` compares the block grid in 64 bits, so a mismatched caller
  gets `LengthMismatch` instead of a multiplication trap.
- rgbcx asserts the BC5 channel indices and BC4 mode flags the contract
  requires, instead of reading outside the caller's block.
- The tool reports input errors on stderr and validates the mip chain before
  creating the output file, so a failed run leaves no truncated container.
- A missing or unreadable input file printed its message through a buffer the
  writer already held and panicked (`@memcpy arguments alias`); it now reports
  the error and exits 3 (`cannot read`).
- ERT sums the four colour weights in `u32` with wrapping addition, matching
  upstream's `uint32_t` sum: a set whose sum wraps is normalised by the wrapped
  total, a wrapped zero is rejected, and no weight traps.
- The scalar BC7 encoder scales its four mode-error weights and `pbit1_weight`
  through one bounded conversion: upstream's `f32` arithmetic is kept for every
  weight it defines, an undefined weight (negative, non-finite) becomes the
  neutral 1.0, and a product that would overflow saturates.
- The DDS writer rejects a level whose payload does not fit
  `dwPitchOrLinearSize` (`LevelTooLarge`) instead of trapping in the cast, and
  the tool applies that check before it creates the output file.
- PNG rejects `PLTE` after `tRNS` for every colour type, and validates chunk
  types as four ASCII letters with the reserved bit clear (`BadChunkType`).
- The BC4/BC5 HQ search radius is clamped to 255, which is where it already
  covers every endpoint, so a `u32`-sized request neither traps in the signed
  cast nor turns the loop into an unbounded one.
- The scalar BC7 encoder saturates the perceptual weight scale at `u32`'s
  limit, clamps the low-frequency partition scale, and accumulates the mode
  1/7 estimates with wrapping addition, so no in-range weight traps.
- Both BC7 encoders cap the uber-level selector window at the documented
  maximum, so a larger value neither traps in a signed cast nor scans without
  bound.
- bc7e multiplies its alpha weight vector with wrapping `u32` arithmetic and
  treats a partition-count request above the mode's maximum as that maximum,
  so neither a `u32`-sized multiplier nor a `u32`-sized count traps.
- The scalar BC7 encoder treats a negative or non-finite
  `low_frequency_partition_weight` as its 0.9999 default and normalises
  `pbit1_weight` the same way as the mode-error weights.
- A failed output write names the path it could not write, like the read error
  does, instead of a bare error name.
- The tool refuses an output path equal to its input (`InputIsOutput`, exit 2):
  it had already read the PNG, so writing the container there destroyed the
  source.
- A 2,048-round mutation sweep over valid DDS and KTX2 files, and every prefix
  of each, requires the header parsers to return a header or an error without
  trapping.
- The header parsers reject the shapes they cannot read: a DDS volume texture
  or a KTX2 array, layered or depth texture, and a KTX2 type size other than 1.
- The KTX2 header parser also rejects a data format descriptor whose own total
  size disagrees with the header, before any caller reads it.
- The container header parsers also reject a level count greater than the base
  dimensions can halve to, so an 8x8 file cannot claim nine levels.
- `dds.parseHeader` and `ktx2.parseHeader` validate the fields a reader would
  otherwise trust — format, dimensions, level count, face count,
  supercompression, DFD placement — and return an error instead of a header
  full of nonsense.
- KTX2 declares SRGB transfer only when the chosen format has an sRGB variant,
  so BC4 and BC5 keep LINEAR under `--srgb`.
- The release cookbook no longer links a `v0.1.0` tag that was never cut, adds
  the docs check to its pre-release gate, and says the attestation applies when
  the repository is public. `tools/build-upstream.sh` is now documented as the
  shipped CMake build, a lane-packing diagnostic rather than the AVX2 number.
- The tool's help no longer repeats a truncated line for `--rdo-smooth-scale`
  and describes the automatic default; `--threads` no longer ends mid-phrase.
- `--bc1-level` accepts 19, upstream's hidden exhaustive BC1 mode, which
  upstream's own tool allows as `MAX_LEVEL + 1`.

### Added

- The fuzz matrix adds BC1 level 19, the three single-flag transparency
  combinations, BC4 radius 0, BC5 radius 32, reduced entropy with mode 6, the
  four reduced-entropy weights reverted one at a time, and a second RDO pass on
  an odd-size image; the default run is 599 comparisons, all matching.
- `tools/compare-containers.sh` encodes a mip chain to DDS and KTX2, validates
  the KTX2 with the Khronos tool, and compares every `ktx extract --raw` level
  with the DDS payload for BC7, BC1, BC1_RGBA, BC3, BC4 and BC5; all levels
  match.
- Valid grey8, grey16 and RGB8 tRNS fixtures, so the colour-key path has
  positive coverage; ImageMagick's decode agrees with each expected RGBA.
- `tools/compare-png.sh` and its `raw-png` harness compare the PNG reader with
  ImageMagick on twelve generated variants (RGBA at 8 and 16 bits, RGB, grey at
  8 and 16 bits, grey+alpha, palette with transparency, interlaced,
  palette+interlaced, 1-bit, 4-bit grey and an odd size) and on all seventeen
  decodable committed fixtures; all 29 files match byte for byte.
- `--unpack FILE.png` writes the decoded top level as an 8-bit RGBA PNG, using
  the `--bc1-approx` in force; `--mips --unpack-level N` writes a lower level
  instead. The PNG writer is new Zig code; the file is refused if it would
  overwrite the source or the container, and a level the chain lacks is a
  usage error.
- `tools/psnr-checks.sh` drives the quality harness through its container
  variants, mip levels and rejections, and runs in CI after the CLI checks.
- `psnr --level N` measures a mip level instead of the top one. W and H are
  that level's dimensions, and the container must carry a level of them at
  that index; raw payloads remain level 0. The offset walk covers DX10 DDS,
  legacy fourCC DDS and KTX2.
- The docs check fails when a code span names a `src/` or `tools/` file that
  does not exist, with glob patterns skipped, so a renamed file cannot leave a
  page citing it. Its own negative tests cover the pass, the failure and the
  pattern exemption.
- `tools/compare-decode.sh` decodes deterministic random BC1-BC7 blocks with
  this port and with upstream's decoders and compares the RGBA, through all
  four BC1 approximations. A 65,536-block run per format matched.
- `psnr` reads a legacy fourCC DDS for BC1-BC5 (DXT1, DXT5, ATI1/BC4U,
  ATI2/BC5U), so the upstream tool's own DX9-style output can be measured. On
  the committed fixture its numbers equal the upstream PSNR: RGB 47.040 dB and
  alpha 13.793 dB.
- ERT fixtures for the settings the CLI varies outside the two standard sets:
  one match per block, skip-zero-MSE blocks, a custom smooth scale, a wider
  smooth threshold and a stricter RMS ratio, for bc7e BC7 and BC1.
- `tools/fuzz-compare.sh` sweeps seeded random images over the shipped option
  surface — bc7e presets and metrics, the scalar option sets, BC1 levels and
  approximations, BC3/BC4/BC5 search settings, and RDO — against the reference,
  naming the seed and case on a mismatch. The image set includes odd sizes and
  a curated extreme-block image; it found no difference.
- `--scalar-mode6-only` restricts the scalar BC7 encoder to mode 6, matching
  upstream's `-6`; the output equals the upstream tool's for the committed
  128x64 image. `--bc45-hq on|off`, `--bc45-modes all|6|8` and
  `--bc45-radius N` expose the
  BC4 endpoint search that BC3's alpha, BC4 and BC5 use, matching upstream's
  `-hl`, `-h6`, `-h8` and `-hr#`. The options leave BC1 and BC3's colour alone,
  and the bytes for every setting match the upstream tool's.
- `--threads` now splits BC1, BC3, BC4 and BC5 blocks as well as BC7; the DDS
  bytes are identical at every thread count. The base encode dominated on a
  512×512 image at level 18 in a `ReleaseSafe` build: BC1 fell from 436 ms to
  30 ms, BC3 from 425 to 31, BC4 from 126 to 11 and BC5 from 223 to 19, where
  BC7 took 1106 ms and BC7 with RDO 22 s on the then-sequential pass. Above
  4096 blocks the pass follows `--threads`, and `--rdo-sequential` keeps one
  pass.
- PNG fixtures for Adam7 at 1-bit grey and 16-bit RGBA, which the previous
  interlaced cases (8-bit) did not combine; ImageMagick's decode agrees with
  the expected bytes.
- `image.flipVertically` is a no-op for an image with fewer than two rows
  instead of subtracting one from zero, and `psnr` reports an image size above
  65536 rather than overflowing while checking the input length.
- The library contract inventories the support modules (`image`, `png`, `dds`,
  `ktx2`, `tool`) and points each at the page that owns its guarantees.
- `--bc4-channel` no longer moves BC5's channels: the two formats carry
  separate settings, so setting one cannot silently change the other's output.
- `--bc4-channel N` and `--bc5-channels A,B`: choose which source channels the
  BC4 and BC5 encoders read, as upstream's `-X`/`-Y` do. RDO still scores BC4 on
  red and BC5 on red and green, which is what upstream's pass does; two
  fixtures pin the non-default channel encodings against rgbcx.
- `--flip-y`: reverse the source's row order before encoding, for bottom-up
  images. Its output is byte-identical to upstream's `-y` and to flipping the
  file first. A `.ktx` output name no longer infers KTX2, because that
  extension means KTX1 to a reader.
- `--bc1-approx ideal|ideal_round4|nvidia|amd` and `ert.Bc1Settings.approx`:
  the BC1 decode used for the encoder's tables and for RDO's trial scoring,
  matching upstream's `-n`/`-m`/`-r` options and `m_bc1_mode`. Two ERT fixtures
  pin the NVIDIA path for a BC1 block and for BC3's colour half.
- The wrappers match their upstream entry points
- `psnr` reads level 0 from the tool's DX10 DDS or KTX2 output as well as a
  raw payload, and rejects a file whose format or dimensions disagree with the
  arguments. Its tests run with `zig build test`.
- `psnr --bc1-approx`: decode BC1 and BC3 through the approximation the file
  was encoded for, as upstream's own metrics do, so a vendor-decode file is
  not measured through the ideal decoder.
- A committed 4,096-block sweep feeds arbitrary bytes to every decoder and
  requires 16 texels or, for BC7's zero prefix, `InvalidBlock` — no trap and no
  read outside the block.
- The docs checker also requires a row in `INDEX.md`'s pages table for every
  page, and that the row's kind column matches the page, so the catalog cannot
  drift in either direction.
- `bc7e.config_names` and a listing error in `raw-bc7`, so the config names the
  probe and harness share are discoverable from the command line.
- `tools/bc7e-params-probe.cpp` and `tools/make-bc7e-param-fixtures.sh` with
  four fixtures for bc7e's non-preset fields, pinned against the ISPC object:
  the two rotation masks, the mode 4 index mask, `alpha_settings.use_mode4` and
  `mode67_error_weight_mul`. `raw-bc7` takes the same config names, and the
  handoff records which fields the reference ignores at the slowest preset.
- `tools/docs-check-test.sh`: a negative test for the docs checker, one case
  per rule, so the gate itself cannot rot silently.
- `zig build docs-check`: a checker for the docs tree that fails on a page
  without a metadata block, an unknown or misplaced kind, a page the catalog
  does not link, a broken relative link, or a prose pointer at a local-only
  path. CI runs it on every push, and it caught a catalog that had lost twenty
  rows.
- `guards/decoders.md` binds the two BC7 decoders and BC1-BC5 to the rules a
  change must keep, each linked to its owner.
- The `tuning/` tier: one page per subsystem's knobs, ordered by goal ("smaller
  files", "speed", "match a target") rather than by flag name, with the shipped
  value, the direction and the file for each, and each value's reason left on
  the pin it links.
- The `guards/` tier: one page per area that must keep its rules, each rule a
  link to the page that owns it. `guards/encoders.md` binds the encoder files
  to the exactness target, the global rgbcx state, the parameter-totality rules
  and the upstream quirks; `guards/tool-and-containers.md` binds the PNG reader,
  the mip policy, both container writers and the tool's error paths.
- The `reviews/` tier: a prompt template and one real prompt, `port-review.md`,
  which states what a fresh audit reads, runs, probes and where its report
  goes.
- A `TEMPLATE.md` for every docs folder that declares a kind, each with a
  `declares:` key, and an index page for `architecture/` and `contracts/`, so
  every tier has the same shape. [Decision
  0005](docs/decisions/0005-docs-structure.md) records the model.
- The project scaffold: Zig 0.17 build, a library module and a tool
  placeholder, the vendored upstream source this port is measured against,
  and the docs tree.
- BC7 through bc7e: all eight block modes with alpha, the seven presets, the
  perceptual and linear metrics, and block-parallel encoding. The port is
  byte-identical to the scalar algorithm and to an ISPC SSE2 build for 56 of
  56 preset/metric cases; the AVX2 build differs on 25 because of lane-coherent
  `cif` in the ISPC source, with at most 0.62 dB RGB PSNR difference.
- The BC7 reference decoder, used by the tests and the quality measurement;
  its PSNR output matches the upstream tool's own numbers.
- A second BC7 decoder, `decode_fast.decodeBlockFast`, ported from the SIMD
  `bc7decomp.cpp`, with differential fixtures: 1,024 generated blocks covering
  every mode, partition, rotation and index-selection value are decoded by both
  Zig decoders and compared with both upstream decoders' pixels.
- BC1 decoders in four approximations (ideal, ideal_round4, NVIDIA, AMD), BC3,
  BC4 and BC5, checked texel for texel against the upstream rgbcx decoder on
  hand-made fixtures covering both endpoint orderings, punch-through alpha and
  all selectors.
- `tools/compare.sh`, `tools/bench.sh`, `tools/build-reference.sh`,
  `tools/make-fixtures.sh` and the `raw-bc7` and `psnr` harnesses.
- The tool's input, container and mip policy: PNG in, DDS (DX10) and KTX2
  out, opt-in mips averaged in linear light for sRGB images. The sRGB transfer
  and mip chain are implemented in `src/image.zig`.
- A Zig PNG reader for every standard colour type at 1, 2, 4, 8 and 16 bits,
  non-interlaced and Adam7, with tRNS and all five row filters. No lodepng.
- The command-line path PNG -> BC7 -> DDS/KTX2: `--preset`, `--perceptual`,
  `--srgb`, `--mips`, `--threads`, `--format`, `-o`; DX10 DDS and KTX2 with
  every level, edge padding, and the sRGB formats. KTX2 output validates with
  the Khronos `ktx` tool.
- A deterministic prefix-and-mutation sweep over four PNG fixtures, run by
  `zig build test`, which asserts that truncations and byte mutations are
  reported as errors instead of over-reading, panicking or leaking.
- BC4 and BC5 encoding through the rgbcx port, with the HQ endpoint search
  (radius 5, both modes) and `--pixel-format`; every block matches the upstream
  encoder on the 128x64 fixture.
- BC1 and BC3 encoding through the rgbcx port: all 19 published quality
  levels, three-colour blocks, transparent-black texels, the iterative and
  endpoint-search paths, and BC3 as HQ BC4 alpha plus BC1 colour. Every block
  of the 128x64 fixture matches the upstream encoder at every level with the
  flags off and at levels 5..18 with both flags on; BC3 matches at three
  levels. The KTX2 DFD for BC1/BC3 now matches what the Khronos tool writes.
- `encodeBc1SolidBlock`, `encodeBc1Force`, `encodeBc5Basic` and
  `encodeBc3WithFlags` complete the public surface `rgbcx.h` offers, with the
  default total-ordering constants exported.
- The BC1 tables and initialisation: the four ordering tables, the
  single-colour match tables for each decode approximation, the total-ordering
  hashes and the selector factors.
- BC1 levels 0-18 (and hidden 19) and BC3, byte-identical to rgbcx on 17,920
  BC1 and 3,072 BC3 blocks, with decoded PSNR recorded in the step 4 handoff.
  `--pixel-format bc1|bc3`, `--bc1-level`, `--bc1-3color` and
  `--bc1-transparent-black`; BC1_RGBA is declared when punch-through is
  enabled.
- CI runs the suite in Debug and again with ReleaseFast optimisation, so a
  test that depends on a safety trap cannot pass unnoticed.
- CI runs the formatter check, the tests, a ReleaseSafe build and the CLI's
  error-path checks; the release
  workflow publishes the tagged archives.
- The scalar BC7 compressor from `bc7enc.cpp` as `src/bc7enc.zig`: the whole
  parameter struct, modes 1, 5, 6 and 7 with the opaque and alpha paths, the
  uber levels, the mode masks, forced selectors and alpha, mode endpoint
  quantisation, p-bit bias and the mode error weights. Every block of 54
  configurations (26,656 blocks) matches the upstream encoder byte for byte.
- `bc7enc.reducedEntropyParams`: the filterbank, mode-weight, low-frequency
  partition, mode 6 quantiser and p-bit settings the upstream RDO encoder
  applies when reduced entropy is enabled.
- `--bc7-encoder bc7e|scalar`, `--reduced-entropy`, `--scalar-uber`,
  `--scalar-max-partitions` and `--scalar-filterbank` in the tool, sharing the
  block extraction, mip chain, container writers and `--threads` split with
  bc7e. The reduced-entropy output on the 128x64 test image is 1.83% smaller
  under zlib level 9 than the default scalar output, at a cost of 3.26 dB
  RGB PSNR.
- `tools/bc7enc-encode-probe.cpp`, `tools/make-bc7enc-fixtures.sh` and
  `tools/measure-reduced-entropy.sh` for the scalar fixtures and the size and
  quality measurement.
- `src/ert.zig`: the whole of `ert.cpp` (the parameter struct, the Deflate
  rate model and match costs, the `hash_hsieh` filter, continue/REP0 handling
  as compiled, relative movement, the two-match pass, smooth-block weighting
  and the MSE-scale input), plus `rdo_bc_encoder.cpp`'s
  `compute_block_mse_scales` and its scale adjustment. `applyLevel` runs the
  pass in the upstream per-format shapes: BC1 ideal decode with the
  three-colour flags, BC3 alpha then colour, BC4 one channel, BC5 red then
  green, BC7 whole block.
- The RDO post-processor in the tool for every `--pixel-format`, with
  `--rdo-lambda`, `--rdo-lookback`, `--rdo-smooth-scale`,
  `--rdo-max-smooth-stddev`, `--rdo-rms-ratio`, `--rdo-two-matches`,
  `--rdo-relative`, `--rdo-skip-zero`, `--rdo-ultrasmooth` and `--rdo-debug`.
  It runs after all levels are encoded, before the container write. Above
  4096 blocks the bytes follow `--threads`; `--rdo-sequential` keeps one pass.
- `src/ert/fixtures/` and `tools/ert-probe.cpp` /
  `tools/make-ert-fixtures.sh`: 17 fixtures covering BC1 (including
  three-colour with transparent black), BC3 (including radius 5), BC4, BC5
  (including a lookback below its floor), scalar BC7 and bc7e BC7 at two
  settings. All 8,704
  blocks are identical to the upstream `ert.cpp`.
- `tools/wrapper-probe.cpp` and `tools/make-wrapper-fixtures.sh`: upstream
  oracles for the rgbcx wrappers that had only composition tests — forced
  BC1, solid BC1, flag-taking BC3, forced BC4 and basic BC5, 512 blocks each.
- `tools/cli-checks.sh`: exit codes, message streams and no-output-on-failure
  for the tool's error paths, plus its DDS and KTX2 output paths.
- `tools/compare-rdo.sh`: the upstream `bc7enc -z1.0 -zt` payload against the
  tool's for BC1, BC3, BC4, BC5 and BC7, on the committed fixture and any PNG
  given. It pins the RDO exactness claim that the step 6 handoff records.
- `tools/measure-rdo.sh`: zlib level 9 and zstd level 19 sizes with and
  without RDO, plus channel-appropriate PSNR, for all six encodings.
  `tools/psnr.zig` gained `--channel` for formats that do not carry all four
  channels. At lambda 1.0 on a 70x46 photographic image every format is
  smaller under both zlib and zstd: BC1 4.25%/4.13%, BC3 2.70%/2.14%, BC4
  3.62%/4.99%, BC5 5.43%/5.84%, bc7e BC7 7.87%/8.41%, scalar BC7
  11.73%/12.36%. The bytes equal upstream `bc7enc -z1.0 -zt` for every
  format on both this image and the synthetic fixture.

[Unreleased]: https://github.com/ywy50/bc7e-zig/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/ywy50/bc7e-zig/releases/tag/v0.2.0
[0.1.0]: https://github.com/ywy50/bc7e-zig/releases/tag/v0.1.0
