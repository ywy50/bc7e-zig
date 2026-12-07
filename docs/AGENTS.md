# Docs: one home per fact

**Kind:** `taxonomy`

This is the docs subtree order. Standing orders stay in
[`../AGENTS.md`](../AGENTS.md); do not restate them here.

Hub and catalog: [`INDEX.md`](INDEX.md).

## Kind line

Every page carries a metadata block at the top with its kind. A folder's
`TEMPLATE.md` is `kind: template` and names that folder's kind in a
`declares:` key; the folder's pages use that kind. A `README.md` or
`INDEX.md` under `docs/` carries `kind: index`. An `AGENTS.md` or
`CLAUDE.md` needs no block.

Closed labels this tree uses: `index`, `taxonomy`, `architecture`, `contract`,
`cookbook`, `decision`, `handoff`, `migration`, `primer`, `roadmap`,
`report`, `glossary`, `template`, `review`, `guard`, `tuning`.

A page that has a **Kind:** line keeps it immediately after the title.

## Checks

`zig build docs-check` walks this tree and fails on:

- a page with no metadata block, an unclosed block, or a block with no
  `kind` (an `AGENTS.md` or `CLAUDE.md` is exempt);
- a kind outside the closed labels above;
- a `TEMPLATE.md` whose own kind is not `template`, a template with no
  `declares:` key, or a template that declares a kind outside the list;
- a page whose kind disagrees with its folder's `TEMPLATE.md` `declares:` key;
- a `README.md` or `INDEX.md` that is not `kind: index`;
- a page that neither [`INDEX.md`](INDEX.md) nor its folder's index links, so
  the catalog cannot drift from the tree;
- a page with no row in the catalog's pages table, or a row whose kind column
  disagrees with the page's block, so the catalog cannot lie about a page;
- a page listed twice in [`INDEX.md`](INDEX.md) or twice in its folder's index,
  because two rows usually disagree and neither can be authoritative;
- a relative link that does not resolve;
- a code span naming a `src/` or `tools/` file that does not exist, so a page
  cannot cite a renamed file (fenced blocks, globs and brace patterns are
  skipped);
- a code span of the form `module.symbol` — for the modules in `src/` the
  checker knows — whose symbol the module does not declare, so a renamed
  function cannot leave the prose pointing at nothing. A call
  `module.symbol(...)` is the same claim. A fenced block, a file name and an
  unknown module are not;
- a prose pointer at a path that exists on one machine only (`/tmp/`,
  `.scratch/`, `.worktrees/`, `~/.local/state`). Code spans and fenced blocks
  are skipped, because a command may write its output there.

The rules are enforced, not aspirational: CI runs the check on every push to `main` and on pull requests.

## The tier taxonomy

| Tier | Job | Does not belong there |
|---|---|---|
| [`../AGENTS.md`](../AGENTS.md) | Standing orders an agent needs every session | Worked examples, how-tos, measurements |
| This file | Orders specific to `docs/` | Repo-wide port and licence law |
| [`architecture/README.md`](architecture/README.md) | Modules, data flow, where new behavior goes | Type-by-type API lists (→ contracts) |
| [`contracts/README.md`](contracts/README.md) | What a call, a block, a PNG or a container must meet | Implementation notes (→ architecture) |
| [`cookbook/`](cookbook/README.md) | Repeatable, general procedures with a verify step | One-off or session-specific instructions (→ the handoff) |
| [`migrations/`](migrations/README.md) | Current requirements after a pin changes | Daily commands (→ cookbook) |
| [`primers/`](primers/README.md) | The method in full, readable without this repository | This repo's file paths |
| [`handoffs/`](handoffs/README.md) | Where one workstream stands, dated, with evidence | Decisions and their reasons (→ decisions) |
| [`decisions/`](decisions/README.md) | One record per decision: question, options, pick, reasons, cost, what reopens it | The plan that acts on it (→ roadmap) |
| [`roadmaps/`](roadmaps/README.md) | Ordered plans with stages | Decisions and their reasons |
| [`reports/`](reports/README.md) | Deliberately retained findings and measurements | Routine test output; a prompt (→ reviews) |
| [`reviews/`](reviews/README.md) | Reusable prompts that tell an agent how to review | A review's result (→ reports) |
| [`guards/`](guards/README.md) | What must hold when a named thing changes, each rule as a link | The text of a rule (→ the page that owns it) |
| [`tuning/`](tuning/README.md) | Which knob to turn for what, by goal, with shipped values | Reasons for a value (→ the pin each page links) |
| [`glossary.md`](glossary.md) | One canonical term per concept | Implementation detail |

## Writing rules

- **Conditions where they are needed.** A condition that a later change could
  break is written on the page someone reads before making that change, with
  a link to the decision record.
- **A cookbook holds what holds for every later session.** A one-off
  instruction belongs in the handoff, not the cookbook.
- **No pointers to local files in prose.** Evidence states its numbers and
  how they were measured. A fenced command or code span may name a local
  path; the check above allows that, because a command may write there.
- **Measurements name the command and the input.** A report says what was run
  and on what data so another machine can repeat it.
- **A checked claim names its check.** A page that states a byte layout, a
  default, a range or a count names the test or the file that pins it, because
  `zig build docs-check` verifies structure, not facts: it cannot see that
  `formats.md` once had BC3's halves reversed while every test was right.
  When a claim has no check, adding one is part of stating the claim.
