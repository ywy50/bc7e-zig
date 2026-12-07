---
kind: template
declares: migration
---

# Migration template

**Kind:** `template`

This folder holds one page per pin change: the upstream commit or toolchain
version, what breaks when it moves, what was searched for, and what stays. A
page marked Done is the current requirement after the move. It is not a
changelog: the changelog records what changed, this records what must hold now.

Copy this file to `NNNN-short-title.md`, fill every section, and add it to
[`README.md`](README.md) and [`../INDEX.md`](../INDEX.md).

```markdown
---
kind: migration
status: Done
---

# NNNN: <The pin>

**Kind:** `migration`

**Status:** Done.

## Pin

The commit or version, where it is recorded, and how to move it.

## What changes

Every requirement that moves with the pin, as a list, with the file that holds
each one.

## What stays

The requirements the pin does not touch, so a reader does not re-check them.
```
