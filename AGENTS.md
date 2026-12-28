# Agent guide: using sangue-kdl

This file is the short instruction for coding agents that want to use `sangue-kdl` in a Blood project, or change this repository.

## What you are working with

- **Library package:** `sangue_kdl` at the repository root, namespace `sangue.kdl`.
- **Rust-free / dependency-free:** pure Blood, no FFI, no external packages, library `caps: []`.
- **CLI member:** `cli/` (`sangue_kdl.cli`, entry `sangue.kdl.cli.main`), with Fs/Env/Stdio capabilities.
- **Example member:** `examples/` (`sangue_kdl.examples`, entry `sangue.kdl.examples.main`).
- **Workspace:** `workspace.blood` includes `.`, `cli`, and `examples`.

The library is a complete KDL 2.0.0 parser and canonical writer. It passes all **338/338** official KDL compatibility cases.

## Add it to a Blood project

In the consuming project's `package.blood`:

```blood
Package {
    name: "my-app"
    deps: [
        Dep { name: "sangue_kdl", source: .Path { path: "../sangue-kdl" } }
    ]
}
```

For a tagged Git dependency, use a tag or commit:

```powershell
blood pkg add github:dodyg/sangue-kdl@v0.1.0 --name sangue_kdl
```

Do not grant filesystem, network, or other host capabilities for the library itself. Parsing and writing are pure. Only a CLI/example `main` that reads files or stdio needs `caps`.

## Use the library

Namespace: **`sangue.kdl`**. There are no imports; use qualified names.

### Parse and write

```blood
// Fallible helper: parse text and return canonical KDL.
fn canonical(input: str) -> str fails { sangue.kdl.ParseError } {
    let doc = sangue.kdl.parse(input)?
    sangue.kdl.write(doc)
}
```

Use `parse_bytes` when input might not be valid UTF-8:

```blood
let doc = sangue.kdl.parse_bytes(bytes)?
```

Public entry points:

```blood
pub const MAX_NESTING: u64 = 1024

pub fn parse(src: str) -> Document fails { ParseError }
pub fn parse_bytes(bytes: [u8]) -> Document fails { ParseError }
pub fn write(doc: Document) -> str
pub fn node_count(doc: Document) -> u64
pub fn tokenize(src: str) -> Vec<Token> fails { ParseError }
pub fn is_valid_identifier(s: str) -> bool
```

### Read the document tree

```blood
let doc = sangue.kdl.parse(input)?

for node in doc.nodes {
    let name = node.name                       // decoded str
    let type_ann = node.type_annotation        // Option<str>
    let args = node.arguments                  // Vec<TypedValue>, source order
    let props = node.properties                // Vec<Property>, unique + sorted
    let children = node.children               // Vec<Node>
}
```

- `Document.nodes` keeps all top-level nodes in order.
- `Node.arguments` preserves argument order. Properties are between arguments in source but are NOT arguments.
- `Node.properties` has duplicates removed: **rightmost duplicate wins**. Properties are sorted by key; do not rely on source property order.
- `Property.value` and `Node.arguments[i]` are `TypedValue { type_annotation: Option<str>, value: Value }`.
- `Node.type_annotation` is the optional annotation before the node name, e.g. `(published)date`.

### Handle values

```blood
let v = node.arguments[0].value
match v {
    .String(text) => { /* decoded str */ }
    .Number(num) => {
        // num.kind is .Integer or .Float
        // num.text is canonical KDL spelling, not an i64/f64
    }
    .Boolean(flag) => { /* bool */ }
    .Null => { /* #null */ }
}
```

Numbers are stored as canonical text on purpose. This preserves arbitrary-size integers and very large exponents such as `1.23E+1000`. Do not assume `Number.text` fits in `i64` or `f64`.

### Handle parse errors

`parse` and `parse_bytes` fail with `sangue.kdl.ParseError`:

```blood
try {
    let doc = sangue.kdl.parse(input)?
    sangue.kdl.write(doc)
} catch {
    e => "line ${e.line}, column ${e.column}: ${e.message}"
}
```

Fields: `kind: ErrorKind`, `offset` (0-based byte offset), `line` and `column` (1-based, scalar columns), `message`. `ParseError` implements `std.Show`, so `"$e"` works.

## Important behavior

- **Canonical writer is not comment-preserving.** `write(doc)` removes comments and slashdash components, drops empty children blocks, sorts/dedupes properties, normalizes numbers/strings, and emits LF newlines with 4-space indentation.
- **Parsing is strict KDL 2.0.** Read the spec at https://kdl.dev/spec/ before changing syntax behavior. Do not silently accept malformed input just because another parser does.
- **Limits:** `MAX_NESTING = 1024` children blocks (deeper input returns a normal `ParseError`); source size is limited to 4 GiB by `u32` token spans; parsing stops at the first error.
- **Pure library:** keep `package.blood` at `caps: []`. CLI/example packages may have Fs/Env/Stdio only for their `main`.
- **No external dependencies.** Use Blood `std` (including `std.bigint` where needed); do not add packages or FFI without a clear reason.

## CLI

Build from the repository root (workspace-aware):

```powershell
blood build sangue.kdl.cli.main -o .\sangue-kdl.exe
```

Use it:

```powershell
.\sangue-kdl.exe canonical input.kdl
Get-Content input.kdl -Raw | .\sangue-kdl.exe canonical
.\sangue-kdl.exe check input.kdl
.\sangue-kdl.exe bench big.kdl 5
```

Exit codes: `0` success, `1` invalid input or I/O failure, `2` usage error. Diagnostics go to stderr.

## Work on this repository

Run these from the repository root:

```powershell
blood check
blood lint
blood test
blood build sangue.kdl.cli.main -o .\sangue-kdl.exe
pwsh -File scripts\run-official-suite.ps1 -Exe .\sangue-kdl.exe
```

Or run everything, including a benchmark when the reference files are present:

```powershell
pwsh -File scripts\verify.ps1
```

- Unit tests live in `kdl_tests.blood` (20 tests) and micro-benchmarks in `kdl_bench_tests.blood`.
- The official KDL compatibility suite is **not** copied into this repo. The runner defaults to `kdl-reference\tests\test_cases` under the system temp directory; pass `-SuiteDir` to point elsewhere.
- Keep `README.md` friendly and user-facing; deeper architecture, benchmark, and compatibility notes belong in `docs/design.md`.
- Update tests when syntax or behavior changes, and keep `blood check`, `blood lint`, `blood test`, and the official suite green.
- `LICENSE` is MIT; keep it intact.
