---
kind: template
declares: primer
---

# Primer template

**Kind:** `template`

This folder holds the method in full: a reader can follow it without this
repository. It is not a paste of the source file and not a product pin.

Every page of this folder starts with a metadata block (`kind: primer`), then
its title. The kind is defined in the kind table of [`../AGENTS.md`](../AGENTS.md).
The catalog is [`README.md`](README.md) and the start map is
[`../INDEX.md`](../INDEX.md).

Copy this shape:

```markdown
---
kind: primer
---

# <The subject>

**Kind:** `primer`

What a reader needs before starting, and what they will be able to do after.

## The model

The idea in plain language, with the vocabulary the upstream source uses.

## Worked example

One small input, traced by hand or by a command, with the expected output.

## Where it does not apply

The cases the model misses, so a reader does not over-generalise.
```
