---
kind: template
declares: guard
---

# Guard template

**Kind:** `template`

A guard answers one question: when this named thing is changed, what must still
hold, and where is each rule written? It links; it never restates a rule, so the
owning page stays the only home for the fact.

Every page of this folder starts with a metadata block (`kind: guard`), then
its title. The kind is defined in the kind table of [`../AGENTS.md`](../AGENTS.md).
The catalog is [`README.md`](README.md) and the start map is
[`../INDEX.md`](../INDEX.md).

Copy this shape:

```markdown
---
kind: guard
---

# Changing <the thing>

**Kind:** `guard`

The files a change touches, and the test that would notice a broken rule.

## Rules, and where each is written

| Rule | Owner |
|---|---|
| One line per rule, phrased as a condition | the page that states it |

## Before you say done

The commands whose failure means a rule was broken.
```
