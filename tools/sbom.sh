#!/bin/sh
# Write a CycloneDX SBOM for a release to stdout.
#
#   tools/sbom.sh >dist/sbom.json
#
# Three components: the tool, the upstream project it ports, and the Zig
# compiler that built it. There is no dependency graph to describe — the binary
# links no libc and the PNG, deflate and container code is in the tree — so the
# document is short and names what a reader would otherwise have to infer from
# NOTICE and build.zig.zon.
#
# It is deterministic: no timestamp and no serial number, so the same tree gives
# the same bytes and a resealed release differs only where its content differs.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

version=$(sed -n 's/^ *\.version = "\([^"]*\)",.*/\1/p' build.zig.zon | head -1)
[ -n "$version" ] || { echo "sbom: no .version in build.zig.zon" >&2; exit 1; }
# The backticks match the Markdown code span around the pinned commit.
# shellcheck disable=SC2016
pin=$(sed -n 's/^| Commit | `\([0-9a-f]\{40\}\)` |$/\1/p' docs/migrations/0001-upstream-pin.md | head -1)
[ -n "$pin" ] || { echo "sbom: no upstream commit in docs/migrations/0001-upstream-pin.md" >&2; exit 1; }
zig=$(zig version)

cat <<EOF
{
  "bomFormat": "CycloneDX",
  "specVersion": "1.5",
  "version": 1,
  "metadata": {
    "tools": [
      {
        "vendor": "ziglang",
        "name": "zig",
        "version": "${zig}"
      }
    ],
    "component": {
      "type": "application",
      "bom-ref": "pkg:generic/bc7enc@${version}",
      "name": "bc7enc",
      "version": "${version}",
      "description": "A Zig port of bc7enc_rdo: BC7, BC1, BC3, BC4 and BC5 texture compression with RDO.",
      "licenses": [
        {
          "license": {
            "id": "MIT"
          }
        }
      ],
      "purl": "pkg:generic/bc7enc@${version}"
    }
  },
  "components": [
    {
      "type": "library",
      "bom-ref": "pkg:github/richgel999/bc7enc_rdo@${pin}",
      "name": "bc7enc_rdo",
      "version": "${pin}",
      "description": "The project this is a port of: the reference encoder every byte is compared against. Vendored read-only at vendor/bc7enc_rdo/ in the development tree; a published tree fetches the same commit.",
      "licenses": [
        {
          "license": {
            "id": "Apache-2.0"
          }
        },
        {
          "license": {
            "id": "MIT"
          }
        }
      ],
      "purl": "pkg:github/richgel999/bc7enc_rdo@${pin}"
    }
  ]
}
EOF
