---
kind: template
declares: tuning
---

# Tuning template

**Kind:** `template`

One page per subsystem's knobs, ordered by what a person wants to change ("smaller
files", "faster", "match this GPU"), not by flag name. Each knob says what it is,
which way to turn it, and where it lives; the **reason** for its shipped value
stays on the page that owns it, and the page links there.

Every page of this folder starts with a metadata block (`kind: tuning`), then
its title. The kind is defined in the kind table of [`../AGENTS.md`](../AGENTS.md).
The catalog is [`README.md`](README.md) and the start map is
[`../INDEX.md`](../INDEX.md).

Copy this shape:

```markdown
---
kind: tuning
---

# Tuning <the subsystem>

**Kind:** `tuning`

What this page is for, and the pin it defers to for values and their reasons.

## At a glance

| Knob | Shipped | Does | Turn it to | Lives in |

## By goal

One heading per goal, each naming the knobs that move it and what they cost.
```
