---
kind: decision
status: Decided
---

# 0007: Does parity include `rdo_bc_encoder`'s C++ object?

**Kind:** `decision`

## Question

Upstream's `rdo_bc_encoder` is both the RDO implementation and its
application-facing object: it owns the source image, the padded image, the
parameters, the geometry, the pre-RDO blocks, the final blocks and the unpack
step, and exposes accessors for them. This port exposes the same computation as
functions — `image.zig` for preparation, the base encoders, `ert.applyLevel`
for the pass, and the decoders — and no aggregate that retains the results. Is
the aggregate part of what "port" means here?

## Options

1. Port the object as a Zig struct that owns the buffers and exposes the same
   accessors.
2. Ship the functions and document how a caller composes them, including which
   buffers it must keep.
3. Add the aggregate later, when a consumer asks for it, and record the gap
   until then.

## Decision

Option 2, with the composition written down as a contract section rather than
left to a caller's imagination. Option 3 remains open as an addition, not as a
correction: nothing about the algorithms is missing.

## Reasons

- The RDO result is not a value the library hides behind one object: every step
  is already public, and the tool's own pipeline (`src/tool.zig`) is a working
  composition over the same functions, including the parallel and sequential
  passes and both containers.
- An aggregate would freeze one ownership arrangement — source kept or
  dropped, padded copy or not, pre-RDO blocks retained or not — in the library
  when the three callers in this repository (the tool, the comparison harnesses
  and the tests) want different ones. Upstream made that choice for a C++
  command-line tool that unpacks its own output; it is not a property of the
  format.
- The C++ accessors (`get_blocks`, `get_unpacked_image`, `get_orig_width`, …)
  exist to serve a file-writing wrapper. A Zig consumer that wants the same has
  slices it already owns; the contract now says exactly which slice is which.
- The review's own classification agrees: it calls this an API adaptation and
  integration gap, and says "this should not be reported as an absent RDO
  algorithm."

## Cost

- A caller that ports C++ code line by line has to restructure the calls: the
  pre-RDO blocks are the caller's buffer, so it must copy them before
  `ert.applyLevel` rewrites in place.
- There is no single type a Zig consumer can pass around to mean "an encoder in
  progress". The tool does that with local state, and a consumer repeats it.

## Reopens if

A consumer needs the aggregate as a library type — a streaming or incremental
encode that must hold intermediate state across calls, or a binding that wants
one object to hand to another language. Then the struct is an addition on top
of the functions, and this record's option 3 becomes the work item.
