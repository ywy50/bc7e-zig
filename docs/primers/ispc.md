---
kind: primer
---

# Reading ISPC

**Kind:** `primer`

bc7e.ispc is written in [ISPC](https://ispc.github.io/ispc.html), a language
whose values come in two kinds: one per program (**uniform**) and one per SIMD
lane (**varying**). A function runs on all lanes at once, like a GPU shader,
but the compiler maps it to CPU vector instructions. This page is what a
reader needs to translate the file to ordinary scalar code.

## uniform and varying

```c
uniform int a = 3;      // one value for the whole call
int b = a + 1;          // varying: one value in every lane
```

A varying variable is a vector whose width is `programCount` (4 for SSE, 8 for
AVX2). Arithmetic on varying values is elementwise. Assigning a uniform to a
varying broadcasts it. A struct with varying members is a struct of vectors.

Declarations can be explicit:

```c
varying color_quad_i pixels[16];   // 16 vectors of 4 int32, one per texel
uniform color_cell_compressor_params params;  // one copy, shared
```

Indexing `pixels[i]` with a **uniform** `i` selects one of the 16 vectors;
indexing with a varying `i` would gather a different texel in each lane, which
this file almost never does.

## foreach

```c
foreach (block_index = 0 ... num_blocks) { ... }
```

`foreach` is a parallel loop over a range: the compiler splits the range into
chunks of `programCount`, and each lane gets one index. There is no
cross-lane communication. In the compressor each lane handles one 4x4 block.
Because no lane reads another lane's data, the loop can be replaced by a plain
scalar `for` over blocks with no change in output, which is what this port
does. `foreach_active` and `reduce` would be signs of cross-lane behaviour;
the compressor uses neither.

## programCount and masks

```c
if (condition) { ... }   // varying condition: runs with a lane mask
```

A branch on a varying condition does not branch per lane; it executes the body
under a mask and blends the results. `cif` is the "coherent if": the program
asserts the condition is the same in every active lane, so a real branch is
legal. In the compressor `cif` guards block-level decisions such as "all 16
texels are identical".

A scalar port replaces a varying `if` with an ordinary `if` on the one value.
The only care needed is that an expression is not evaluated on a value the
original would not have touched (for example, a division by a zero weight that
the mask hides). The port keeps the same evaluation order.

## What carries over unchanged

- Integer widths and wrap-around: `int32_t`/`uint32_t` arithmetic is the same
  (the port uses `+%` and `*%` where upstream relies on wrap).
- `clamp`, `min`, `max`, `abs`, and float-to-int truncation.
- Struct layout does not matter after the port, but field order in the
  published tables does: those are copied exactly.
- `export` functions are the public API; `static` functions are internal.

## What does not

- Lane count. It changes speed and nothing else here.
- `#pragma ignore warning` lines, which are compiler noise.
- `--opt=fast-math`, which upstream says makes little difference; the port
  uses ordinary IEEE float operations, and the exactness test decides whether
  a particular expression must be rewritten.

## Check

After reading this page, a reader should be able to say why a `foreach` over
blocks becomes a `for`, why a varying `if` becomes a normal `if` in a scalar
port, and why the output bytes must not change.
