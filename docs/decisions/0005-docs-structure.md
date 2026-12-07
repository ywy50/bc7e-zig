---
kind: decision
status: Decided
---

# 0005: Docs structure and its check

**Kind:** `decision`

## Question

The port grew from one page to five tiers in a day, and the catalog silently
lost twenty rows when a report table was rewritten. Nothing failed. How should
the docs be structured so that a fact has one home and the structure cannot
drift from the tree?

## Options

1. **One flat folder.** Every page beside every other, linked from the README.
   Cheapest to start; nothing says where a fact goes, and the catalog is the
   only index.
2. **The tiered model, enforced.** Tiers with one job each, a metadata block
   on every page, a `TEMPLATE.md` per folder declaring its kind, an index per
   folder, and a checker in CI that fails on a misplaced or unregistered page.
3. **The tiered model, unenforced.** The same folders, with the rules written
   only.

## Decision

Option 2. The tiers and their contents are in
[`../AGENTS.md`](../AGENTS.md); the page rules are in the same file; each
folder with a kind has a `TEMPLATE.md` with a `declares:` key and a
`README.md` catalog; and `zig build docs-check` enforces the rules, in CI as
well as locally.

The model is the one adopted from the author's `shoreless` repository, at this
project's scale: a search/handoff/decision tier where that repository has a
dozen, and no tier this project has no facts for.

## Reasons

- The catalog loss is not hypothetical: it happened in this repository and was
  found by the checker on its first run. A rule that only a reviewer remembers
  is a rule that lapses.
- A `declares:` key makes "which kind belongs in this folder" machine-readable,
  so a new page is placed by its folder rather than by memory.
- The checker is one Zig tool with no dependency: CI already installs the
  toolchain it needs.

## Cost

- A new page carries a metadata block and is registered in the catalog; the
  checker fails until both are done.
- A folder that needs a second kind needs a second folder, not a second
  convention.
- The checker reads prose, so its no-local-path rule is coarse: a page that
  must quote a local path has to say it in a code span.

## What reopens it

- A fact that genuinely belongs in two tiers: that is a missing tier, and the
  model is wrong, not the page.
- A page the checker cannot express, where the honest response is a rule
  change rather than a suppression.
