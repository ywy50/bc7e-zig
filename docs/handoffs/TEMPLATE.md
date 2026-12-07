---
kind: template
declares: handoff
---

# Handoff template

**Kind:** `template`

Copy to `YYYY-MM-DD-<workstream>.md`, newest last in the chain, and add it to
[`README.md`](README.md) and [`../INDEX.md`](../INDEX.md).

```markdown
---
kind: handoff
---

# YYYY-MM-DD: <workstream>

**Kind:** `handoff`

## State

What works and what does not, in the present tense.

## Evidence

The command, the input and the result. Numbers, not adjectives.

## Open

What is unfinished, and why it is unfinished rather than wrong.

## Next

The one next action.
```
