---
kind: template
declares: architecture
---

# Architecture template

**Kind:** `template`

This folder holds the composition map: what the library and the tool are made
of, how data flows, and where a new behaviour goes. One page, because the
project is small; a second page would be a second map, and a fact would then
live twice.

A page of this folder starts with a metadata block (`kind: architecture`), then
its title. The kind is defined in the kind table of [`../AGENTS.md`](../AGENTS.md);
where a fact goes is in its tier taxonomy. The catalog is
[`../INDEX.md`](../INDEX.md).

Copy this shape:

```markdown
---
kind: architecture
---

# Architecture

**Kind:** `architecture`

**Owns:** the modules, the data flow between them, and where new work goes.
**Not:** the guarantees ([`../contracts/`](../contracts/library.md)), the
how-tos ([`../cookbook/README.md`](../cookbook/README.md)).

## Modules

One row per module: path, job, and what it is not responsible for.

## Flow

The path of one call from the tool to the bytes, named by function.

## Where new work goes

A decision per kind of change: a new format, a new container, a new preset.
```
