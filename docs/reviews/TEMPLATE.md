---
kind: template
declares: review
---

# Review template

**Kind:** `template`

A reusable prompt that tells an agent how to review something. A review's
*result* is a report in [`../reports/`](../reports/README.md), not a page here.
The name ends in `-review.md`; the prompt starts with a sentence that begins
`Your goal is to`, so a reader knows the task before the method.

Every page of this folder starts with a metadata block (`kind: review`), then
its title. The kind is defined in the kind table of [`../AGENTS.md`](../AGENTS.md).
The catalog is [`README.md`](README.md) and the start map is
[`../INDEX.md`](../INDEX.md).

Copy this shape:

```markdown
---
kind: review
---

# <What> review

**Kind:** `review`

Your goal is to <the question the review answers, in one sentence>.

## Read first

The pages that state the intent, so the review does not relitigate a decision.

## Run

The commands whose output is evidence, and the fixtures or images to use.

## Probe

The defect classes worth hunting, phrased so a hit is checkable.

## Report

Where the result goes, what a finding must contain, and what is out of scope.
```
