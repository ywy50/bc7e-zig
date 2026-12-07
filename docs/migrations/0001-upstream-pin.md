---
kind: migration
---

# 0001: Upstream and toolchain pins

**Kind:** `migration`

## Upstream

| | |
|---|---|
| Repository | https://github.com/richgel999/bc7enc_rdo |
| Commit | `b9438627eef73a1157e84201b6fa6eb2ffd6d9f0` |
| Date | 2026-07-30 |
| Location | `vendor/bc7enc_rdo/`, unmodified: its tracked files equal a download of the commit byte for byte. A tree exported without it gets it from `tools/fetch-upstream.sh` |
| Licences | `vendor/bc7enc_rdo/LICENSE`: bc7e.ispc Apache 2.0; the rest MIT or public domain |

The exactness fixtures and the benchmark are generated from this commit. A
fixture produced by a different commit is not evidence against this port.

## Toolchain

| | |
|---|---|
| Zig | 0.17.1 (`build.zig.zon` `minimum_zig_version`) |
| ISPC | 1.32.0, only to build the upstream reference |
| CMake | 4.x, with `-DCMAKE_POLICY_VERSION_MINIMUM=3.5` for the 2020 project file |
| C++ | GCC 16, with `-include cstdint` and `-no-pie` for the 2020 sources |
| Reference build | ISPC `--target=sse2 --opt=disable-assertions`, no fast-math; see `tools/build-reference.sh` |
| KTX2 validation | KTX-Software 4.4.2 `ktx validate`, external, not a build dependency |

## What the tree requires

- Zig source stays within 0.17.1; `zig fmt --check` passes.
- `vendor/bc7enc_rdo/` is read-only. A build flag or a wrapper adapts it; the
  source is never patched.
- The reference binary is built under `zig-out/upstream/`, which is ignored by
  git.

## Moving the pin

Re-vendor the whole tree, record the new commit here and in `NOTICE`,
regenerate the fixtures with
[`../cookbook/benchmarking.md`](../cookbook/benchmarking.md), and expect the
exactness test to fail until each difference is explained. A new upstream
behaviour is ported, not averaged with the old one.
