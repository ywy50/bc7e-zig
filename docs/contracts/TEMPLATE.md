---
kind: template
declares: contract
---

# Contract template

**Kind:** `template`

This folder holds what a call, a block or a container must meet. The test: a
reader can check an artifact against the page, and the page stays right if
nothing is built yet. It is not a how-to and not an implementation note.

Every page of this folder starts with a metadata block (`kind: contract`), then
its title, then **Owns** and **Not** lines so the next writer knows where a new
fact goes. The kind is defined in the kind table of [`../AGENTS.md`](../AGENTS.md).
The catalog is [`README.md`](README.md) and the start map is
[`../INDEX.md`](../INDEX.md).

Copy this shape:

```markdown
---
kind: contract
---

# <What> contract

**Kind:** `contract`

**Owns:** the guarantees about this artifact.
**Not:** the algorithm (→ [`../architecture/architecture.md`](../architecture/architecture.md))
or the how-to (→ [`../cookbook/`](../cookbook/README.md)).

Sources: the specification or upstream file the rules come from, with a link.

## Rules

A table: condition, what must hold, and the error or value a reader sees.

## Limits

What the page deliberately does not require, so absence is not read as a claim.
```
