---
kind: cookbook
---

# Cutting a release

**Kind:** `cookbook`

Releases are tag-driven. The version is written once, in `build.zig.zon`, and
pushing a `vX.Y.Z` tag that matches it runs
[`.github/workflows/release.yml`](../../.github/workflows/release.yml), which
publishes the release. What a release contains is in the root
[README](../../README.md#releases).

1. Pick the version. What a number promises is in
   [the command-line contract](../contracts/cli.md): while the version is 0, a
   breaking change, a change to encoded bytes or a new feature is a minor
   release (`0.Y.0`) and a fix is a patch release (`0.y.Z`).
2. In [`CHANGELOG.md`](../../CHANGELOG.md), move the entries under
   `## [Unreleased]` into a new `## [X.Y.Z] - YYYY-MM-DD` section below it and
   leave `## [Unreleased]` empty. `zig build changelog-check` requires three
   decimal version components without leading zeroes and a valid Gregorian
   calendar date. The file carries no version link
   definitions before the first release; the first one adds both, at the
   bottom, with links to the new tag and to a comparison from it:
   `[X.Y.Z]: …/releases/tag/vX.Y.Z` and `[Unreleased]: …/compare/vX.Y.Z...HEAD`.
   Later releases update those two lines. The release notes are that section,
   word for word.
3. Set `.version = "X.Y.Z"` in `build.zig.zon`. It is the only place the
   version is written; `bc7enc --version` and the release workflow both read it.
4. Run the checks:

   ```bash
   zig build fmt
   zig build shellcheck
   zig build docs-check
   zig build changelog-check
   tools/docs-check-test.sh
   zig build test
   zig build test -Doptimize=ReleaseFast
   zig build test -Doptimize=ReleaseSafe
   zig build -Doptimize=ReleaseSafe
   zig build psnr -Doptimize=ReleaseSafe
   tools/cli-checks.sh
   tools/psnr-checks.sh
   tools/package-check.sh
   tools/consumer-check.sh
   tools/determinism-check.sh
   tools/dist.sh all dist
   tools/verify-archive.sh x86_64-linux dist
   ```

   `tools/dist.sh` cross-compiles all five archives on a Linux host. Packaging
   needs GNU tar, sha256sum, zip and file, and the script says which binaries
   that host could not run. `tools/verify-archive.sh` uses one
   archive as a downloader would: checksum, `--version`, and the reference's
   block bytes for the committed fixture. With an emulator installed it checks
   two more from a Linux x86-64 host:

   ```bash
   RUNNER=qemu-aarch64-static tools/verify-archive.sh aarch64-linux dist
   RUNNER=wine tools/verify-archive.sh x86_64-windows dist
   ```

   For builds that include the Windows ZIP, `SOURCE_DATE_EPOCH` must be at
   or before 2107-12-31 23:59:58 UTC. ZIP rounds to two-second steps, and
   later times can wrap back to 1980.

   CI runs the packaging and the two Linux verifications on every push, so a
   change that breaks them fails before a tag can.

5. Open a pull request with those changes, and merge it when CI is green.
6. Tag the merge on `main` and push the tag. These commands read the version
   from `main`, so nothing in them is typed by hand:

   ```bash
   git fetch origin
   version=$(git show origin/main:build.zig.zon | sed -n 's/^ *\.version = "\([^"]*\)",.*/\1/p')
   git tag -a "v$version" origin/main -m "bc7enc $version"
   git push origin "v$version"
   ```

   `-s` in place of `-a` signs the tag with the key git is configured for.
   Nothing in the workflow requires a signature, so it is a local choice, but a
   signed tag is the one thing here that ties the release to a key: a reader can
   check the tag, the archive's checksum and, on a public repository, the
   provenance attestation against the same identity.

7. Watch the release workflow. It fails, publishing nothing, if the tag is not
   on `main`, if it disagrees with `build.zig.zon`, or if `CHANGELOG.md` has no
   section for it. Otherwise it creates a draft release from that section,
   re-runs the suite and the binary-driving checks on the tagged tree, builds
   the five archives with `tools/dist.sh`, attests them when the repository is
   public, and uploads each with its `.sha256`. Then a runner of each target's
   own system — Linux x86-64 and ARM64, Windows, macOS on Intel and on Apple
   silicon — downloads its archive from the draft and runs
   `tools/verify-archive.sh`. Only when all five pass is the draft published.

   A failed tag is deleted with its draft, fixed on `main` through a pull
   request, and pushed again:

   ```bash
   gh release delete "v$version" --yes
   git push origin ":refs/tags/v$version"
   git tag -d "v$version"
   ```

## Rolling back a published release

A published release is not replaceable: the workflow refuses to overwrite its
assets or notes, and `releases/latest` is what every consumer resolves. Deleting
a release does not un-send a binary — whoever downloaded it keeps it — so the
deletion only stops it being found. Two moves, in order:

1. Delete the release on GitHub. `releases/latest` and the README's install stop
   resolving to it; installations that already unpacked it keep working.
2. Ship the fix forward as a new tag, which the newest-release guard accepts
   because it is newer.

A tag that should never have been pushed at all is the failed-tag case above,
which also deletes the tag; a published one stays in place so its notes remain
honest about what it contained.

## Supported versions

Only the latest release. There is no backport branch: a fix, including a
security fix, ships as a new patch tag, and a consumer has to be on the newest
tag to receive it. Older tags stay downloadable and immutable, which is what
makes it possible to reproduce a report against the version that produced it.

## When Actions cannot run

The workflow is the route that verifies each archive on its own system. If
GitHub Actions is unavailable, the same scripts cut the release by hand from a
Linux x86-64 host, after step 6, with what that host can verify — the two
Linux archives and, under Wine, the Windows one. The macOS archives are then
published without ever having been run, and without an attestation, and the
release notes must say so.

```bash
tools/dist.sh all dist
tools/verify-archive.sh x86_64-linux dist
RUNNER=qemu-aarch64-static tools/verify-archive.sh aarch64-linux dist
RUNNER=wine tools/verify-archive.sh x86_64-windows dist
tag="v$version"
gh release create "$tag" --verify-tag --title "bc7enc $version" -F notes.md
gh release upload "$tag" dist/*.tar.gz dist/*.zip dist/*.sha256
```

## Fetching the comparison reference

The public tree builds and packages from the committed Zig source. Fetch the
pinned upstream tree to build the comparison reference:

```bash
tools/fetch-upstream.sh
tools/build-reference.sh
tools/compare.sh
```

Each ported file keeps its licence header, `NOTICE` names the source, and
`LICENSES/` holds the original's licence file.

## Check

The release page lists five archives — `bc7enc-x86_64-linux.tar.gz`,
`bc7enc-aarch64-linux.tar.gz`, `bc7enc-x86_64-macos.tar.gz`,
`bc7enc-aarch64-macos.tar.gz` and `bc7enc-x86_64-windows.zip` — each with its
`.sha256`, and one `checksums.txt` listing all five, which is what the README's
install verifies so a downloader fetches a single small file. `tools/dist.sh`
writes `checksums.txt` for the targets built in that invocation. A single-target
build lists one archive, and `all` lists all five. The same script writes
`sbom.json` once, a CycloneDX document naming
the tool, the upstream project at its pinned commit and the Zig compiler, which
is everything this binary is made of. It carries no timestamp or serial number,
so the same tree produces the same bytes. The newest one verifies, attests where the repository is public,
and reports its own version:

```bash
gh release download -R ywy50/bc7e-zig -p 'bc7enc-x86_64-linux.tar.gz*'
sha256sum -c bc7enc-x86_64-linux.tar.gz.sha256
gh attestation verify bc7enc-x86_64-linux.tar.gz --repo ywy50/bc7e-zig
tar xzf bc7enc-x86_64-linux.tar.gz
bc7enc-x86_64-linux/bc7enc --version
```
