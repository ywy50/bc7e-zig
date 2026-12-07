# bc7enc (Zig): project orders

These are the standing orders for this repository. The docs tree has its own
orders in [`docs/AGENTS.md`](docs/AGENTS.md); the roadmap is
[`docs/roadmaps/port.md`](docs/roadmaps/port.md).

1. **This is a port.** The source of truth is
   `vendor/bc7enc_rdo/` at the commit recorded in
   [`docs/migrations/0001-upstream-pin.md`](docs/migrations/0001-upstream-pin.md).
   Do not edit `vendor/`.
2. **Match upstream unless ours is measurably better. Keep what is better.**
   Matching upstream is the default and the preferred outcome. A difference
   from upstream stays only when a measurement shows it is better here:
   more accurate, faster, or safer. Before changing behaviour in either
   direction, check it:
   - **Never drop an improvement just to match upstream.** If ours is
     measurably better, keep it.
   - **Never keep a difference nobody measured.** A deviation that is only
     intuition, or that the measurement does not show to be better, is not an
     improvement. Match upstream.
   - **Equal is not better.** If both behave the same on the measure that
     matters, match upstream.
   - **Record what was kept.** A kept improvement is documented on the page
     that owns the behaviour, with its measurement, and pinned by a test.
     Example: the PNG reader rounds 16-bit samples, `(v + 128) / 257`, where
     upstream takes the high byte. That halves the worst-case error, so the
     rounding is kept; see the
     [PNG contract](docs/contracts/png-input.md).
3. **Every ported file keeps its licence and names its source.** bc7e-derived
   files are Apache 2.0 (Binomial LLC); the rest are MIT or public domain
   (Richard Geldreich, Jr.). Put the upstream filename, copyright and licence
   in the Zig file header. New code is MIT. `NOTICE` lists the provenance.
4. **Port in roadmap order.** Each step ends tested and measured against the
   upstream reference before the next step starts. Do not start a later step
   to avoid a failing earlier one.
5. **Exact output is the first test.** For a compressor, "looks fine" is not
   evidence: the same input, preset and metric must produce the same block
   bytes as upstream. Quality/size comparisons come after that. Where a kept
   improvement (rule 2) changes the bytes, the comparison covers the inputs
   it does not touch, and the difference itself is pinned by its own test.
6. **Do not port lodepng or miniz.** They are other people's libraries. The
   tool gets its own PNG reader in Zig, and compression for RDO measurement
   uses Zig's standard library or an external `zstd`/`deflate` through a test
   harness, not vendored C.
7. **Zig 0.17.1** is the toolchain, pinned by `build.zig.zon`. Run the
   checks below before saying work is done. The binary CI ships is
   ReleaseSafe. ReleaseFast is the benchmark and comparison build; run
   the tests in that mode too, because a test that passes only when a
   safety check fires fails there.
8. **Python runs through `uv`.** Never `python3` or `pip` directly. There is
   no project file: `uv run --no-project`. `tools/decode-outside.py` declares
   its own dependencies and is run as `uv run tools/decode-outside.py`.
9. **Docs are documents, not code comments.** Reasoning, decisions, measured
   numbers and how-tos live under `docs/`. Update the page that owns a fact,
   and add the page to [`docs/INDEX.md`](docs/INDEX.md) when it is new. A
   change that alters a documented fact updates that page in the same commit.
10. **Releases follow [`docs/cookbook/releasing.md`](docs/cookbook/releasing.md).**
   The version has one home, `build.zig.zon`. A release is cut from `main` by
   pushing a matching `vX.Y.Z` tag; the workflow tests the tagged tree and
   publishes static binaries with checksums, and attestations when the
   repository is public.
11. **Commits describe the change only.** No `Co-Authored-By`, no "generated
    with", no tool advertisements.

## Build and check

```bash
zig build fmt
zig build docs-check
zig build changelog-check
zig build test
zig build test -Doptimize=ReleaseFast
zig build -Doptimize=ReleaseSafe
```

`zig build fmt` is the CI formatter check. The benchmark and the release
checks are in
[`docs/cookbook/`](docs/cookbook/README.md).
