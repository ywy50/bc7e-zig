---
kind: index
---

# Decisions

**Kind:** `index`

One record per decision the owner took: the question, the options, the pick,
its reasons, what it costs, and what would reopen it. Status is `Open`,
`Decided` or `Reversed`. The plan that acts on a decision links its record;
the record does not restate the plan.

| Record | Status | Question |
|---|---|---|
| [`0001-packaging-confidence.md`](0001-packaging-confidence.md) | Decided | Tarballs only, or distro packages too |
| [`0002-scalar-port-first.md`](0002-scalar-port-first.md) | Decided | Port ISPC lanes first, or one block per call |
| [`0003-exactness-target.md`](0003-exactness-target.md) | Decided | Which lane count is the byte-exactness target |
| [`0004-tool-inputs-containers.md`](0004-tool-inputs-containers.md) | Decided | Tool inputs, containers and mip policy |
| [`0005-docs-structure.md`](0005-docs-structure.md) | Decided | Docs structure, and the check that enforces it |
| [`0006-scope-remainder.md`](0006-scope-remainder.md) | Decided | What of the original stays unported, and what would reopen each item |
| [`0007-rdo-composition.md`](0007-rdo-composition.md) | Decided | Whether parity includes `rdo_bc_encoder`'s C++ result object, or the functions plus a written composition |
| [`0008-bc7e-kernels.md`](0008-bc7e-kernels.md) | Decided | How a binary built for any x86-64 gets the speed of one built for the CPU |
| [`0009-release-targets.md`](0009-release-targets.md) | Decided | Which systems a release covers, and where each binary is built |
