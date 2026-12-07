---
kind: template
declares: cookbook
---

# Cookbook template

**Kind:** `template`

This folder holds repeatable, general procedures for every later session: the
command, what it does, and a verify step. It is not a one-off instruction for
one task (that belongs in a handoff) and not a decision's reasons (those belong
in [`../decisions/`](../decisions/README.md)).

Every page of this folder starts with a metadata block (`kind: cookbook`), then
its title. The kind is defined in the kind table of [`../AGENTS.md`](../AGENTS.md).
The catalog is [`README.md`](README.md) and the start map is
[`../INDEX.md`](../INDEX.md).

Copy this shape:

```markdown
---
kind: cookbook
---

# <The task>

**Kind:** `cookbook`

What this procedure is for, and the one prerequisite.

## Steps

One step per heading or numbered line, each with the command and its effect.

## Verify

The command whose output means it worked, and the output that means it did not.
```
