#!/bin/sh
# Check the docs checker: it must pass a well-formed tree and reject each
# violation it claims to catch.
#
#   tools/docs-check-test.sh
#
# Builds `zig-out/bin/docs-check` and runs it against a temporary tree, one
# case per rule. A gate nobody tests is a gate that can rot silently.
set -eu

# A set CDPATH makes cd print the directory, which this assignment would keep.
root=$(cd "$(dirname "$0")/.." >/dev/null && pwd)
cd "$root"
zig build docs-check-build
checker=zig-out/bin/docs-check

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail=0

# `--help` is a request for the usage, not a docs root of that name. The
# text goes to stdout; a usage error (a second path) goes to stderr and
# exits 2, and must not be reported as a clean tree.
if "$checker" --help >"$work/help.out" 2>"$work/help.err"; then
    if ! grep -q "usage: docs-check" "$work/help.out"; then
        echo "FAIL help: usage not on stdout"
        fail=$((fail + 1))
    elif [ -s "$work/help.err" ]; then
        echo "FAIL help: stderr was not empty"
        fail=$((fail + 1))
    else
        echo "OK   help"
    fi
else
    echo "FAIL help: exit $?, wanted 0"
    fail=$((fail + 1))
fi
status=0
"$checker" docs extra >"$work/extra.out" 2>"$work/extra.err" || status=$?
if [ "$status" -ne 2 ]; then
    echo "FAIL extra-arg: exit $status, wanted 2"
    fail=$((fail + 1))
elif ! grep -q "usage: docs-check" "$work/extra.err"; then
    echo "FAIL extra-arg: usage not on stderr"
    fail=$((fail + 1))
elif [ -s "$work/extra.out" ]; then
    echo "FAIL extra-arg: stdout was not empty"
    fail=$((fail + 1))
else
    echo "OK   extra-arg"
fi

# POSIX sed has no -i, and a '\n' in a replacement is a GNU extension. macOS
# /bin/sh is not GNU, and this script's shebang is /bin/sh.
sed_file() {
    file=$1
    shift
    sed "$@" "$file" >"$file.tmp"
    mv "$file.tmp" "$file"
}

# A minimal well-formed tree: an index, a folder with a template declaring its
# kind, an index for that folder, and one page registered in both.
make_tree() {
    rm -rf "$work/docs"
    mkdir -p "$work/docs/kitchen"
    cat >"$work/docs/INDEX.md" <<'EOF'
---
kind: index
---

# Index

| Doc | Kind | Owns |
|---|---|---|
| [`kitchen/README.md`](kitchen/README.md) | `index` | The kitchen's pages |
| [`kitchen/recipe.md`](kitchen/recipe.md) | `cookbook` | A recipe |
EOF
    cat >"$work/docs/kitchen/TEMPLATE.md" <<'EOF'
---
kind: template
declares: cookbook
---

# Template
EOF
    cat >"$work/docs/kitchen/README.md" <<'EOF'
---
kind: index
---

# Kitchen

| Page | Holds |
|---|---|
| [`recipe.md`](recipe.md) | A recipe |
EOF
    cat >"$work/docs/kitchen/recipe.md" <<'EOF'
---
kind: cookbook
---

# Recipe

A page that links to [the index](../INDEX.md).
EOF
}

expect_ok() {
    name=$1
    if "$checker" "$work/docs" >"$work/out" 2>&1; then
        echo "OK   $name"
    else
        echo "FAIL $name: expected a pass"
        sed 's/^/       /' "$work/out"
        fail=$((fail + 1))
    fi
}

expect_problem() {
    name=$1
    want=$2
    status=0
    "$checker" "$work/docs" >"$work/out" 2>&1 || status=$?
    if [ "$status" -ne 1 ]; then
        echo "FAIL $name: exit $status, wanted 1"
        fail=$((fail + 1))
        return
    fi
    if ! grep -q "$want" "$work/out"; then
        echo "FAIL $name: '$want' not reported"
        sed 's/^/       /' "$work/out"
        fail=$((fail + 1))
        return
    fi
    echo "OK   $name"
}

make_tree
expect_ok "well-formed tree"

make_tree
printf '# No block\n' >"$work/docs/kitchen/extra.md"
cat >>"$work/docs/kitchen/README.md" <<'EOF'
| [`extra.md`](extra.md) | Registered so only the block is missing |
EOF
expect_problem "a page with no metadata block" "no metadata block"

make_tree
sed_file "$work/docs/kitchen/recipe.md" 's/kind: cookbook/kind: contract/'
expect_problem "a kind its folder does not declare" "declares 'cookbook'"

make_tree
sed_file "$work/docs/kitchen/TEMPLATE.md" 's/declares: cookbook/declares: recipe/'
expect_problem "a template declaring an unknown kind" "declares an unknown kind"

make_tree
cat >"$work/docs/kitchen/orphan.md" <<'EOF'
---
kind: cookbook
---

# Orphan
EOF
expect_problem "a page nobody links" "not registered"

make_tree
# shellcheck disable=SC2016 # the sed script is literal: $ is an anchor and backticks are markdown
sed_file "$work/docs/INDEX.md" 's/| `cookbook` | A recipe |/| `contract` | A recipe |/'
expect_problem "a catalog row with the wrong kind" "the catalog says 'contract'"

make_tree
# shellcheck disable=SC2016 # the sed script is literal: $ is an anchor and backticks are markdown
sed_file "$work/docs/INDEX.md" 's/^| \[`kitchen\/recipe.md`\].*$/Link: [`kitchen\/recipe.md`](kitchen\/recipe.md)./'
expect_problem "a page only linked, not catalogued" "no row in the catalog's pages table"

# A page listed twice is a list the reader cannot trust: two rows usually say
# different things. Both index styles are checked. The row is printed twice
# rather than with a newline in a sed replacement, which GNU sed accepts and
# BSD sed does not.
make_tree
awk '/^\| \[`kitchen\/recipe\.md`\]/ { print; print; next } { print }' "$work/docs/INDEX.md" >"$work/docs/INDEX.md.tmp"
mv "$work/docs/INDEX.md.tmp" "$work/docs/INDEX.md"
expect_problem "a catalog that lists a page twice" "listed twice in the catalog's pages table"

make_tree
awk '/^\| \[`recipe\.md`\]/ { print; print; next } { print }' "$work/docs/kitchen/README.md" >"$work/docs/kitchen/README.md.tmp"
mv "$work/docs/kitchen/README.md.tmp" "$work/docs/kitchen/README.md"
expect_problem "a folder index that lists a page twice" "lists recipe.md twice"

make_tree
cat >"$work/docs/kitchen/recipe.md" <<'EOF'
---
kind: cookbook
---

# Recipe

See [the missing page](absent.md).
EOF
expect_problem "a link that does not resolve" "link does not resolve"

make_tree
cat >"$work/docs/kitchen/recipe.md" <<'EOF'
---
kind: cookbook
---

# Recipe

The measurement lives in /tmp/recipe.log.
EOF
expect_problem "a prose pointer at a local path" "local-only path"

make_tree
cat >"$work/docs/kitchen/recipe.md" <<'EOF'
---
kind: cookbook
---

# Recipe

Write the log under it:

```bash
tool >/tmp/recipe.log
```
EOF
expect_ok "a command that writes under the same path"

make_tree
mkdir -p "$work/src"
printf '// present\n' >"$work/src/present.zig"
cat >"$work/docs/kitchen/recipe.md" <<'EOF'
---
kind: cookbook
---

# Recipe

Read `src/present.zig` and its helper at `src/present.zig:3`.
EOF
expect_ok "a source path that exists"

make_tree
cat >"$work/docs/kitchen/recipe.md" <<'EOF'
---
kind: cookbook
---

# Recipe

Read `src/absent.zig`.
EOF
expect_problem "a source path that does not exist" "source path does not exist"

make_tree
cat >"$work/docs/kitchen/recipe.md" <<'EOF'
---
kind: cookbook
---

# Recipe

The wrappers are covered by `src/fixtures/*_{force,solid}.bin`.
EOF
expect_ok "a source pattern is not checked as a file"

# A `module.symbol` span claims the symbol exists. The fake module sits beside
# the tree, which is where the checker looks for `src/`.
mkdir -p "$work/src"
cat >"$work/src/image.zig" <<'EOF'
pub fn blockTexels() void {}
EOF

make_tree
cat >"$work/docs/kitchen/recipe.md" <<'EOF'
---
kind: cookbook
---

# Recipe

`image.blockTexels` reads the blocks, and `ert.zig` is a file name, not a
symbol. A call keeps its arguments: `image.blockTexels(allocator, image)`.
EOF
expect_ok "a symbol a module declares"

make_tree
cat >"$work/docs/kitchen/recipe.md" <<'EOF'
---
kind: cookbook
---

# Recipe

`image.blockTexelsZ` does not exist.
EOF
expect_problem "a symbol no module declares" "no such symbol: image.blockTexelsZ"

make_tree
cat >"$work/docs/kitchen/recipe.md" <<'EOF'
---
kind: cookbook
---

# Recipe

`image.blockTexels` is checked, but `unknown.symbol` is not a module here.
EOF
expect_ok "a symbol of an unknown module is skipped"

echo "failures=$fail"
[ "$fail" -eq 0 ]
